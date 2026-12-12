#!/usr/bin/env bash
# Break things on purpose; check that the monitoring notices; repair; prove the repair.
. "$(dirname "$0")/lib.sh"
P=cloud-mysql; R=onprem-mysql; out=$EVID/incident.txt; : > $out; log() { echo "$*" | tee -a $out; }
job() { docker exec -e T=$RUNNER_TOKEN ops-runner bash -c "curl -s -w ' [%{http_code}]' -X POST -H \"X-Runner-Token: \$T\" http://127.0.0.1:8080/run/$1" | tr '\n' ' ' | cut -c1-330; echo; }
alert() { curl -sk -u "admin:$PMM_ADMIN_PASSWORD" https://127.0.0.1:8443/graph/api/prometheus/grafana/api/v1/rules | python3 -c 'import sys,json; print(next((r["state"] for g in json.load(sys.stdin)["data"]["groups"] for r in g["rules"] if r["name"]=="Replication stopped"),"missing"))'; }
gt() { myq "$1" "SELECT REPLACE(@@gtid_executed,'\n','')"; }
say "1. A corrupted backup"
f=$(ls -1t backups/nightly/*.sql.gz | head -1); cp -p "$f" backups/keep.gz
printf 'X' | dd of="$f" bs=1 seek=4000000 conv=notrunc 2>/dev/null; log "corrupted backup: $(job mysql-restore-test)"
mv backups/keep.gz "$f"; log "good backup again: $(job mysql-restore-test)"
say "2. Someone writes to the replica"
log "alert before: $(alert)"
before=$(gt $R)
next=$(( $(myq $P "SELECT MAX(id) FROM issuing.cardholders") + 1 ))
my $R -e "SET GLOBAL super_read_only=OFF; SET GLOBAL read_only=OFF; INSERT INTO issuing.cardholders VALUES ($next,'ROGUE','MT',NOW()); SET GLOBAL super_read_only=ON"
my $P -e "INSERT INTO issuing.cardholders VALUES ($next,CONCAT('REAL',$next),'MT',NOW())"; t=$(now); sleep 3
log "replica error: $(myq $R "SELECT CONCAT(last_error_number,' ',LEFT(last_error_message,230)) FROM performance_schema.replication_applier_status_by_worker WHERE last_error_number<>0 LIMIT 1")"
log "Rundeck job says: $(job mysql-replication-check)"
for _ in $(seq 1 60); do [ "$(alert)" = firing ] && break; sleep 3; done; a=$(alert); log "PMM alert: $a, $(( ($(now)-t)/1000 )) s after the break"; [ "$a" = firing ] || fail "alert never fired"
say "Diagnose: which transactions exist only on the replica?"
errant=$(myq $P "SELECT GTID_SUBTRACT('$(gt $R)', @@gtid_executed)"); log "errant GTID on the replica: $errant"
log "conflicting row, primary: $(myq $P "SELECT id,external_ref FROM issuing.cardholders WHERE id=$next" | tr '\t' ' '); replica: $(myq $R "SELECT id,external_ref FROM issuing.cardholders WHERE id=$next" | tr '\t' ' ')"
say "Repair: remove the rogue row locally, let the real one in, and neutralise the errant GTID on the primary"
my $R -e "SET GLOBAL super_read_only=OFF; SET SESSION sql_log_bin=0; DELETE FROM issuing.cardholders WHERE id=$next AND external_ref='ROGUE'; SET GLOBAL super_read_only=ON; START REPLICA SQL_THREAD"
my $P -e "SET GTID_NEXT='$errant'; BEGIN; COMMIT; SET GTID_NEXT='AUTOMATIC'"   # an empty transaction: the rogue change can never replay after a failover
[ "$(myq $R "SELECT WAIT_FOR_EXECUTED_GTID_SET('$(gt $P)', 30)")" = 0 ] || fail "replica did not catch up"
s() { myq "$1" "CHECKSUM TABLE issuing.cardholders, issuing.cards, issuing.authorisations" | awk '{printf "%s ",$2}'; }
a=$(s $P); b=$(s $R); [ "$a" = "$b" ] || fail "checksums differ: $a / $b"; log "checksums match again: $a"
log "still errant: '$(myq $P "SELECT GTID_SUBTRACT('$(gt $R)', @@gtid_executed)")' (empty is good); read-only: $(myq $R 'SELECT @@super_read_only')"
log "Rundeck job says: $(job mysql-replication-check)"
for _ in $(seq 1 60); do [ "$(alert)" = inactive ] && break; sleep 3; done; log "PMM alert: $(alert)"
