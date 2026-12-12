#!/usr/bin/env bash
# Remove ONLY this lab's containers, networks and volumes (compose project: card-db-lab).
cd "$(dirname "$0")/.."
read -r -p "Delete all card-db-lab containers and data? [y/N] " a; [ "$a" = y ] || exit 0
docker compose --profile '*' down -v
