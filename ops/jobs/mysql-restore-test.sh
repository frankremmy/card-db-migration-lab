# A backup nobody has restored is a hope. Restore the newest one into a scratch server and check it.
set -euo pipefail
f=$(ls -1t /backups/nightly/*.sql.gz 2>/dev/null | head -1 || true); [ -n "$f" ] || { echo "FAILED: no backup found"; exit 1; }
(cd /backups/nightly && sha256sum -c --quiet "$(basename "$f").sha256") || { echo "FAILED: checksum mismatch on $(basename "$f")"; exit 1; }
age=$(( ($(date +%s) - $(stat -c %Y "$f")) / 3600 )); [ $age -le 26 ] || { echo "FAILED: newest backup is $age hours old"; exit 1; }
D=$(mktemp -d); S=$D/s.sock; chown mysql "$D"; trap 'mysqladmin --no-defaults -uroot -S $S shutdown 2>/dev/null || true; sleep 2; rm -rf "$D"' EXIT
mysqld --no-defaults --initialize-insecure --user=mysql --datadir="$D/data" 2>/dev/null
mysqld --no-defaults --user=mysql --datadir="$D/data" --socket="$S" --skip-networking --mysqlx=OFF --pid-file="$D/pid" >"$D/log" 2>&1 &
for _ in $(seq 1 60); do mysqladmin --no-defaults -uroot -S "$S" ping >/dev/null 2>&1 && break; sleep 1; done
t=$(date +%s); gunzip -c "$f" | mysql --no-defaults -uroot -S "$S"
q() { mysql --no-defaults -uroot -S "$S" -NBe "$1"; }
c=$(q "SELECT COUNT(*) FROM issuing.cards"); a=$(q "SELECT COUNT(*) FROM issuing.authorisations"); o=$(q "SELECT COUNT(*) FROM issuing.authorisations x LEFT JOIN issuing.cards c ON c.id=x.card_id WHERE c.id IS NULL")
[ "$c" -ge 50000 ] && [ "$a" -ge 500000 ] && [ "$o" = 0 ] || { echo "FAILED: cards=$c authorisations=$a orphans=$o"; exit 1; }
echo "OK: $(basename "$f") restored in $(( $(date +%s) - t )) s; cards=$c authorisations=$a orphans=$o"
