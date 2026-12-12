#!/usr/bin/env bash
# Point-in-time recovery: mongodump --oplog, then replay the oplog up to just before a bad delete.
. "$(dirname "$0")/lib.sh"
out=$EVID/mongo-pitr.txt; D=/backups/mongo; P=onprem-mongo1; rm -rf backups/mongo; mkdir -p backups/mongo; rm -f backups/mongo.tgz
for _ in $(seq 1 40); do [ "$(echo 'print(db.hello().isWritablePrimary)' | mo $P)" = true ] && break; sleep 1; done   # priority 2 brings it back
cnt() { echo 'const c=db.getSiblingDB("issuing").card_events; print(c.countDocuments({})+" events, "+c.countDocuments({type:"dispute"})+" disputes")' | mo "$1"; }
dump() { docker exec -e PW="$MONGO_ROOT_PASSWORD" $P bash -c 'printf "password: %s\n" "$PW" > /tmp/c; mongodump --config /tmp/c -u root --authenticationDatabase admin "$@"; r=$?; rm -f /tmp/c; exit $r' _ "$@" 2>&1 | tail -2; }
tsnow() { echo 'const o=db.getSiblingDB("local").oplog.rs.find().sort({$natural:-1}).limit(1).next().ts; print(o.t+" "+o.i)' | mo $P; }
say "Full dump with oplog"; read -r t0 i0 <<<"$(tsnow)"; dump --oplog --out $D/full
echo 'const c=db.getSiblingDB("issuing").card_events; const b=[]; for(let i=0;i<1000;i++) b.push({_id:"AFTER-"+i+"-"+Date.now(),card_token:"tokA",type:"dispute",at:new Date()}); c.insertMany(b,{writeConcern:{w:"majority"}})' | mo $P >/dev/null
good=$(cnt $P); read -r t1 i1 <<<"$(tsnow)"
say "The accident: every dispute deleted"; echo 'db.getSiblingDB("issuing").card_events.deleteMany({type:"dispute"})' | mo $P >/dev/null; bad=$(cnt $P)
say "Dump the oplog since the backup"
dump -d local -c oplog.rs --query "{\"ts\":{\"\$gte\":{\"\$timestamp\":{\"t\":$t0,\"i\":$i0}}},\"\$or\":[{\"ns\":{\"\$regex\":\"^issuing\\\\.\"}},{\"o.applyOps.ns\":{\"\$regex\":\"^issuing\\\\.\"}}]}" --out $D/op
mkdir -p backups/mongo/replay; mv backups/mongo/op/local/oplog.rs.bson backups/mongo/replay/oplog.bson
say "Restore on a throwaway server, stopping just before the delete"; t=$(now)
docker rm -f recovery-mongo >/dev/null 2>&1 || true
docker run -d --name recovery-mongo --network none -v "$PWD/backups:/backups:ro" mongo:8.0 >/dev/null
for _ in $(seq 1 30); do docker exec recovery-mongo mongosh --quiet --eval 1 >/dev/null 2>&1 && break; sleep 1; done
docker exec recovery-mongo mongorestore --quiet --oplogReplay $D/full || fail "full restore"
docker exec recovery-mongo mongorestore --oplogReplay --oplogLimit "$t1:$((i1+1))" $D/replay 2>&1 | tail -3
rec=$(docker exec recovery-mongo mongosh --quiet --eval 'const c=db.getSiblingDB("issuing").card_events; print(c.countDocuments({})+" events, "+c.countDocuments({type:"dispute"})+" disputes")'); ms=$(( $(now)-t ))
[ "$rec" = "$good" ] || fail "expected '$good', recovered '$rec'"
say "Put the deleted documents back"
docker exec recovery-mongo mongoexport --quiet -d issuing -c card_events -q '{"type":"dispute"}' > backups/mongo/disputes.json
docker exec -e PW="$MONGO_ROOT_PASSWORD" $P bash -c 'printf "password: %s\n" "$PW" > /tmp/c; mongoimport --quiet --config /tmp/c -u root --authenticationDatabase admin -d issuing -c card_events --mode upsert /backups/mongo/disputes.json; rm -f /tmp/c'
fix=$(cnt $P); [ "$fix" = "$good" ] || fail "repair mismatch: $fix"; docker rm -f recovery-mongo >/dev/null
{ echo "before the accident: $good"; echo "after the accident : $bad"; echo "recovered copy     : $rec in $ms ms, including 1,000 written after the backup"; echo "primary, repaired  : $fix"; } | tee $out
