#!/usr/bin/env bash
# Point-in-time recovery after an UPDATE with no WHERE clause.
# Full backup -> throwaway server -> replay the source's binary logs up to just BEFORE the bad transaction.
. "$(dirname "$0")/lib.sh"
out=$EVID/mysql-pitr.txt; B=backups/mysql-full.sql.gz; R=recovery-mysql
state() { myq "$1" "SELECT CONCAT((SELECT COUNT(*) FROM issuing.cards),' cards, ',(SELECT SUM(status='active') FROM issuing.cards),' active, ',(SELECT COUNT(*) FROM issuing.authorisations),' authorisations')"; }
say "Full backup (consistent snapshot, no table locks)"
t=$(now)
docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" onprem-mysql mysqldump -uroot --single-transaction --source-data=2 --set-gtid-purged=ON --routines --triggers --databases issuing 2>/dev/null | gzip > "$B"
gzip -t "$B"; gunzip -c "$B" | tail -1 | grep -q 'Dump completed' || fail "backup is truncated"
backup_ms=$(( $(now)-t ))
say "Business carries on after the backup: 1,000 new authorisations"
my onprem-mysql issuing -e "INSERT INTO authorisations (card_id,amount_minor,currency,response_code,merchant_ref,authorised_at) SELECT card_id,amount_minor,currency,response_code,'AFTER-BACKUP',NOW(3) FROM authorisations WHERE id<=1000"
good=$(state onprem-mysql); before=$(myq onprem-mysql "SELECT REPLACE(@@gtid_executed,'\n','')")
say "The accident"
my onprem-mysql issuing -e "UPDATE cards SET status='blocked'"
broken=$(state onprem-mysql); bad=$(myq onprem-mysql "SELECT GTID_SUBTRACT(@@gtid_executed,'$before')"); echo "$broken  <- bad transaction $bad"
say "Recover on a throwaway server; production is not touched"
t=$(now)
docker compose --profile recovery up -d --force-recreate $R 2>/dev/null; wait_healthy $R
my $R -e "RESET BINARY LOGS AND GTIDS"; gunzip -c "$B" | my $R
my $R <<SQL
CHANGE REPLICATION SOURCE TO SOURCE_HOST='onprem-mysql', SOURCE_USER='repl', SOURCE_PASSWORD='${MYSQL_REPL_PASSWORD}', SOURCE_SSL=1, SOURCE_AUTO_POSITION=1;
START REPLICA UNTIL SQL_BEFORE_GTIDS='$bad';
SQL
for _ in $(seq 1 120); do [ "$(myq $R "SELECT service_state FROM performance_schema.replication_applier_status")" = OFF ] && break; sleep 0.5; done
err=$(myq $R "SELECT CONCAT_WS(' ',last_error_number,last_error_message) FROM performance_schema.replication_applier_status_by_worker WHERE last_error_number<>0 LIMIT 1"); [ -z "$err" ] || fail "replay: $err"
recovered=$(state $R); recover_ms=$(( $(now)-t ))
[ "$good" = "$recovered" ] || fail "expected '$good', recovered '$recovered'"
say "Repair production from the recovered copy"
{ echo "CREATE TABLE issuing._fix (id INT UNSIGNED PRIMARY KEY, status VARCHAR(10)); INSERT INTO issuing._fix VALUES"
  myq $R "SELECT CONCAT('(',id,',''',status,''')') FROM issuing.cards" | paste -sd, -; echo ";"
  echo "START TRANSACTION; UPDATE issuing.cards c JOIN issuing._fix f USING(id) SET c.status=f.status; COMMIT; DROP TABLE issuing._fix;"; } | my onprem-mysql
repaired=$(state onprem-mysql); [ "$repaired" = "$good" ] || fail "repair mismatch: $repaired"
docker compose --profile recovery rm -sf $R >/dev/null 2>&1
{ echo "backup                : ${backup_ms} ms, $(du -h "$B" | cut -f1 | tr -d ' ') compressed"
  echo "before the accident   : $good"; echo "after the accident    : $broken"; echo "recovered copy        : $recovered"
  echo "production, repaired  : $repaired"
  echo "measured recovery time: ${recover_ms} ms, including starting the server; 0 rows lost, 1,000 of them written after the backup"; } | tee "$out"
