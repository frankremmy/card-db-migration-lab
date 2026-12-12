#!/usr/bin/env bash
# Migrate MongoDB by extending the replica set into the target site, moving the primary, and rehearsing rollback.
# (A managed target such as Atlas would use its live-migration service instead: you can't join it to your own set.)
. "$(dirname "$0")/lib.sh"
out=$EVID/mongo-migration.txt; : > $out
js() { mo onprem-mongo2 "$RS"; }
prim() { echo 'print(db.hello().primary.split(":")[0])' | js; }
wait_primary() { for _ in $(seq 1 60); do [ "$(prim 2>/dev/null)" = "$1" ] && return; sleep 1; done; fail "$1 did not become primary"; }
member() { # member <host> <js changes to m>   One voting change per reconfig is all MongoDB allows.
  echo "const c=rs.conf(); const m=c.members.find(x=>x.host==='$1:27017'); $2; c.version++; const r=rs.reconfig(c); if(!r.ok) quit(1)" | js >/dev/null; }
hash_of() { echo 'const h=db.getSiblingDB("issuing").runCommand({dbHash:1}); print(h.md5+" "+db.getSiblingDB("issuing").card_events.countDocuments({}))' | mo "$1"; }
docker compose up -d cloud-mongo 2>/dev/null
for _ in $(seq 1 60); do docker exec cloud-mongo mongosh --quiet --eval 'db.adminCommand("ping").ok' >/dev/null 2>&1 && break; sleep 1; done
mongo_writer_start "$RS"
say "Join the target as a hidden member with no vote: it can't affect production while it copies"; t=$(now)
[ "$(echo 'print(rs.conf().members.some(m=>m.host==="cloud-mongo:27017"))' | js)" = true ] || echo 'const r=rs.add({host:"cloud-mongo:27017",priority:0,votes:0,hidden:true}); if(!r.ok) quit(1)' | js >/dev/null
st() { echo 'const s=rs.status().members, p=s.find(m=>m.stateStr==="PRIMARY"), c=s.find(m=>m.name==="cloud-mongo:27017"); print(c.stateStr+" "+Math.round((p.optimeDate-c.optimeDate)/1000))' | js; }
for _ in $(seq 1 120); do s=$(st); [[ "$s" =~ ^SECONDARY\ [01]$ ]] && break; sleep 1; done; [[ "$s" =~ ^SECONDARY\ [01]$ ]] || fail "initial sync not finished: $s"
echo "initial sync: $(( $(now)-t )) ms while the app kept writing; state and lag: $s s" | tee -a $out
say "Keep an odd number of votes: mongo3 gives its vote up, then the target gets one"
member onprem-mongo3 'm.votes=0; m.priority=0'; member cloud-mongo 'm.hidden=false; m.votes=1; m.priority=1'
say "Cutover";             member cloud-mongo 'm.priority=10';   wait_primary cloud-mongo;   echo "primary: cloud-mongo" | tee -a $out; sleep 5
say "Rollback rehearsal";  member onprem-mongo1 'm.priority=20'; wait_primary onprem-mongo1; echo "rolled back, primary: onprem-mongo1" | tee -a $out; sleep 5
say "Cutover for real";    member onprem-mongo1 'm.priority=1';  wait_primary cloud-mongo;   echo "primary: cloud-mongo" | tee -a $out; sleep 5
mongo_writer_check cloud-mongo | tee -a $out; sleep 3
a=$(hash_of cloud-mongo); b=$(hash_of onprem-mongo1); echo "dbHash and count, target: $a; on-prem: $b" | tee -a $out; [ "$a" = "$b" ] || fail "data differs"
