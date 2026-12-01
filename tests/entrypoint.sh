#!/usr/bin/env bash
# Trust the lab CA in Chromium's NSS database, then run the e2e script.
set -euo pipefail
mkdir -p "$HOME/.pki/nssdb"
certutil -d "sql:$HOME/.pki/nssdb" -N --empty-password 2>/dev/null || true
certutil -d "sql:$HOME/.pki/nssdb" -A -t "C,," -n identity-lab-ca -i /etc/idlab/ca.crt
# background: other staff's logins for the evidence packs (background.py).
if [[ "${1:-}" == background ]]; then shift; exec python3 /tests/background.py "$@"; fi
exec python3 /tests/e2e.py "$@"
