#!/usr/bin/env bash
# =============================================================================
# Exyconn — why is the API down? Run ON the server. Read-only: it changes nothing.
#
# Its output lands in the Actions log of a PUBLIC repository, so connection strings,
# hosts, IP addresses, emails and tokens are redacted, and MONGODB_URI is only ever
# described (what kind of host, whether it answers), never printed.
# =============================================================================
set -uo pipefail

redact() {
  sed -E \
    -e 's#mongodb(\+srv)?://[^ "'"'"']+#mongodb://[redacted]#g' \
    -e 's#[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}#[email]#g' \
    -e 's#(ENOTFOUND|EAI_AGAIN) [^ "'"'"',]+#\1 [host]#g' \
    -e 's#[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+:[0-9]{2,5}#[host:port]#g' \
    -e 's#([0-9]{1,3}\.){3}[0-9]{1,3}#[ip]#g' \
    -e 's#[A-Za-z0-9_-]{32,}#[token]#g'
}

host_kind() {
  local host="$1"
  case "${host}" in
    localhost | 127.* | 0.0.0.0) echo "loopback (the container itself, not the server)" ;;
    host.docker.internal) echo "host.docker.internal" ;;
    10.* | 192.168.* | 172.1[6-9].* | 172.2[0-9].* | 172.3[01].*) echo "private IP" ;;
    *.mongodb.net) echo "Atlas" ;;
    *[!0-9.]*.*) echo "DNS name" ;;
    *.*)
      if hostname -I | grep -qwF "${host}"; then
        echo "public IP of THIS server"
      else
        echo "public IP of ANOTHER machine"
      fi
      ;;
    *) echo "single-label name (a container or host alias)" ;;
  esac
}

describe_uri() {
  local file="$1" uri rest authority first host port
  uri="$(grep -E '^MONGODB_URI=' "${file}" 2>/dev/null | head -1 | cut -d= -f2- | tr -d "\"'")"
  if [ -z "${uri}" ]; then
    echo "${file}: no MONGODB_URI"
    return
  fi
  rest="${uri#*://}"
  authority="${rest%%/*}"
  first="${authority##*@}"
  first="${first%%,*}"
  host="${first%%:*}"
  port=27017
  case "${first}" in *:*) port="${first##*:}" ;; esac
  echo "${file}: scheme=${uri%%://*} host=$(host_kind "${host}") port=${port}"
  case "${authority}" in *@*) echo "  has credentials: yes" ;; *) echo "  has credentials: no" ;; esac
  if timeout 6 bash -c "</dev/tcp/${host}/${port}" 2>/dev/null; then
    echo "  reachable from the server: yes"
  else
    echo "  reachable from the server: NO"
  fi
  if docker exec exyconn-website nc -z -w 5 "${host}" "${port}" >/dev/null 2>&1; then
    echo "  reachable from a container: yes"
  else
    echo "  reachable from a container: NO"
  fi
}

echo "== containers that are not healthy"
docker ps -a --filter name=exyconn- --format '{{.Names}} | {{.Status}}' | grep -v '(healthy)'

for name in exyconn-portal-server exyconn-calling-bot-voice; do
  echo "== ${name}: restarts $(docker inspect -f '{{.RestartCount}}' "${name}" 2>/dev/null)"
  docker logs --tail 300 "${name}" 2>&1 |
    grep -iE 'mongo|ECONN|ENOTFOUND|ETIMEDOUT|EAI_AGAIN|auth|server selection|listening|fatal|failed to|error' |
    tail -25 | cut -c1-400 | redact
done

echo "== database connection settings"
for file in /opt/exyconn/.env /opt/exyconn/server.env; do
  describe_uri "${file}"
done

echo "== MongoDB on this server"
systemctl is-active mongod 2>/dev/null | sed 's/^/mongod service: /'
docker ps -a --format '{{.Names}} | {{.Status}} | {{.Networks}} | {{.Ports}}' | grep -i mongo | redact
ss -ltnH 2>/dev/null | awk '$4 ~ /:27017$/ {print "listening on " $4}' | sed -E 's#0\.0\.0\.0#all-interfaces#' | redact
ufw status 2>/dev/null | grep 27017 | redact

echo "== where MONGODB_URI's host name exists"
uri="$(grep -E '^MONGODB_URI=' /opt/exyconn/.env | head -1 | cut -d= -f2- | tr -d "\"'")"
authority="${uri#*://}"
authority="${authority%%/*}"
first="${authority##*@}"
host="${first%%[:,]*}"
for guess in mongo mongodb duncit-mongo exyconn-mongo exyconn-mongodb shared-mongo database db; do
  [ "${host}" = "${guess}" ] && echo "the host name is: ${guess}"
done
echo "docker networks: $(docker network ls --format '{{.Name}}' | tr '\n' ' ')"
docker inspect -f '{{range $net, $cfg := .NetworkSettings.Networks}}duncit-mongo on {{$net}} answers to: {{join $cfg.Aliases " "}} {{join $cfg.DNSNames " "}}{{println}}{{end}}' duncit-mongo
image="$(docker inspect -f '{{.Config.Image}}' exyconn-website)"
for network in $(docker network ls --format '{{.Name}}' | grep -vE '^(host|none)$'); do
  if docker run --rm --network "${network}" --entrypoint getent "${image}" hosts "${host}" >/dev/null 2>&1; then
    echo "${network}: resolves"
  else
    echo "${network}: does not resolve"
  fi
done
docker run --rm --network duncit_default --entrypoint nc "${image}" -z -w 5 duncit-mongo 27017 2>&1 | redact
echo "duncit-mongo:27017 from duncit_default: exit ${PIPESTATUS[0]}"
echo "files that name the host:"
grep -lswF -- "${host}" /etc/hosts /opt/*/docker-compose*.y*ml /opt/*/*.env /opt/*/.env
ls -A /opt/exyconn
exit 0
