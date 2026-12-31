#!/usr/bin/env bash
# =============================================================================
# Exyconn — put the database-backed services back on the network MongoDB runs on.
# Run ON the server. docker-compose.prod.yml does this on every deploy; this repairs a
# running stack without rolling it. Safe to run again.
#
# Changes nothing unless MONGODB_URI's host answers on that network. Prints no part of
# the URI: its output lands in the Actions log of a public repository.
# =============================================================================
set -euo pipefail

NETWORK=duncit_default
SERVICES=(exyconn-portal-server exyconn-tools-api exyconn-calling-bot-voice)

uri="$(grep -E '^MONGODB_URI=' /opt/exyconn/.env | head -1 | cut -d= -f2- | tr -d "\"'")"
authority="${uri#*://}"
authority="${authority%%/*}"
first="${authority##*@}"
first="${first%%,*}"
host="${first%%:*}"
port=27017
case "${first}" in *:*) port="${first##*:}" ;; esac

image="$(docker inspect -f '{{.Config.Image}}' exyconn-website)"
if ! docker run --rm --network "${NETWORK}" --entrypoint nc "${image}" -z -w 5 "${host}" "${port}" >/dev/null 2>&1; then
  echo "The database does not answer on ${NETWORK}: nothing changed." >&2
  exit 1
fi
echo "The database answers on ${NETWORK}."

for name in "${SERVICES[@]}"; do
  if ! docker inspect -f '{{json .NetworkSettings.Networks}}' "${name}" | grep -q "\"${NETWORK}\""; then
    docker network connect "${NETWORK}" "${name}"
  fi
  docker restart "${name}" >/dev/null
  echo "restarted ${name} on ${NETWORK}"
done

# portal-server writes every company's defaults before it listens (start_period 300s).
for _ in $(seq 1 40); do
  status="$(docker inspect -f '{{.State.Health.Status}}' exyconn-portal-server)"
  [ "${status}" = healthy ] && break
  sleep 10
done
docker ps --filter name=exyconn-portal-server --filter name=exyconn-tools-api \
  --filter name=exyconn-calling-bot-voice --format '{{.Names}} | {{.Status}}'
[ "${status}" = healthy ]
