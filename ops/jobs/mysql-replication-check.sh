set -euo pipefail; export MYSQL_PWD=$BACKUP_PW
r=$(mysql -h onprem-mysql -ubackup -E -e 'SHOW REPLICA STATUS'); v() { awk -v k="$1:" '$1==k {$1=""; print substr($0,2)}' <<<"$r"; }
io=$(v Replica_IO_Running); sql=$(v Replica_SQL_Running); lag=$(v Seconds_Behind_Source)
[ "$io" = Yes ] && [ "$sql" = Yes ] && [ "${lag:-NULL}" != NULL ] && [ "$lag" -le 30 ] || { echo "FAILED: io=$io sql=$sql lag=$lag error=$(v Last_Error)$(v Last_IO_Error)"; exit 1; }
echo "OK: replication running, lag ${lag}s"
