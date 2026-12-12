#!/usr/bin/env bash
# Kill the primary without warning while the app writes. Prove no acknowledged write is lost.
. "$(dirname "$0")/lib.sh"
out=$EVID/mongo-failover.txt; : > $out
mongo_writer_start "$RSONPREM"; sleep 4
old=$(echo 'print(db.hello().primary)' | mo onprem-mongo1 "$RSONPREM"); old=${old%%:*}
say "kill -9 the primary: $old"; docker kill "$old" >/dev/null; other=onprem-mongo2; [ "$old" = onprem-mongo2 ] && other=onprem-mongo3
sleep 18; new=$(echo 'print(db.hello().primary)' | mo $other); echo "primary was $old, elected ${new%%:*}" | tee -a $out; [ "${new%%:*}" != "$old" ] || fail "no failover"
docker start "$old" >/dev/null; sleep 15
echo 'rs.status().members.forEach(m=>print(m.name+" "+m.stateStr))' | mo $other | tee -a $out
mongo_writer_check $other | tee -a $out
