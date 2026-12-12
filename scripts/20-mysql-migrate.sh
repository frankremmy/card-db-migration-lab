#!/usr/bin/env bash
# Migrate MySQL with GTID replication: sync -> cut over -> validate -> roll back -> cut over again.
# A live writer runs throughout.
. "$(dirname "$0")/lib.sh"
SRC=onprem-mysql; DST=cloud-mysql; out=$EVID/mysql-migration.txt; CTL=$PWD/backups/ctl
rm -rf "$CTL"; mkdir -p "$CTL"; echo $SRC > "$CTL/endpoint"; : > "$out"
log() { echo "$*" | tee -a "$out"; }
gtid() { myq "$1" "SELECT REPLACE(@@gtid_executed,'\n','')"; }
sums() { myq "$1" "CHECKSUM TABLE issuing.cardholders, issuing.cards, issuing.authorisations" | tr '\t\n' '= '; }
follow() { # follow <replica> <source>
  my "$1" <<SQL
CHANGE REPLICATION SOURCE TO SOURCE_HOST='$2', SOURCE_USER='repl', SOURCE_PASSWORD='${MYSQL_REPL_PASSWORD}', SOURCE_SSL=1, SOURCE_AUTO_POSITION=1;
START REPLICA;
SQL
}
healthy() { # both replication threads on, no errors
  local s; s=$(myq "$1" "SELECT CONCAT(c.service_state,a.service_state,c.last_error_number+(SELECT COALESCE(SUM(last_error_number),0) FROM performance_schema.replication_applier_status_by_worker)) FROM performance_schema.replication_connection_status c, performance_schema.replication_applier_status a")
  [ "$s" = ONON0 ]; }
switch() { # switch <from> <to>: the cutover. Identical in both directions, which is what makes rollback safe.
  local from=$1 to=$2 t g a b
  healthy "$to" || fail "$to is not replicating cleanly: do not cut over"
  t=$(now)
  my "$from" -e "SET PERSIST super_read_only=ON"                              # 1. freeze writes. PERSIST, or a reboot makes the old server writable again
  g=$(gtid "$from")
  [ "$(myq "$to" "SELECT WAIT_FOR_EXECUTED_GTID_SET('$g', 30)")" = 0 ] || { my "$from" -e "SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF"; fail "$to did not catch up; writes resumed on $from"; }   # 2. drain
  a=$(sums "$from"); b=$(sums "$to")                                         # 3. validate before anyone writes
  [ "$a" = "$b" ] || { my "$from" -e "SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF"; fail "checksums differ; writes resumed on $from"; }
  my "$to" -e "STOP REPLICA; RESET REPLICA ALL; SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF"   # 4. promote
  echo "$to" > "$CTL/endpoint"                                               # 5. repoint the app
  log "$from -> $to: checksums match on 3 tables ($a), switch took $(( $(now)-t )) ms"
  follow "$from" "$to"                                                       # 6. old server follows, ready for rollback
}

say "Assessment"
log "size: $(myq $SRC "SELECT CONCAT(ROUND(SUM(data_length+index_length)/1048576),' MB, ',COUNT(*),' tables, ',SUM(engine<>'InnoDB'),' not InnoDB') FROM information_schema.tables WHERE table_schema='issuing'")"
log "tables without a primary key: $(myq $SRC "SELECT COUNT(*) FROM information_schema.tables t LEFT JOIN information_schema.table_constraints c ON c.table_schema=t.table_schema AND c.table_name=t.table_name AND c.constraint_type='PRIMARY KEY' WHERE t.table_schema='issuing' AND c.table_name IS NULL")"
log "versions: $(myq $SRC 'SELECT @@version') -> $(myq $DST 'SELECT @@version')"

say "Start the live writer"
docker rm -f card-db-writer >/dev/null 2>&1 || true
docker run -d --name card-db-writer --network card-db-lab_migration -e APP_PW="$MYSQL_APP_PASSWORD" -v "$PWD/app:/app:ro" -v "$CTL:/ctl" --entrypoint mysqlsh mysql:8.4 --no-defaults --py -f /app/writer.py >/dev/null
sleep 4; docker exec card-db-writer test -s /tmp/acked.log || { docker logs card-db-writer | tail -5; fail "writer is not writing"; }

say "Initial load: data first, because column grants need the table to exist"
my $DST -e "SET PERSIST super_read_only=OFF; SET PERSIST read_only=OFF; DROP DATABASE IF EXISTS issuing; DROP USER IF EXISTS repl, app, monitor, backup"
my $DST -e "RESET BINARY LOGS AND GTIDS"
t=$(now); docker exec -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" $SRC mysqldump -uroot --single-transaction --set-gtid-purged=ON --databases issuing 2>/dev/null | my $DST
log "initial load: $(( $(now)-t )) ms while the app kept writing"
# Accounts next, outside the binary log so the target gets no GTIDs of its own.
{ echo "SET SESSION sql_log_bin=0;"
  for u in repl app monitor backup; do
    my $SRC -N -r -e "SET print_identified_with_as_hex=ON; SHOW CREATE USER '$u'@'%'" | sed 's/$/;/'; my $SRC -N -r -e "SHOW GRANTS FOR '$u'@'%'" | sed 's/$/;/'
  done; } | my $DST
my $DST -e "SET PERSIST super_read_only=ON"; follow $DST $SRC
for _ in $(seq 1 60); do healthy $DST && break; sleep 1; done
[ "$(myq $DST "SELECT WAIT_FOR_EXECUTED_GTID_SET('$(gtid $SRC)', 60)")" = 0 ] || fail "target never caught up"

say "Cutover 1: on-prem to cloud";      sleep 3; switch $SRC $DST
say "Run on the new server, then rehearse the rollback"; sleep 6; switch $DST $SRC
say "Cutover 2: for real this time";    sleep 6; switch $SRC $DST; sleep 4
touch "$CTL/stop"; docker wait card-db-writer >/dev/null; docker cp -q card-db-writer:/tmp/acked.log "$CTL/acked.log"; docker rm card-db-writer >/dev/null

say "Prove nothing was lost"
RUN=$(head -1 "$CTL/acked.log" | awk '{print $3}' | cut -d- -f1,2)
acked=$(sort -u -k3,3 "$CTL/acked.log" | wc -l | tr -d ' ')
found=$(myq $DST "SELECT CONCAT(COUNT(*),' ',COUNT(DISTINCT request_id)) FROM issuing.authorisations WHERE request_id LIKE '$RUN-%'"); read -r rows distinct <<<"$found"
missing=$(comm -23 <(awk '{print $3}' "$CTL/acked.log" | sort) <(myq $DST "SELECT request_id FROM issuing.authorisations WHERE request_id LIKE '$RUN-%'" | sort) | wc -l | tr -d ' ')
log "acknowledged writes: $acked; on the target: $rows rows, $distinct distinct; acknowledged but missing: $missing; duplicates: $((rows-distinct))"
log "write gaps seen by the app at each switch: $(awk 'NR>1 && $2!=h {printf "%s->%s %.2fs; ",h,$2,$1-t} {h=$2;t=$1}' "$CTL/acked.log")"
[ "$missing" = 0 ] && [ "$rows" = "$acked" ] && [ "$distinct" = "$acked" ] || fail "target does not match what the app was told"
log "end state: app on $DST; $SRC is read-only and following it"
