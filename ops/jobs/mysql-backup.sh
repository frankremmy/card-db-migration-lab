# Dump from the REPLICA so the primary carries no backup load. Verify, then keep the newest 7.
set -euo pipefail; umask 077; export MYSQL_PWD=$BACKUP_PW
H=onprem-mysql; f=/backups/nightly/issuing-$(date -u +%Y%m%dT%H%M%SZ).sql.gz; mkdir -p /backups/nightly
[ "$(mysql -h $H -ubackup -NBe 'SELECT @@read_only')" = 1 ] || { echo "FAILED: $H is not a read-only replica"; exit 1; }
bash /ops/jobs/mysql-replication-check.sh
mysqldump -h $H -ubackup --single-transaction --no-tablespaces --set-gtid-purged=OFF --routines --triggers --databases issuing | gzip > "$f.part"
gunzip -c "$f.part" | tail -1 | grep -q 'Dump completed' || { echo "FAILED: dump is incomplete"; exit 1; }
mv "$f.part" "$f"; (cd /backups/nightly && sha256sum "$(basename "$f")" > "$(basename "$f").sha256")
ls -1t /backups/nightly/*.sql.gz | tail -n +8 | while read -r old; do rm -f "$old" "$old.sha256"; done
echo "OK: $(basename "$f") $(du -h "$f" | cut -f1); $(ls /backups/nightly/*.sql.gz | wc -l) kept"
