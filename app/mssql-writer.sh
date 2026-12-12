#!/bin/bash
# One settlement entry at a time, each with its own idempotency key. Logs only acknowledged writes.
run="LIVE-$(date +%s)"; seq=0
while [ ! -e /ctl/stop ]; do
  h=$(cat /ctl/endpoint); id=$(printf '%s-%06d' "$run" $seq)
  r=$(/opt/mssql-tools18/bin/sqlcmd -C -b -I -l 2 -t 5 -S "$h" -U app -d settlement -Q "INSERT dbo.entries(batch_id,card_token,amount,currency,status,request_id) VALUES(1,'tokLIVE',10,'EUR','pending','$id')" 2>&1) || { grep -q 'Msg 2601' <<<"$r" || { sleep 0.1; continue; }; }
  echo "$(date +%s.%3N) $h $id" >> /tmp/acked.log; seq=$((seq+1))
done
