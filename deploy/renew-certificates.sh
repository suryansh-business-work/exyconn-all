#!/usr/bin/env bash
# =============================================================================
# Exyconn — renew TLS certificates and prove nginx serves them. Run ON the server (root).
#
# certbot renews only what is close to expiry, so this is safe to run at any time.
# The exyconn-cert-renew systemd timer (installed by server-setup.sh) runs it twice a day,
# and .github/workflows/ssl-certificates.yml runs it daily to report failures.
#
# Every exyconn.com name in the nginx config is checked, so there is no domain list to keep.
# Exits 1 if one serves an invalid certificate, or one with less than MIN_DAYS left.
# =============================================================================
set -euo pipefail

MIN_DAYS="${MIN_DAYS:-15}"

# One certificate that cannot renew must not stop the check: the check is the verdict.
if ! certbot renew --non-interactive --quiet --deploy-hook "systemctl reload nginx"; then
  echo "!!  certbot renew reported errors (see /var/log/letsencrypt)" >&2
fi

domains="$(nginx -T | awk '$1 == "server_name" {
  for (i = 2; i <= NF; i++) {
    name = $i
    sub(/;$/, "", name)
    if (name ~ /(^|\.)exyconn\.com$/ && name !~ /[*~]/) print name
  }
}' | sort -u)"
[ -n "${domains}" ] || { echo "no exyconn.com server_name in the nginx config" >&2; exit 1; }

failed=()
for domain in ${domains}; do
  served="$(echo | timeout 20 openssl s_client -connect 127.0.0.1:443 \
    -servername "${domain}" -verify_hostname "${domain}" 2>/dev/null || true)"
  if grep -q "Verify return code: 0 (ok)" <<< "${served}" &&
    openssl x509 -noout -checkend $((MIN_DAYS * 86400)) <<< "${served}" >/dev/null 2>&1; then
    echo "OK    ${domain}"
  else
    echo "FAIL  ${domain}"
    failed+=("${domain}")
  fi
done

if [ ${#failed[@]} -gt 0 ]; then
  echo "Certificate invalid or under ${MIN_DAYS} days left: ${failed[*]}" >&2
  exit 1
fi
echo "Every certificate is valid for more than ${MIN_DAYS} days."
