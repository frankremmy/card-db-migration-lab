#!/usr/bin/env bash
# Three-node replica set with keyfile authentication, validated schema, index drill.
. "$(dirname "$0")/lib.sh"
docker compose up -d onprem-mongo1 onprem-mongo2 onprem-mongo3 2>/dev/null
up() { for _ in $(seq 1 60); do docker exec "$1" mongosh --quiet --eval 'db.adminCommand("ping").ok' >/dev/null 2>&1 && return; sleep 1; done; docker logs --tail 5 "$1"; fail "$1 not up"; }
for n in 1 2 3; do up onprem-mongo$n; done
say "Initiate the replica set; the localhost exception allows exactly one first user"
docker exec -e PW="$MONGO_ROOT_PASSWORD" onprem-mongo1 mongosh --quiet --eval '
  rs.initiate({_id:"rs0",members:[{_id:0,host:"onprem-mongo1:27017",priority:2},{_id:1,host:"onprem-mongo2:27017"},{_id:2,host:"onprem-mongo3:27017"}]});
  while(!db.hello().isWritablePrimary) sleep(200);
  db.getSiblingDB("admin").createUser({user:"root",pwd:process.env.PW,roles:["root"]}); print("primary: "+db.hello().primary)'
{ echo "process.env.APP_PW='$MONGO_APP_PASSWORD'; process.env.MON_PW='$MONGO_MONITOR_PASSWORD';"; cat mongo/setup.js; } | mo onprem-mongo1 "$RSONPREM" | tee $EVID/mongo-setup.txt
say "Access control"
{ docker exec onprem-mongo1 mongosh --quiet --eval 'try{db.getSiblingDB("issuing").card_events.findOne();print("FAIL: anonymous read")}catch(e){print("anonymous read denied: "+e.codeName)}'
  docker exec -e PW="$MONGO_APP_PASSWORD" onprem-mongo1 mongosh --quiet --eval 'const d=db.getSiblingDB("issuing");d.auth("app",process.env.PW);try{d.card_events.deleteOne({_id:1});print("FAIL: app deleted")}catch(e){print("app delete denied: "+e.codeName)}'; } | tee -a $EVID/mongo-setup.txt
! grep -q FAIL $EVID/mongo-setup.txt
