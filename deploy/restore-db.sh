#!/usr/bin/env bash
# =============================================================================
# Exyconn — bring the database container (exyconn-mongo) back from its own compose file
# and restart the services that need it. Run ON the server. Safe to run again.
#
# It never starts a database over an empty directory: that would come up healthy and
# blank, and portal-server would seed it as a new install.
#
# Output lands in the Actions log of a public repository, so the compose file is shown
# by structure only (no environment values).
# =============================================================================
set -euo pipefail

COMPOSE=/opt/exyconn-mongo/docker-compose.yml
NAME=exyconn-mongo
SERVICES=(exyconn-portal-server exyconn-tools-api exyconn-calling-bot-voice)

health() {
  docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$1"
}

echo "== ${COMPOSE} (structure)"
grep -E '^[[:space:]]*([A-Za-z0-9_.-]+:[[:space:]]*$|(image|container_name|external|name):|- [A-Za-z0-9_./-]+(:[A-Za-z0-9_./:-]+)?[[:space:]]*$)' "${COMPOSE}" |
  sed -E 's#([0-9]{1,3}\.){3}[0-9]{1,3}#[ip]#g'

if [ -z "$(docker ps -aq --filter "name=^${NAME}\$")" ]; then
  docker compose -f "${COMPOSE}" up --no-start
fi
data="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/data/db"}}{{.Source}}{{end}}{{end}}' "${NAME}")"
if [ -z "${data}" ] || [ ! -f "${data}/WiredTiger" ]; then
  echo "No existing MongoDB data behind /data/db: the database was NOT started." >&2
  docker volume ls --format '{{.Name}}' | grep -i mongo >&2 || true
  exit 1
fi
echo "Existing data found: $(du -sh "${data}" | cut -f1)"

docker compose -f "${COMPOSE}" up -d
for _ in $(seq 1 30); do
  case "$(health "${NAME}")" in healthy | running) break ;; esac
  sleep 5
done
echo "${NAME}: $(health "${NAME}")"

docker restart "${SERVICES[@]}" >/dev/null
# portal-server writes every company's defaults before it listens (start_period 300s).
for _ in $(seq 1 40); do
  [ "$(health exyconn-portal-server)" = healthy ] && break
  sleep 10
done
docker ps --filter name=exyconn-mongo --filter name=exyconn-portal-server \
  --filter name=exyconn-tools-api --filter name=exyconn-calling-bot-voice \
  --format '{{.Names}} | {{.Status}} | {{.Networks}}'
[ "$(health exyconn-portal-server)" = healthy ]
