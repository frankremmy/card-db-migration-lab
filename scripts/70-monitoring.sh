#!/usr/bin/env bash
# Register the databases in Percona Monitoring and Management and add two alert rules.
. "$(dirname "$0")/lib.sh"
docker compose up -d onprem-mysql cloud-mysql pmm-server 2>/dev/null
pmm() { curl -sk -u "admin:$PMM_ADMIN_PASSWORD" "$@"; }
for _ in $(seq 1 90); do [ "$(pmm -o /dev/null -w '%{http_code}' https://127.0.0.1:8443/v1/server/version)" = 200 ] && break; sleep 2; done
pmm https://127.0.0.1:8443/v1/server/version | head -c 160; echo
docker compose up -d --force-recreate pmm-client 2>/dev/null
for _ in $(seq 1 60); do docker exec pmm-client pmm-admin status 2>/dev/null | grep -q 'Connected *: true' && break; sleep 2; done
for h in onprem-mysql cloud-mysql; do
  docker exec pmm-client pmm-admin remove mysql $h >/dev/null 2>&1 || true
  docker exec pmm-client bash -c "pmm-admin add mysql --username=monitor --password=\"\$MYSQL_MON\" --host=$h --port=3306 --query-source=perfschema --environment=lab --replication-set=issuing $h" | head -2
done
docker exec pmm-client pmm-admin list
say "Alert rules"
G=https://127.0.0.1:8443/graph/api
ds=$(pmm $G/datasources | python3 -c 'import sys,json; print(next(d["uid"] for d in json.load(sys.stdin) if d["type"]=="prometheus" and d.get("isDefault")))')
pmm -o /dev/null -X POST -H 'Content-Type: application/json' -d '{"uid":"db-lab","title":"DB lab"}' $G/folders
rule() { # rule <uid> <title> <promql that returns a value only when something is wrong>
  python3 - "$1" "$2" "$3" "$ds" <<'PY' > backups/rule.json
import json,sys
u,t,q,ds=sys.argv[1:]
print(json.dumps({"uid":u,"title":t,"ruleGroup":"replication","folderUID":"db-lab","orgID":1,"condition":"B","for":"30s","noDataState":"OK","execErrState":"Alerting","labels":{"severity":"critical"},
 "data":[{"refId":"A","relativeTimeRange":{"from":120,"to":0},"datasourceUid":ds,"model":{"refId":"A","expr":q,"instant":True}},
         {"refId":"B","relativeTimeRange":{"from":0,"to":0},"datasourceUid":"__expr__","model":{"refId":"B","type":"threshold","expression":"A","conditions":[{"evaluator":{"type":"gt","params":[0]}}]}}]}))
PY
  pmm -o /dev/null -X DELETE $G/v1/provisioning/alert-rules/$1; pmm -w '  %{http_code}\n' -o /dev/null -X POST -H 'Content-Type: application/json' -H 'X-Disable-Provenance: true' -d @backups/rule.json $G/v1/provisioning/alert-rules; echo "  $2"; rm -f backups/rule.json; }
rule repl-stopped "Replication stopped" 'max by (service_name) (1 - (mysql_slave_status_replica_sql_running * mysql_slave_status_replica_io_running))'
rule repl-lag     "Replication lag over 30 s" 'max by (service_name) (mysql_slave_status_seconds_behind_source > bool 30)'
