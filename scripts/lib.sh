# Shared helpers. Source this; don't run it.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
set -a; . ./.env; set +a
EVID=evidence; mkdir -p "$EVID" backups
say()  { printf '\n==> %s\n' "$*"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
now()  { python3 -c 'import time; print(int(time.time()*1000))'; }
# MYSQL_PWD keeps the password off the command line, where `ps` would show it.
my()   { local h=$1; shift; docker exec -i -e MYSQL_PWD="$MYSQL_ROOT_PASSWORD" "$h" mysql -uroot --default-character-set=utf8mb4 "$@"; }
myq()  { local h=$1; shift; my "$h" -N -B -e "$*"; }
wait_healthy() { for _ in $(seq 1 90); do [ "$(docker inspect -f '{{.State.Health.Status}}' "$1" 2>/dev/null)" = healthy ] && return; sleep 2; done; fail "$1 never became healthy"; }
# mo <container> [host-or-uri]: run JavaScript from stdin as the MongoDB root user.
mo() { docker exec -i -e PW="$MONGO_ROOT_PASSWORD" -e URI="${2:-mongodb://127.0.0.1:27017/?directConnection=true}" "$1" bash -c '
  f=$(mktemp); { echo "db.getSiblingDB(\"admin\").auth(\"root\", process.env.PW);"; cat; } > $f
  mongosh --quiet "$URI" --file $f; rc=$?; rm -f $f; exit $rc'; }
RS="mongodb://onprem-mongo1,onprem-mongo2,onprem-mongo3,cloud-mongo/?replicaSet=rs0"
RSONPREM="mongodb://onprem-mongo1,onprem-mongo2,onprem-mongo3/?replicaSet=rs0"
MCTL=$PWD/backups/mongoctl
mongo_writer_start() { docker rm -f card-db-mongo-writer >/dev/null 2>&1 || true; rm -rf "$MCTL"; mkdir -p "$MCTL"
  docker run -d --name card-db-mongo-writer --network card-db-lab_migration -e PW="$MONGO_APP_PASSWORD" -v "$PWD/app:/app:ro" -v "$MCTL:/ctl" --entrypoint mongosh mongo:8.0 --quiet "$1" --file /app/mongo-writer.js >/dev/null
  for _ in $(seq 1 20); do docker exec card-db-mongo-writer test -s /tmp/acked.log && return; sleep 1; done; docker logs card-db-mongo-writer | tail -5; fail "mongo writer is not writing"; }
mongo_writer_check() { # stop, then prove every acknowledged write is on the given node
  touch "$MCTL/stop"; docker wait card-db-mongo-writer >/dev/null; docker cp -q card-db-mongo-writer:/tmp/acked.log "$MCTL/acked.log"; docker rm card-db-mongo-writer >/dev/null
  local run acked missing; run=$(head -1 "$MCTL/acked.log" | awk '{print $2}' | cut -d- -f1,2); acked=$(wc -l < "$MCTL/acked.log" | tr -d ' ')
  echo "db.getSiblingDB('issuing').card_events.find({_id:/^$run-/},{_id:1}).forEach(x=>print(x._id))" | mo "$1" "$RS" | grep "^$run" | sort > "$MCTL/found"
  missing=$(comm -23 <(awk '{print $2}' "$MCTL/acked.log" | sort) "$MCTL/found" | wc -l | tr -d ' ')
  echo "acknowledged writes: $acked; acknowledged but missing: $missing (_id is the idempotency key, so duplicates are impossible)"
  echo "longest pause in acknowledged writes: $(awk 'NR>1 && $1-p>m {m=$1-p} {p=$1} END {printf "%.2f s", m/1000}' "$MCTL/acked.log")"
  local found; found=$(wc -l < "$MCTL/found" | tr -d " "); echo "rows on the target: $found"
  [ "$missing" = 0 ] && [ "$found" = "$acked" ]; }
# sq <container>: run T-SQL from stdin as sa; stops on the first error. sqp also sets the password variable's account.
SQLCMD=/opt/mssql-tools18/bin/sqlcmd
sq() { docker exec -i -e SQLCMDPASSWORD="$MSSQL_SA_PASSWORD" "$1" bash -c "umask 077; f=\$(mktemp); { echo 'SET NOCOUNT ON;'; cat; } > \$f; $SQLCMD -C -b -x -I -U sa -h -1 -W -s ' ' -i \$f; rc=\$?; rm -f \$f; exit \$rc"; }
wait_sql() { for _ in $(seq 1 90); do echo "SELECT 1" | sq "$1" >/dev/null 2>&1 && return; sleep 2; done; docker logs --tail 5 "$1"; fail "$1 not ready"; }
