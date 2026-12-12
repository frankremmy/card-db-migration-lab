#!/usr/bin/env bash
# SQL Server: load, encrypt at rest (TDE), least-privilege login, index drill.
. "$(dirname "$0")/lib.sh"
out=$EVID/mssql-setup.txt; : > $out
docker compose up -d onprem-mssql 2>/dev/null; wait_sql onprem-mssql
docker exec -u 0 onprem-mssql bash -c 'chown mssql /transfer && chmod 700 /transfer && rm -f /transfer/*'
say "Schema and data"; sq onprem-mssql < mssql/01-schema-seed.sql
say "Encrypt at rest, and back up the certificate straight away: without it every backup is unreadable"
sq onprem-mssql <<SQL
USE master;
CREATE MASTER KEY ENCRYPTION BY PASSWORD='${MSSQL_CERT_PASSWORD}';
CREATE CERTIFICATE tde_cert WITH SUBJECT='settlement TDE', EXPIRY_DATE='2030-12-31';
BACKUP CERTIFICATE tde_cert TO FILE='/transfer/tde_cert.cer' WITH PRIVATE KEY (FILE='/transfer/tde_cert.pvk', ENCRYPTION BY PASSWORD='${MSSQL_CERT_PASSWORD}');
GO
USE settlement;
CREATE DATABASE ENCRYPTION KEY WITH ALGORITHM=AES_256 ENCRYPTION BY SERVER CERTIFICATE tde_cert;
ALTER DATABASE settlement SET ENCRYPTION ON;
GO
CREATE LOGIN app WITH PASSWORD='${MSSQL_APP_PASSWORD}', CHECK_POLICY=ON, DEFAULT_DATABASE=settlement;
CREATE USER app FOR LOGIN app;
GRANT SELECT, INSERT ON dbo.entries TO app; GRANT SELECT ON dbo.batches TO app;
GO
SQL
for _ in $(seq 1 60); do s=$(echo "SELECT encryption_state FROM sys.dm_database_encryption_keys WHERE database_id=DB_ID('settlement')" | sq onprem-mssql); [ "$s" = 3 ] && break; sleep 1; done
echo "encryption state (3 = encrypted), algorithm: $(echo "SELECT encryption_state, key_algorithm, key_length FROM sys.dm_database_encryption_keys WHERE database_id=DB_ID('settlement')" | sq onprem-mssql)" | tee -a $out
msg=$(docker exec -e SQLCMDPASSWORD="$MSSQL_APP_PASSWORD" onprem-mssql $SQLCMD -C -b -I -U app -d settlement -Q "DELETE TOP (1) FROM dbo.entries" 2>&1 || true); grep -q 'Msg 229' <<<"$msg" || fail "expected a denial: $msg"
echo "app delete denied: $(tail -1 <<<"$msg")" | tee -a $out
say "Index drill: read the I/O, not only the clock"
Q="SET STATISTICS IO ON; SELECT COUNT(*), SUM(amount) FROM dbo.entries WHERE card_token='tok0000000012345' AND status='settled';"
echo "before: $(echo "USE settlement; $Q" | sq onprem-mssql | grep -o "Table 'entries'.*logical reads [0-9]*")" | tee -a $out
echo "USE settlement; CREATE INDEX ix_entries_token ON dbo.entries(card_token, status) INCLUDE (amount) WITH (ONLINE=ON);" | sq onprem-mssql
echo "after:  $(echo "USE settlement; $Q" | sq onprem-mssql | grep -o "Table 'entries'.*logical reads [0-9]*")" | tee -a $out
