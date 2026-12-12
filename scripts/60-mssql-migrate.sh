#!/usr/bin/env bash
# Migrate SQL Server by log shipping: full backup, log backups, tail of the log. Same steps in reverse for rollback.
. "$(dirname "$0")/lib.sh"
SRC=onprem-mssql; DST=cloud-mssql; out=$EVID/mssql-migration.txt; CTL=$PWD/backups/sqlctl; n=0
rm -rf "$CTL"; mkdir -p "$CTL"; echo $SRC > "$CTL/endpoint"; : > $out; log() { echo "$*" | tee -a $out; }
quiet() { grep -v -E '^(Processed|[0-9]+ percent|BACKUP|RESTORE)|^$' || true; }
sums() { echo "SELECT COUNT(*), SUM(amount), CHECKSUM_AGG(BINARY_CHECKSUM(*)) FROM settlement.dbo.entries" | sq "$1"; }
ship() { n=$((n+1)); echo "BACKUP LOG settlement TO DISK='/transfer/ship$n.trn' WITH INIT, CHECKSUM;" | sq "$1" | quiet; echo "RESTORE LOG settlement FROM DISK='/transfer/ship$n.trn' WITH NORECOVERY;" | sq "$2" | quiet; }
switch() { local from=$1 to=$2 t a b; ship "$from" "$to"; t=$(now); n=$((n+1))
  echo "ALTER DATABASE settlement SET RESTRICTED_USER WITH ROLLBACK IMMEDIATE;" | sq "$from" | quiet       # 1. freeze: admins only
  a=$(sums "$from")
  echo "BACKUP LOG settlement TO DISK='/transfer/tail$n.trn' WITH INIT, CHECKSUM, NORECOVERY;" | sq "$from" | quiet   # 2. tail; old side now waits in RESTORING
  echo "RESTORE LOG settlement FROM DISK='/transfer/tail$n.trn' WITH RECOVERY;" | sq "$to" | quiet        # 3. bring the new side up
  b=$(sums "$to"); if [ "$a" != "$b" ]; then echo "RESTORE DATABASE settlement WITH RECOVERY; ALTER DATABASE settlement SET MULTI_USER;" | sq "$from"; fail "data differs ($a / $b); $from reopened"; fi
  echo "ALTER DATABASE settlement SET MULTI_USER;" | sq "$to" | quiet; echo "$to" > "$CTL/endpoint"                                  # 4. open it, repoint the app
  log "$from -> $to: rows, total and checksum match ($a), switch took $(( $(now)-t )) ms"; }
docker compose --profile mssql-cloud up -d $DST 2>/dev/null; wait_sql $DST
pre=$(echo "SELECT 1 FROM sys.databases WHERE name='settlement' AND recovery_model=1 AND is_encrypted=1" | sq $SRC); [ "$pre" = 1 ] || fail "source must be in FULL recovery and encrypted"
docker exec $SRC bash -c 'rm -f /transfer/*.bak /transfer/*.trn'
log "pre-check: $(echo "SELECT CONCAT('compat ',compatibility_level,', recovery ',recovery_model_desc COLLATE DATABASE_DEFAULT,', encrypted ',is_encrypted,', collation ',collation_name COLLATE DATABASE_DEFAULT) FROM sys.databases WHERE name='settlement'" | sq $SRC); target collation $(echo "SELECT SERVERPROPERTY('Collation')" | sq $DST)"
docker rm -f card-db-sql-writer >/dev/null 2>&1 || true
docker run -d --platform linux/amd64 --name card-db-sql-writer --network card-db-lab_migration -e SQLCMDPASSWORD="$MSSQL_APP_PASSWORD" -v "$PWD/app:/app:ro" -v "$CTL:/ctl" --entrypoint bash mcr.microsoft.com/mssql/server:2022-latest /app/mssql-writer.sh >/dev/null
sleep 6; docker exec card-db-sql-writer test -s /tmp/acked.log || fail "writer is not writing"
say "Full backup, and what happens without the certificate"
echo "BACKUP DATABASE settlement TO DISK='/transfer/mig.bak' WITH INIT, COMPRESSION, CHECKSUM;" | sq $SRC | quiet
msg=$(echo "RESTORE DATABASE settlement FROM DISK='/transfer/mig.bak' WITH NORECOVERY;" | sq $DST 2>&1 || true); grep -q 33111 <<<"$msg" || fail "expected error 33111: $msg"
log "restore without the certificate: $(grep -o 'Cannot find server certificate' <<<"$msg" | head -1) (error 33111), as expected"
sid=$(echo "SELECT CONCAT('CREATE LOGIN app WITH PASSWORD=',CONVERT(varchar(514),password_hash,1),' HASHED, SID=',CONVERT(varchar(90),sid,1),';') FROM sys.sql_logins WHERE name='app'" | sq $SRC)
sq $DST <<SQL | quiet
CREATE MASTER KEY ENCRYPTION BY PASSWORD='${MSSQL_CERT_PASSWORD}';
CREATE CERTIFICATE tde_cert FROM FILE='/transfer/tde_cert.cer' WITH PRIVATE KEY (FILE='/transfer/tde_cert.pvk', DECRYPTION BY PASSWORD='${MSSQL_CERT_PASSWORD}');
$sid
GO
RESTORE DATABASE settlement FROM DISK='/transfer/mig.bak' WITH NORECOVERY;
SQL
say "Ship logs while the app keeps writing"; for _ in 1 2 3; do ship $SRC $DST; sleep 2; done
say "Cutover 1";          switch $SRC $DST; sleep 5
say "Rollback rehearsal"; switch $DST $SRC; sleep 5
say "Cutover 2";          switch $SRC $DST; sleep 5
touch "$CTL/stop"; docker wait card-db-sql-writer >/dev/null; docker cp -q card-db-sql-writer:/tmp/acked.log "$CTL/acked.log"; docker rm card-db-sql-writer >/dev/null
say "Prove nothing was lost"; run=$(head -1 "$CTL/acked.log" | awk '{print $3}' | cut -d- -f1,2); acked=$(wc -l < "$CTL/acked.log" | tr -d ' ')
rows=$(echo "SELECT COUNT(*) FROM settlement.dbo.entries WHERE request_id LIKE '$run-%'" | sq $DST)
missing=$(comm -23 <(awk '{print $3}' "$CTL/acked.log" | sort) <(echo "SELECT request_id FROM settlement.dbo.entries WHERE request_id LIKE '$run-%'" | sq $DST | sort) | wc -l | tr -d ' ')
log "acknowledged writes: $acked; on the target: $rows; acknowledged but missing: $missing"
log "write gaps seen by the app: $(awk 'NR>1 && $2!=h {printf "%s->%s %.1fs; ",h,$2,$1-t} {h=$2;t=$1}' "$CTL/acked.log")"
log "orphaned users: $(echo "USE settlement; SELECT COUNT(*) FROM sys.database_principals d LEFT JOIN sys.server_principals s ON s.sid=d.sid WHERE d.type='S' AND d.authentication_type=1 AND s.sid IS NULL" | sq $DST | tail -1); still encrypted: $(echo "SELECT encryption_state FROM sys.dm_database_encryption_keys WHERE database_id=DB_ID('settlement')" | sq $DST)"
echo "USE settlement; EXEC sp_updatestats; DBCC CHECKDB(settlement) WITH NO_INFOMSGS;" | sq $DST >/dev/null && log "statistics refreshed, DBCC CHECKDB clean on the target"
[ "$missing" = 0 ] && [ "$rows" = "$acked" ] || fail "target does not match what the app was told"
