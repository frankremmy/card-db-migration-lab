#!/usr/bin/env bash
# Point-in-time restore from a full backup plus log backups, after an UPDATE with no WHERE clause.
. "$(dirname "$0")/lib.sh"
out=$EVID/mssql-pitr.txt; S=onprem-mssql
state() { echo "SELECT COUNT(*), SUM(IIF(status='settled',1,0)), SUM(amount) FROM $1.dbo.entries" | sq $S; }
docker exec $S bash -c 'rm -f /transfer/*.bak /transfer/*.trn'
say "Full backup with checksums, then verify it"
echo "BACKUP DATABASE settlement TO DISK='/transfer/full.bak' WITH INIT, COMPRESSION, CHECKSUM; RESTORE VERIFYONLY FROM DISK='/transfer/full.bak' WITH CHECKSUM;" | sq $S | tail -1
echo "INSERT settlement.dbo.entries(batch_id,card_token,amount,currency,status) SELECT 1,'tokAFTERBACKUP',10,'EUR','settled' FROM GENERATE_SERIES(1,1000);" | sq $S
good=$(state settlement); stop=$(echo "WAITFOR DELAY '00:00:01'; SELECT CONVERT(varchar(23),SYSDATETIME(),126); WAITFOR DELAY '00:00:01';" | sq $S)
say "The accident, just after $stop"; echo "UPDATE settlement.dbo.entries SET status='rejected';" | sq $S; bad=$(state settlement)
say "Back up the log, then restore beside production to just before the accident"; t=$(now)
sq $S <<SQL | grep -v '^Processed\|percent' || true
BACKUP LOG settlement TO DISK='/transfer/log1.trn' WITH INIT, CHECKSUM;
RESTORE DATABASE settlement_pitr FROM DISK='/transfer/full.bak' WITH NORECOVERY, MOVE 'settlement' TO '/var/opt/mssql/data/pitr.mdf', MOVE 'settlement_log' TO '/var/opt/mssql/data/pitr.ldf';
RESTORE LOG settlement_pitr FROM DISK='/transfer/log1.trn' WITH STOPAT='$stop', RECOVERY;
SQL
ms=$(( $(now)-t )); rec=$(state settlement_pitr); [ "$rec" = "$good" ] || fail "expected '$good', recovered '$rec'"
echo "DBCC CHECKDB(settlement_pitr) WITH NO_INFOMSGS;" | sq $S && chk="no corruption found"
echo "UPDATE p SET status=r.status FROM settlement.dbo.entries p JOIN settlement_pitr.dbo.entries r ON r.entry_id=p.entry_id WHERE p.status<>r.status; DROP DATABASE settlement_pitr;" | sq $S
fix=$(state settlement); [ "$fix" = "$good" ] || fail "repair mismatch"
{ echo "(rows, settled, total amount)"; echo "before the accident : $good"; echo "after the accident  : $bad"; echo "recovered copy      : $rec in $ms ms; DBCC CHECKDB: $chk"; echo "production, repaired: $fix"; } | tee $out
