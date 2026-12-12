#!/usr/bin/env bash
# Generate random lab-only passwords, the MongoDB keyfile and the Rundeck login. Never prints them.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -f .env ] && { echo ".env already exists, leaving it alone"; exit 0; }
umask 077
while IFS= read -r line; do
  case "$line" in
    *=) printf '%s%s\n' "$line" "Lab1$(openssl rand -hex 12)" ;;
  esac
done < .env.example > .env
echo "MONGO_KEYFILE=$(openssl rand -base64 48 | tr -d '\n=/+')" >> .env
echo "Wrote .env with $(grep -c = .env) random values (git-ignored, mode 600)."
# Rundeck reads its admin login from this file (git-ignored).
pw=$(grep '^RUNDECK_ADMIN_PASSWORD=' .env | cut -d= -f2)
echo "admin:${pw},user,admin,architect,deploy,build" > rundeck/realm.properties
chmod 644 rundeck/realm.properties   # the container reads it as another user
