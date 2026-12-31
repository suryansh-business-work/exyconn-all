#!/usr/bin/env bash
# =============================================================================
# Exyconn — nginx + certbot setup. Run ON the server (root).
#
#   scp -r deploy root@148.135.136.107:/opt/exyconn-deploy
#   ssh root@148.135.136.107 'bash /opt/exyconn-deploy/server-setup.sh'
#
# Adds/updates ONLY the Exyconn vhosts, their TLS certs, and the exyconn-prefixed
# security-header / rate-limit snippets they include (deploy/nginx/snippets, http/).
# The opt-in catch-all in deploy/nginx/optional/ is never installed by this script.
#
# Exyconn vhosts:
#   exyconn.com(4000) tools(4001) tools-api(4002)
#   portal(4003) portal-server(4004)
#   plus one portal micro-frontend per module: admin(4020) employee(4021)
#   finance(4022) support(4023) crm(4024) products(4025) legal(4026) hr(4027)
#   marketing(4028) projects(4029) ai(4030) website(4031) tracker(4032)
#
# SAFETY: this script is ADDITIVE. It never disables or deletes other sites.
# This box also hosts duncit (duncit.com + duncit-staging-*); wiping sites-enabled
# would take those offline, so we deliberately do NOT do that. It is idempotent —
# safe to re-run.
# =============================================================================
set -euo pipefail

EMAIL="${CERTBOT_EMAIL:-suryansh@exyconn.com}"
NGINX_AVAILABLE=/etc/nginx/sites-available
NGINX_ENABLED=/etc/nginx/sites-enabled
NGINX_SNIPPETS=/etc/nginx/snippets
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/nginx"
# Rate-limit zones + header maps: http{}-context only, so it rides in with the vhosts
# (sites-enabled is included inside http{}); the 00- prefix loads it first.
HTTP_CONTEXT=00-exyconn-http-context.conf
SNIPPET_INCLUDE='include /etc/nginx/snippets/exyconn-[a-z0-9-]+\.conf;'
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="/root/nginx-backup-${STAMP}.tar.gz"

# Put back the config this run started from when the new one does not pass `nginx -t`,
# so a failed run never leaves a config that breaks the next reload (e.g. certbot renew).
# The backup holds every site on the host, so it is only used when it is readable.
rollback() {
  echo "!!  nginx -t failed — restoring the previous config from ${BACKUP}" >&2
  if tar -tzf "${BACKUP}" >/dev/null 2>&1; then
    rm -f "${NGINX_SNIPPETS}"/exyconn-*.conf
    rm -rf "${NGINX_AVAILABLE}" "${NGINX_ENABLED}"
    tar -xzf "${BACKUP}" -C /etc/nginx
    nginx -t >&2 && echo "    previous config restored; nginx was not reloaded" >&2
  else
    echo "    backup unreadable — fix the config by hand; nginx was not reloaded" >&2
  fi
  exit 1
}

# certbot-managed vhosts are never overwritten (that would strip their TLS blocks), so
# the snippet includes are synced into them instead: every server_name line gets exactly
# the exyconn snippet includes the repo's copy of that vhost has. Idempotent.
sync_snippet_includes() {
  local src="$1" dst="$2" includes tmp
  includes="$(grep -oE "${SNIPPET_INCLUDE}" "${src}" | sort -u || true)"
  [ -n "${includes}" ] || return 0
  tmp="$(mktemp)"
  grep -vE "${SNIPPET_INCLUDE}" "${dst}" | INCLUDES="${includes}" awk '
    { print }
    /^[[:space:]]*server_name[[:space:]]/ {
      match($0, /^[[:space:]]*/)
      indent = substr($0, 1, RLENGTH)
      n = split(ENVIRON["INCLUDES"], list, "\n")
      for (i = 1; i <= n; i++) print indent list[i]
    }
  ' > "${tmp}"
  cat "${tmp}" > "${dst}"
  rm -f "${tmp}"
}

# Hosts that moved to another vhost file, as "host|the file that serves it now". Installs
# only ever add blocks, so the old ones stay in the certbot-managed file they lived in, and
# nginx answers HTTPS from whichever it read first: whatsapp-demo.exyconn.com kept serving
# the old app instead of redirecting to demos.exyconn.com. Their old blocks are removed from
# every other Exyconn vhost (other sites on the host are never read); certbot then puts TLS
# on the new home in step 4. Rolled back with everything else if `nginx -t` fails.
RETIRED_HOSTS=(
  "whatsapp-demo.exyconn.com|demos.exyconn.com.conf"
)

retire_moved_hosts() {
  local entry host home conf name installed tmp
  for entry in "${RETIRED_HOSTS[@]}"; do
    IFS='|' read -r host home <<< "${entry}"
    for conf in "${SRC_DIR}"/*.conf; do
      name="$(basename "${conf}")"
      installed="${NGINX_AVAILABLE}/${name}"
      [ "${name}" = "${home}" ] && continue
      grep -qE "server_name[[:space:]]+[^;]*\b${host//./\\.}\b" "${installed}" 2>/dev/null || continue
      tmp="$(mktemp)"
      awk -v drop="${host}" '
        /^server[[:space:]]*\{/ && depth == 0 { inblock = 1; buf = "" }
        inblock {
          buf = buf $0 "\n"
          depth += gsub(/\{/, "{")
          depth -= gsub(/\}/, "}")
          if (depth == 0) {
            if (buf !~ "server_name[ \t]+[^;]*" drop "[ \t;]") { printf "%s", buf }
            inblock = 0
          }
          next
        }
        { print }
      ' "${installed}" > "${tmp}"
      cat "${tmp}" > "${installed}"
      rm -f "${tmp}"
      echo "    removed the retired ${host} blocks from ${name} (it is served by ${home})"
    done
  done
}

# certbot -d args per certificate
DOMAINS=(
  "exyconn.com|www.exyconn.com"
  "tools.exyconn.com"
  "tools-api.exyconn.com"
  "portal.exyconn.com"
  "portal-server.exyconn.com"
  "admin.exyconn.com"
  "employee.exyconn.com"
  "finance.exyconn.com"
  "support.exyconn.com"
  "crm.exyconn.com"
  "products.exyconn.com"
  "legal.exyconn.com"
  "hr.exyconn.com"
  "marketing.exyconn.com"
  "projects.exyconn.com"
  "ai.exyconn.com"
  "website.exyconn.com"
  "tracker.exyconn.com"
  "tech.exyconn.com"
  "it.exyconn.com"
  "compliance.exyconn.com"
  "social.exyconn.com"
  "whatsapp-demo.exyconn.com"
  "demos.exyconn.com"
  "clienthub.exyconn.com"
  "mcp.exyconn.com"
  "agents.exyconn.com"
  "developers.exyconn.com"
  "vendors.exyconn.com"
  "status.exyconn.com"
)

echo "==> 1/5  Backing up current nginx config to ${BACKUP}"
mkdir -p "${NGINX_SNIPPETS}"
tar -czf "${BACKUP}" -C /etc/nginx sites-available sites-enabled snippets 2>/dev/null || true

echo "==> 2/5  Ensuring nginx + certbot are installed"
command -v nginx   >/dev/null || { apt-get update && apt-get install -y nginx; }
command -v certbot >/dev/null || { apt-get update && apt-get install -y certbot python3-certbot-nginx; }

echo "==> 3/5  Installing the Exyconn vhosts (other sites are left untouched)"
install -m 644 "${SRC_DIR}"/snippets/exyconn-*.conf "${NGINX_SNIPPETS}/"
install -m 644 "${SRC_DIR}/http/${HTTP_CONTEXT}" "${NGINX_AVAILABLE}/${HTTP_CONTEXT}"
ln -sf "${NGINX_AVAILABLE}/${HTTP_CONTEXT}" "${NGINX_ENABLED}/${HTTP_CONTEXT}"
echo "    installed security-header/rate-limit snippets and ${HTTP_CONTEXT}"
for conf in "${SRC_DIR}"/*.conf; do
  name="$(basename "${conf}")"
  installed="${NGINX_AVAILABLE}/${name}"
  # certbot rewrites these files in place to add the 443 block. Don't clobber a vhost
  # that already has TLS wired up, or we'd strip its cert config on every re-run.
  if grep -q "listen 443" "${installed}" 2>/dev/null; then
    # ...but a new app added to this repo's conf would then never land on the server.
    # That is how tech/it/status stayed unrouted for weeks. Append only the server
    # blocks whose server_name is missing, leaving certbot's existing blocks alone.
    missing=""
    while read -r host; do
      grep -qE "^[[:space:]]*server_name[[:space:]]+.*\b${host//./\\.}\b" "${installed}" || missing="${missing} ${host}"
    done < <(grep -hoE "^[[:space:]]*server_name[[:space:]]+[^;]+;" "${conf}" | sed -E 's/^[[:space:]]*server_name[[:space:]]+//; s/;$//' | tr ' ' '\n' | grep -v '^$' | sort -u)

    if [ -z "${missing}" ]; then
      echo "    ${name} already has TLS and every host — leaving as-is"
    else
      echo "    ${name} already has TLS but is missing:${missing} — appending those blocks"
      for host in ${missing}; do
        awk -v want="${host}" '
          /^server[[:space:]]*\{/ && depth == 0 { inblock = 1; buf = "" }
          inblock {
            buf = buf $0 "\n"
            depth += gsub(/\{/, "{")
            depth -= gsub(/\}/, "}")
            if (depth == 0) {
              if (buf ~ "server_name[ \t]+[^;]*[ \t]*" want "[ \t]*;") { printf "\n%s", buf }
              inblock = 0
            }
          }
        ' "${conf}" >> "${installed}"
      done
    fi
    sync_snippet_includes "${conf}" "${installed}"
  else
    cp "${conf}" "${installed}"
    echo "    installed ${name}"
  fi
  ln -sf "${installed}" "${NGINX_ENABLED}/${name}"
done
retire_moved_hosts
nginx -t || rollback
systemctl reload nginx

echo "==> 4/5  Obtaining/renewing TLS certificates (certbot skips ones already valid)"
# Certbot runs one instance per host, and this box is shared: a duncit deploy or a renew
# timer can hold the lock while we run (the snap renew at 06:29/18:31 UTC holds it for
# over 5 minutes). "Busy" is not "missing", so wait for the lock (up to 10 minutes)
# instead of reporting every remaining domain as without TLS.
certbot_when_free() {
  local attempt out
  for attempt in $(seq 1 40); do
    if out="$(certbot "$@" 2>&1)"; then
      echo "${out}"
      return 0
    fi
    echo "${out}"
    grep -q "Another instance of Certbot is already running" <<< "${out}" || return 1
    echo "    certbot is busy (attempt ${attempt}/40) — retrying in 15s"
    sleep 15
  done
  return 1
}

# One certificate per domain, and a failure on one (e.g. DNS not propagated yet)
# must not abort the rest — report them together at the end instead.
FAILED=()
for entry in "${DOMAINS[@]}"; do
  args=()
  IFS='|' read -ra names <<< "${entry}"
  for n in "${names[@]}"; do args+=("-d" "${n}"); done
  echo "    certbot: ${entry}"
  if ! certbot_when_free --nginx --non-interactive --agree-tos -m "${EMAIL}" --redirect --keep-until-expiring "${args[@]}"; then
    FAILED+=("${entry}")
  fi
done

nginx -t && systemctl reload nginx

echo "==> 5/5  Scheduling certificate renewal (twice a day)"
install -m 700 "$(dirname "${SRC_DIR}")/renew-certificates.sh" /usr/local/sbin/exyconn-renew-certificates
cat >/etc/systemd/system/exyconn-cert-renew.service <<'UNIT'
[Unit]
Description=Exyconn TLS certificate renewal
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/exyconn-renew-certificates
UNIT

cat >/etc/systemd/system/exyconn-cert-renew.timer <<'UNIT'
[Unit]
Description=Twice-daily Exyconn TLS certificate renewal

[Timer]
OnCalendar=*-*-* 03,15:00:00
RandomizedDelaySec=1h
Persistent=true

[Install]
WantedBy=timers.target
UNIT

systemctl daemon-reload
systemctl enable --now exyconn-cert-renew.timer

echo "==> Done. The Exyconn sites are served over HTTPS; all other sites untouched."
echo "    Backup of the previous config: ${BACKUP}"
if [ ${#FAILED[@]} -gt 0 ]; then
  echo "    TLS still missing for: ${FAILED[*]}"
  echo "    Check each one's DNS A record points at this host, then re-run this script."
  exit 1
fi
