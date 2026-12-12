#!/usr/bin/env bash
# Create the project, store the runner token in Key Storage, import the jobs, run them once.
. "$(dirname "$0")/lib.sh"
docker compose up -d rundeck ops-runner 2>/dev/null
U=http://localhost:4440   # must match RUNDECK_GRAILS_URL or the session cookie is lost
J=$(mktemp); trap 'rm -f $J' EXIT
api() { curl -sS -b $J -H 'Accept: application/json' "$@"; }
login() { curl -s -o /dev/null -c $J $U/user/login; curl -s -o /dev/null -L -b $J -c $J --data-urlencode "j_username=admin" --data-urlencode "j_password=$RUNDECK_ADMIN_PASSWORD" $U/j_security_check; }
# The login page answers before the API is ready, so wait for the API. Start-up takes ~3 minutes under emulation.
for _ in $(seq 1 100); do login || true; api $U/api/46/system/info 2>/dev/null | grep -q '"rundeck"' && break; sleep 4; done
api $U/api/46/system/info | python3 -c 'import sys,json; print("rundeck", json.load(sys.stdin)["system"]["rundeck"]["version"])'
api -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"name":"card-db-lab","config":{"project.description":"Database operations"}}' $U/api/46/projects
for m in POST PUT; do printf %s "$RUNNER_TOKEN" | api -o /dev/null -X $m -H 'Content-Type: application/x-rundeck-data-password' --data-binary @- $U/api/46/storage/keys/ops/runner-token; done
api -X POST -H 'Content-Type: application/yaml' --data-binary @rundeck/jobs.yaml "$U/api/46/project/card-db-lab/jobs/import?dupeOption=update" | python3 -c 'import sys,json; d=json.load(sys.stdin); print("imported:",[j["name"] for j in d.get("succeeded",[])],"failed:",d.get("failed",d))'
run() { local id ex st; id=$(api "$U/api/46/project/card-db-lab/jobs?jobExactFilter=$1" | python3 -c 'import sys,json; print(json.load(sys.stdin)[0]["id"])')
  ex=$(api -X POST $U/api/46/job/$id/run | python3 -c 'import sys,json; d=json.load(sys.stdin); print(d.get("id",d))')
  for _ in $(seq 1 90); do st=$(api $U/api/46/execution/$ex | python3 -c 'import sys,json; print(json.load(sys.stdin)["status"])'); [ "$st" = running ] || break; sleep 2; done
  echo "$1 -> $st"; api "$U/api/46/execution/$ex/output" | python3 -c 'import sys,json; [print("   ",e["log"]) for e in json.load(sys.stdin)["entries"] if e["log"].strip()]'; }
for j in "${@:-mysql-replication-check mysql-backup-and-restore-test}"; do for k in $j; do run $k; done; done
