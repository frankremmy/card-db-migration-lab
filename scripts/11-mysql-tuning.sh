#!/usr/bin/env bash
# Find the slow query, read the plan, add the right index, prove the difference.
. "$(dirname "$0")/lib.sh"
Q="SELECT currency, COUNT(*) n, SUM(amount_minor) total FROM issuing.authorisations WHERE merchant_ref='M001234' AND authorised_at >= '2026-06-01' AND response_code='00' GROUP BY currency"
out=$EVID/mysql-tuning.txt; : > "$out"
{ echo "## BEFORE"; my onprem-mysql -N -r -e "EXPLAIN ANALYZE $Q"; } | tee -a "$out"
say "What the server itself recorded for this statement"
myq onprem-mysql "SELECT LEFT(digest_text,80), count_star, ROUND(avg_timer_wait/1e9,1) AS avg_ms, sum_rows_examined, sum_rows_sent FROM performance_schema.events_statements_summary_by_digest WHERE digest_text LIKE 'EXPLAIN ANALYZE SELECT%currency%' ORDER BY last_seen DESC LIMIT 1" | tee -a "$out"
say "Equality column first, then the range column"
t=$(now); my onprem-mysql issuing -e "ALTER TABLE authorisations ADD INDEX ix_merchant_time (merchant_ref, authorised_at), ALGORITHM=INPLACE, LOCK=NONE"; echo "online index build: $(( $(now)-t )) ms, writes allowed" | tee -a "$out"
{ echo "## AFTER"; my onprem-mysql -N -r -e "EXPLAIN ANALYZE $Q"; } | tee -a "$out"
