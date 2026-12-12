#!/usr/bin/env bash
# Start both MySQL servers, load the source, create least-privilege accounts.
. "$(dirname "$0")/lib.sh"
docker compose up -d onprem-mysql cloud-mysql
wait_healthy onprem-mysql; wait_healthy cloud-mysql
[ "$(myq onprem-mysql "SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='issuing'")" = 0 ] || fail "issuing already exists; run scripts/99-teardown.sh first"
say "Loading schema and seed"; my onprem-mysql < mysql/01-schema.sql; my onprem-mysql < mysql/02-seed.sql
say "Creating accounts: each gets only what its job needs"
my onprem-mysql <<SQL
CREATE USER 'repl'@'%' IDENTIFIED BY '${MYSQL_REPL_PASSWORD}' REQUIRE SSL;
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';
CREATE USER 'app'@'%' IDENTIFIED BY '${MYSQL_APP_PASSWORD}';
GRANT SELECT, INSERT ON issuing.* TO 'app'@'%';
GRANT UPDATE (status) ON issuing.cards TO 'app'@'%';
CREATE USER 'monitor'@'%' IDENTIFIED BY '${MYSQL_MONITOR_PASSWORD}' WITH MAX_USER_CONNECTIONS 10;
GRANT SELECT, PROCESS, REPLICATION CLIENT, RELOAD ON *.* TO 'monitor'@'%';
CREATE USER 'backup'@'%' IDENTIFIED BY '${MYSQL_BACKUP_PASSWORD}';
GRANT SELECT, SHOW VIEW, TRIGGER, EVENT ON issuing.* TO 'backup'@'%';
GRANT RELOAD, PROCESS, REPLICATION CLIENT, SHOW_ROUTINE ON *.* TO 'backup'@'%';
SQL
myq onprem-mysql "SELECT 'cardholders',COUNT(*) FROM issuing.cardholders UNION ALL SELECT 'cards',COUNT(*) FROM issuing.cards UNION ALL SELECT 'authorisations',COUNT(*) FROM issuing.authorisations"
say "Proving least privilege: the app account must NOT be able to delete"
msg=$(docker exec -e MYSQL_PWD="$MYSQL_APP_PASSWORD" onprem-mysql mysql -uapp -e "DELETE FROM issuing.authorisations LIMIT 1" 2>&1 || true)
grep -q 'ERROR 1142' <<<"$msg" || fail "expected a denial, got: $msg"; echo "denied, as intended: $msg"
