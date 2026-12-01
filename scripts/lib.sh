# shellcheck shell=bash
# Shared helpers for identity-lab scripts. Source this file; don't execute it.

set -euo pipefail

LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CERTS_DIR="$LAB_ROOT/certs"
STATE_DIR="$LAB_ROOT/.state"
ENV_FILE="$LAB_ROOT/.env"

if [[ -t 1 ]]; then
  C_RED=$'\e[31m' C_GRN=$'\e[32m' C_YLW=$'\e[33m' C_BLU=$'\e[34m' C_OFF=$'\e[0m'
else
  C_RED="" C_GRN="" C_YLW="" C_BLU="" C_OFF=""
fi

log()  { printf '%s==>%s %s\n' "$C_BLU" "$C_OFF" "$*"; }
ok()   { printf '%s ok %s %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn() { printf '%swarn%s %s\n' "$C_YLW" "$C_OFF" "$*" >&2; }
die()  { printf '%sfail%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

require() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
  done
}

# Load .env into the environment without echoing anything.
load_env() {
  [[ -f "$ENV_FILE" ]] || die ".env not found -- run scripts/setup.sh first"
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
  local v
  for v in LAB_HOST KC_PORT SAML_SP_PORT OIDC_RP_PORT PROXY_KC_PORT PROXY_SAML_SP_PORT PROXY_OIDC_RP_PORT EGRESS_OIDC_RP_PORT PROXY_EDGE_RP_PORT API_PORT PROXY_MTLS_PORT OIDC_PROXIED_CLIENT_SECRET OIDC_EGRESS_CLIENT_SECRET OIDC_EDGE_CLIENT_SECRET EGRESS_PROXY_PASSWORD KC_ADMIN_USER KC_ADMIN_PASSWORD LDAP_BIND_PASSWORD RADIUS_LDAP_BIND_PASSWORD RADIUS_SECRET GRACE_TOTP_SECRET HEIDI_TOTP_SECRET; do
    [[ -n "${!v:-}" ]] || die "$v is missing from .env -- re-run scripts/setup.sh"
  done
}

compose() { docker compose --project-directory "$LAB_ROOT" "$@"; }

# Issue a certificate signed by the lab CA.
#   issue_cert <out-prefix> <common-name> <not-before> <not-after> <server|signing|client> [san]
# Dates are anything GNU `date -d` understands ("now", "-30 days", ...).
# Uses `openssl ca` so certificates can be backdated (needed for the
# expired-signing-cert scenario) on OpenSSL 3.0 as well as newer versions.
issue_cert() {
  local out="$1" cn="$2" nb="$3" na="$4" profile="$5" san="${6:-}"
  local tmp start end
  tmp="$(mktemp -d)"
  start="$(date -u -d "$nb" +%Y%m%d%H%M%SZ)"
  end="$(date -u -d "$na" +%Y%m%d%H%M%SZ)"
  touch "$tmp/index.txt"
  openssl rand -hex 16 >"$tmp/serial"
  cat >"$tmp/ca.cnf" <<CNF
[ ca ]
default_ca = lab
[ lab ]
database        = $tmp/index.txt
new_certs_dir   = $tmp
serial          = $tmp/serial
default_md      = sha256
policy          = any
unique_subject  = no
copy_extensions = none
[ any ]
commonName = supplied
[ server ]
basicConstraints = critical,CA:FALSE
keyUsage         = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName   = ${san:-DNS:$cn}
[ signing ]
basicConstraints = critical,CA:FALSE
keyUsage         = critical,digitalSignature
[ client ]
basicConstraints = critical,CA:FALSE
keyUsage         = critical,digitalSignature
extendedKeyUsage = clientAuth
CNF
  ( umask 077; openssl req -new -newkey rsa:2048 -nodes -keyout "$out.key" \
      -out "$tmp/req.csr" -subj "/O=identity-lab/CN=$cn" 2>/dev/null )
  openssl ca -batch -notext -config "$tmp/ca.cnf" \
    -cert "$CERTS_DIR/ca.crt" -keyfile "$CERTS_DIR/ca.key" \
    -in "$tmp/req.csr" -out "$out.crt" \
    -startdate "$start" -enddate "$end" -extensions "$profile" 2>/dev/null \
    || { rm -rf "$tmp"; die "openssl ca failed issuing $cn"; }
  chmod 644 "$out.crt"
  rm -rf "$tmp"
}

# PEM certificate body as a single base64 line (the format SAML metadata uses).
cert_b64() { openssl x509 -in "$1" -outform DER | base64 -w0; }

# --- Keycloak Admin REST API ---------------------------------------------------
# Calls go to https://$LAB_HOST:$KC_PORT pinned to 127.0.0.1 (so LAN DNS is not
# needed) and verify TLS against the lab CA. The admin password is passed on
# stdin, never on a command line.
_KC_TOKEN="" _KC_TOKEN_AT=0

# LAB_HOST, KC_PORT etc. come from .env via load_env.
# shellcheck disable=SC2153
kc_curl() {
  curl -sS --fail-with-body --cacert "$CERTS_DIR/ca.crt" \
    --resolve "$LAB_HOST:$KC_PORT:127.0.0.1" "$@"
}

kc_token() {
  if [[ -z "$_KC_TOKEN" ]] || (( $(date +%s) - _KC_TOKEN_AT > 40 )); then
    _KC_TOKEN="$(printf '%s' "$KC_ADMIN_PASSWORD" | kc_curl \
      "https://$LAB_HOST:$KC_PORT/realms/master/protocol/openid-connect/token" \
      -d grant_type=password -d client_id=admin-cli \
      --data-urlencode "username=$KC_ADMIN_USER" --data-urlencode "password@-" \
      | jq -r .access_token)" || die "could not get a Keycloak admin token (is the lab up?)"
    _KC_TOKEN_AT="$(date +%s)"
  fi
}

# kc_api <METHOD> <path under /admin/realms> [json-body]
kc_api() {
  local method="$1" path="$2" body="${3:-}"
  kc_token
  local args=(-X "$method" -H "Authorization: Bearer $_KC_TOKEN")
  [[ -n "$body" ]] && args+=(-H "Content-Type: application/json" --data-binary @-)
  printf '%s' "$body" | kc_curl "${args[@]}" "https://$LAB_HOST:$KC_PORT/admin/realms$path"
}

REALM=idlab

# --- Scenarios -------------------------------------------------------------------
# Each scenarios/<name>.sh defines:
#   SCENARIO_SUMMARY   one line for status output
#   SCENARIO_RUNBOOK   path of the runbook
#   SCENARIO_APP       saml|oidc|saml-proxy|oidc-proxy|oidc-egress|oidc-edge|radius|mtls  -- which login
#                      shows the failure (*-proxy: the app copies behind the reverse proxy;
#                      oidc-egress: the OIDC RP whose back channel goes through Squid;
#                      oidc-edge: the OIDC RP behind the reverse proxy on plain HTTP;
#                      radius: an Access-Request from the NAS, docker compose exec nas nas-auth;
#                      mtls: a request to the proxy's mutual-TLS route with the client's certificate;
#                      oidc-api, oidc-api-late, oidc-cors: the direct OIDC RP calling the API from
#                      its debug page, itself or (oidc-cors) from the browser;
#                      oidc-stale: the direct OIDC RP, signing in on a Keycloak login page
#                      that has been open for 30 s; oidc-bookmark: a saved Keycloak login
#                      URL opened with no cookies; oidc-shared-pc: the OIDC RP login at a
#                      computer someone left signed in to Keycloak, see wrong-account.sh;
#                      oidc-pc-signin, oidc-pc-signout: leaving that session, ending it)
#   SCENARIO_EXPECT    text the user sees when it is broken (asserted by test.sh)
#   SCENARIO_SEEN_AT   where that text appears, for break.sh's instructions
#   SCENARIO_LOG       "<service> <grep -E pattern>" -- log evidence (asserted by test.sh)
#   SCENARIO_LOG_ABSENT optional, instead of SCENARIO_LOG: "<service> <pattern>" that must
#                      NOT appear, for a failure the software doesn't log
#   SCENARIO_USER      optional: demo user who sees the failure (default alice)
#   SCENARIO_UNAFFECTED optional: "<app> <user>" who must still log in while broken
#   SCENARIO_FIX_HEADING optional: for a runbook whose Fix section serves several scenarios, the bold
#                      line (without the **) that heads this scenario's steps; the answer key takes the
#                      first step after it
#   SCENARIO_ALSO      optional: what scenario_also_check proves; test.sh runs it while broken
#   scenario_detect    print "broken|healthy|unknown<TAB>detail", from live lab state
#   scenario_break / scenario_fix
SCENARIOS_DIR="$LAB_ROOT/scenarios"

scenario_names() {
  local f
  for f in "$SCENARIOS_DIR"/*.sh; do basename "$f" .sh; done
}

load_scenario() {
  local name="$1"
  [[ "$name" =~ ^[a-z0-9-]+$ && -f "$SCENARIOS_DIR/$name.sh" ]] \
    || die "unknown scenario '$name' (available: $(scenario_names | tr '\n' ' '))"
  unset -f scenario_detect scenario_break scenario_fix scenario_also_check
  unset SCENARIO_USER SCENARIO_UNAFFECTED SCENARIO_FIX_HEADING SCENARIO_ALSO SCENARIO_LOG SCENARIO_LOG_ABSENT
  # shellcheck disable=SC1090
  source "$SCENARIOS_DIR/$name.sh"
}

scenario_state() { scenario_detect | cut -f1; }

app_url()   {
  case "$1" in
    saml)       echo "https://$LAB_HOST:$SAML_SP_PORT/" ;;
    oidc|oidc-api*|oidc-cors|oidc-stale|oidc-bookmark|oidc-pc-*|oidc-shared-pc) echo "https://$LAB_HOST:$OIDC_RP_PORT/" ;;
    saml-proxy) echo "https://$LAB_HOST:$PROXY_SAML_SP_PORT/" ;;
    oidc-proxy) echo "https://$LAB_HOST:$PROXY_OIDC_RP_PORT/" ;;
    oidc-egress) echo "https://$LAB_HOST:$EGRESS_OIDC_RP_PORT/" ;;
    oidc-edge)  echo "https://$LAB_HOST:$PROXY_EDGE_RP_PORT/" ;;
    mtls)       echo "https://$LAB_HOST:$PROXY_MTLS_PORT/" ;;
  esac
}
app_title() { case "$1" in saml|saml-proxy) echo "SAML" ;; oidc*) echo "OIDC" ;; esac; }

# user_has_totp <user> -- the user has an authenticator (a <USER>_TOTP_SECRET in .env).
# Only plain names can have one: partner-client, for one, would make no variable name.
user_has_totp() { [[ "$1" =~ ^[a-z]+$ ]] || return 1; local v="${1^^}_TOTP_SECRET"; [[ -n "${!v:-}" ]]; }
# The extra step for an MFA user, if <user> is one.
_otp_hint() {
  user_has_totp "$1" || return 0
  printf '\n         Then type the code from %s'"'"'s authenticator app:  scripts/authenticator.sh code %s' "$1" "$1"
}

# How to see the current scenario's failure (after break.sh).
print_try_it() {
  local t u; t="$(app_title "$SCENARIO_APP")" u="${SCENARIO_USER:-alice}"
  if [[ "$SCENARIO_APP" == mtls ]]; then
    cat <<TXT

    Try it:
      1. Call the route as the partner system does, with whatever certificate it has now:
           curl -sS --cacert certs/ca.crt $(mtls_cert_args | sed "s|^$LAB_ROOT/||" | tr '\n' ' ')$(app_url mtls)
      2. Expect, $SCENARIO_SEEN_AT:
           $SCENARIO_EXPECT
         Then see why in the proxy's log:  docker compose logs proxy | grep 8189
    Runbook: $SCENARIO_RUNBOOK
    Undo:    scripts/fix.sh $1
TXT
    return
  fi
  if [[ "$SCENARIO_APP" == radius ]]; then
    cat <<TXT

    Try it:
      1. Send a login from the NAS:  docker compose exec nas nas-auth $u
         and enter the demo password (DEMO_PASSWORD in .env).$(_otp_hint "$u" | sed 's/Then type/If the NAS asks, type/')
      2. Expect, $SCENARIO_SEEN_AT:
           $SCENARIO_EXPECT
    Runbook: $SCENARIO_RUNBOOK
    Undo:    scripts/fix.sh $1
TXT
    return
  fi
  if [[ "$SCENARIO_APP" == oidc-shared-pc ]]; then
    cat <<TXT

    Try it (the lab has left carol's Keycloak session open in a saved browser state;
    scripts/test.sh uses it. In a real browser, do the same by hand):
      1. In a NEW private window, go to $(app_url oidc), click "Log in with OIDC", sign in
         as carol, then click "Clear local session" (that signs out of the app, not of Keycloak).
         Leave the window open: this is the shared PC.
      2. In the same window go to $(app_url oidc) again, click "Log in with OIDC" and, if you
         were asked, sign in as alice.
      3. Expect, $SCENARIO_SEEN_AT:
           $SCENARIO_EXPECT
    Runbook: $SCENARIO_RUNBOOK
    Undo:    scripts/fix.sh $1  (signs carol out of Keycloak, in the lab's saved browser)
TXT
    return
  fi
  cat <<TXT

    Try it:
      1. Open a NEW private/incognito window. An existing app or Keycloak
         session in a normal window can hide the error.
      2. Go to $(app_url "$SCENARIO_APP") and click "Log in with $t" (sign in as $u if asked).$(_otp_hint "$u")
      3. Expect, $SCENARIO_SEEN_AT:
           $SCENARIO_EXPECT
    Runbook: $SCENARIO_RUNBOOK
    Undo:    scripts/fix.sh $1
TXT
}

# How to confirm recovery (after fix.sh).
print_confirm() {
  local t u; t="$(app_title "$SCENARIO_APP")" u="${SCENARIO_USER:-alice}"
  if [[ "$SCENARIO_APP" == mtls ]]; then
    cat <<TXT

    Confirm recovery: curl -sS --cacert certs/ca.crt $(mtls_cert_args | sed "s|^$LAB_ROOT/||" | tr '\n' ' ')$(app_url mtls)
    should answer {"client_certificate":"accepted",...}. scripts/status.sh should show
    $1 as healthy.
TXT
    return
  fi
  if [[ "$SCENARIO_APP" == radius ]]; then
    cat <<TXT

    Confirm recovery: docker compose exec nas nas-auth $u, enter the demo
    password, and expect "nas: Access-Accept". scripts/status.sh should show
    $1 as healthy.
TXT
    return
  fi
  if [[ "$SCENARIO_APP" == oidc-shared-pc ]]; then
    cat <<TXT

    Confirm recovery: in the browser that was left signed in, sign out of Keycloak
    (its logout page, or the account console's Sign out), then go to $(app_url oidc),
    click "Log in with OIDC": Keycloak must now ask for a username and password.
    scripts/status.sh should show $1 as healthy.
TXT
    return
  fi
  cat <<TXT

    Confirm recovery: in a NEW private window, go to $(app_url "$SCENARIO_APP"),
    click "Log in with $t" and sign in as $u$(user_has_totp "$u" && printf ' (code: scripts/authenticator.sh code %s)' "$u"). You should land on the
    "$t login succeeded" page. scripts/status.sh should show $1 as healthy.
TXT
}

# --- SAML SP trust -----------------------------------------------------------------
IDP_PIN_FILE="$STATE_DIR/saml-sp/idp-signing.pem"

# Signing certificates in the realm's SAML metadata, one base64 DER per line.
idp_metadata_certs() {
  kc_curl "https://$LAB_HOST:$KC_PORT/realms/$REALM/protocol/saml/descriptor" \
    | grep -o '<ds:X509Certificate>[^<]*' | sed 's/<ds:X509Certificate>//'
}

b64_to_pem() { printf -- '-----BEGIN CERTIFICATE-----\n%s\n-----END CERTIFICATE-----\n' "$(fold -w64 <<<"$1")"; }

# Base64 DER bodies of the certificates pinned on the SP, one per line.
pinned_certs() {
  [[ -f "$IDP_PIN_FILE" ]] || return 0
  awk '/-----BEGIN CERTIFICATE-----/{c="";next} /-----END CERTIFICATE-----/{print c;next} {c=c $0}' "$IDP_PIN_FILE"
}

# Pin the currently valid signing certificates from the IdP metadata on the SP,
# the way an admin pastes the IdP certificate into a SaaS app at onboarding.
pin_idp_cert() {
  local tmp c n=0
  tmp="$(mktemp "$STATE_DIR/saml-sp/.pin.XXXXXX")"
  while read -r c; do
    [[ -n "$c" ]] || continue
    if b64_to_pem "$c" | openssl x509 -noout -checkend 0 >/dev/null; then
      b64_to_pem "$c" >>"$tmp"; n=$((n + 1))
    fi
  done < <(idp_metadata_certs)
  (( n > 0 )) || { rm -f "$tmp"; die "IdP metadata has no valid signing certificate to pin"; }
  chmod 644 "$tmp"
  mv "$tmp" "$IDP_PIN_FILE"
  echo "$n"
}

# --- Reverse proxy -----------------------------------------------------------------
# The proxy-* scenarios each own one include file in .state/proxy/ (mounted at
# /etc/nginx/idlab/ in the proxy; healthy defaults in proxy/defaults/).
PROXY_STATE_DIR="$STATE_DIR/proxy"
PROXY_DEFAULTS_DIR="$LAB_ROOT/proxy/defaults"

proxy_running() { [[ -n "$(compose ps -q --status running proxy 2>/dev/null)" ]]; }

# Directives in an include file as the proxy sees it (comments and blank
# lines dropped, whitespace squeezed), one per line.
# A file of comments only (some healthy Squid defaults) has no directives:
# grep's "no lines" status 1 is not an error.
_proxy_directives() { { grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' || (( $? == 1 )); } | tr -s ' \t' ' '; }
proxy_conf_live()    { compose exec -T proxy cat "/etc/nginx/idlab/$1" | _proxy_directives; }
proxy_conf_default() { _proxy_directives <"$PROXY_DEFAULTS_DIR/$1"; }

# proxy_conf_set <file> -- replace an include file with stdin, then test and
# reload nginx, the way an admin edits the config and runs `nginx -s reload`.
# If nginx rejects the result, the previous file is put back.
proxy_conf_set() {
  local f="$PROXY_STATE_DIR/$1" tmp
  tmp="$(mktemp "$PROXY_STATE_DIR/.$1.XXXXXX")"
  cat >"$tmp"; chmod 644 "$tmp"
  cp -p "$f" "$f.prev"
  mv "$tmp" "$f"
  # The reload's "signal process started" notice is only shown on failure.
  # shellcheck disable=SC2016  # expanded by the proxy's shell, not this one
  if ! compose exec -T proxy sh -c 'nginx -t -q && { out="$(nginx -s reload 2>&1)" || { echo "$out" >&2; exit 1; }; }'; then
    mv "$f.prev" "$f"
    die "nginx rejected the new $1; the previous file is back in place"
  fi
  rm -f "$f.prev"
  sleep 1   # let the new worker processes take over
}

# proxy_conf_restore <file> -- back to the healthy default.
proxy_conf_restore() { proxy_conf_set "$1" <"$PROXY_DEFAULTS_DIR/$1"; }

# proxy_conf_detect <file> <broken-detail> -- healthy when the live file has the
# default's directives, otherwise broken.
proxy_conf_detect() {
  proxy_running || { printf 'unknown\tthe proxy container is not running\n'; return; }
  _conf_detect proxy_conf_live proxy_conf_default "$@"
}

# _conf_detect <live-fn> <default-fn> <file> <broken-detail>
_conf_detect() {
  local live shown
  live="$("$1" "$3" 2>/dev/null)" || { printf 'unknown\tcould not read %s in the container\n' "$3"; return; }
  shown="$(tr '\n' ' ' <<<"$live" | sed 's/ $//')"
  if [[ "$live" == "$("$2" "$3")" ]]; then
    printf 'healthy\t%s: %s\n' "$3" "${shown:-(no directives)}"
  else
    printf 'broken\t%s: %s (%s)\n' "$3" "${shown:-(no directives)}" "$4"
  fi
}

# --- Egress proxy (Squid) ------------------------------------------------------------
# The proxy-* egress scenarios each own one include file in .state/squid/
# (mounted at /etc/squid/idlab/ in squid; healthy defaults in squid/defaults/),
# except proxy-bypass, which owns the RP's proxy settings in
# .state/oidc-rp-egress/proxy.env.
SQUID_STATE_DIR="$STATE_DIR/squid"
SQUID_DEFAULTS_DIR="$LAB_ROOT/squid/defaults"

squid_running() { [[ -n "$(compose ps -q --status running squid 2>/dev/null)" ]]; }
squid_conf_live()    { compose exec -T squid cat "/etc/squid/idlab/$1" | _proxy_directives; }
squid_conf_default() { _proxy_directives <"$SQUID_DEFAULTS_DIR/$1"; }

# squid_conf_set <file> -- replace an include file with stdin, then check and
# reconfigure Squid (`squid -k parse && squid -k reconfigure`), as an admin
# would. If Squid rejects the result, the previous file is put back.
squid_conf_set() {
  local f="$SQUID_STATE_DIR/$1" tmp
  tmp="$(mktemp "$SQUID_STATE_DIR/.$1.XXXXXX")"
  cat >"$tmp"; chmod 644 "$tmp"
  cp -p "$f" "$f.prev"
  mv "$tmp" "$f"
  # parse prints every line it reads; only show it when it fails.
  # shellcheck disable=SC2016  # expanded by the squid container's shell, not this one
  if ! compose exec -T squid sh -c 'out="$(squid -k parse -f /etc/squid/squid.conf 2>&1)" || { echo "$out" >&2; exit 1; }; out="$(squid -k reconfigure -f /etc/squid/squid.conf 2>&1)" || { echo "$out" >&2; exit 1; }'; then
    mv "$f.prev" "$f"
    die "squid rejected the new $1; the previous file is back in place"
  fi
  rm -f "$f.prev"
  sleep 2   # reconfigure is asynchronous: let Squid reopen its port
}

# squid_conf_restore <file> -- back to the healthy default.
squid_conf_restore() { squid_conf_set "$1" <"$SQUID_DEFAULTS_DIR/$1"; }

# squid_conf_detect <file> <broken-detail> -- as proxy_conf_detect, for Squid.
squid_conf_detect() {
  squid_running || { printf 'unknown\tthe squid container is not running\n'; return; }
  _conf_detect squid_conf_live squid_conf_default "$@"
}

# The OIDC RP's own proxy settings (proxy-bypass). They are environment
# variables, so a change means recreating the container, as redeploying the
# app would; nothing else is restarted.
EGRESS_ENV_FILE="$STATE_DIR/oidc-rp-egress/proxy.env"
EGRESS_ENV_DEFAULT="$SQUID_DEFAULTS_DIR/oidc-rp-egress.env"

egress_rp_running() { [[ -n "$(compose ps -q --status running oidc-rp-egress 2>/dev/null)" ]]; }
# As the app's process sees them, in the env file's format. (The argument is
# unused; _conf_detect passes the file name.)
# shellcheck disable=SC2016  # expanded by the RP container's shell, not this one
egress_env_live()    { compose exec -T oidc-rp-egress sh -c 'printf "HTTPS_PROXY=%s\nNO_PROXY=%s\n" "${HTTPS_PROXY-}" "${NO_PROXY-}"'; }
egress_env_default() { _proxy_directives <"$EGRESS_ENV_DEFAULT"; }

# Recreating the container drops its logs, and with them the failed logins, so
# egress_env_set saves them first: one folder per save, newest 5 kept, each laid
# out as identity-support-splunk's `hec_send.py replay <folder>` expects
# (logs/<service>.log, `docker logs --timestamps` lines).
EGRESS_LOGS_DIR="$STATE_DIR/oidc-rp-egress/logs"
EGRESS_LOGS_KEEP=5

# egress_logs_save -- save the running container's logs; prints the file's path.
egress_logs_save() {
  local id dir old
  id="$(compose ps -q oidc-rp-egress 2>/dev/null)"
  [[ -n "$id" ]] || return 0
  dir="$EGRESS_LOGS_DIR/$(date -u +%Y%m%dT%H%M%SZ)/logs"
  mkdir -p "$dir"
  # Both streams, in time order, as the sender's docker mode reads them.
  docker logs --timestamps "$id" 2>&1 | sort -s -k1,1 >"$dir/oidc-rp-egress.log"
  while read -r old; do rm -rf "$old"; done \
    < <(find "$EGRESS_LOGS_DIR" -mindepth 1 -maxdepth 1 -type d | sort -r | tail -n +$((EGRESS_LOGS_KEEP + 1)))
  echo "$dir/oidc-rp-egress.log"
}

# egress_env_set -- replace the RP's proxy settings with stdin and recreate it,
# after saving the old container's logs.
egress_env_set() {
  local tmp out saved
  tmp="$(mktemp "${EGRESS_ENV_FILE%/*}/.proxy.env.XXXXXX")"
  cat >"$tmp"; chmod 644 "$tmp"
  mv "$tmp" "$EGRESS_ENV_FILE"
  saved="$(egress_logs_save)"
  [[ -z "$saved" ]] || ok "saved the oidc-rp-egress container's logs before recreating it: ${saved#"$LAB_ROOT"/}"
  out="$(compose up -d --no-deps --wait --wait-timeout 90 oidc-rp-egress 2>&1)" \
    || { echo "$out" >&2; die "oidc-rp-egress did not come back healthy"; }
}
egress_env_restore() { egress_env_set <"$EGRESS_ENV_DEFAULT"; }

egress_env_detect() {
  egress_rp_running || { printf 'unknown\tthe oidc-rp-egress container is not running\n'; return; }
  _conf_detect egress_env_live egress_env_default proxy.env "$1"
}

# --- Mutual-TLS client ---------------------------------------------------------------
# The partner system that calls the proxy's mutual-TLS route (:8189) uses the
# certificate and key in .state/mtls-client/ (also mounted into the tests
# container); certs/mtls-client.* is the healthy copy. The client-cert-*
# scenarios remove or replace the client's copy.
MTLS_CLIENT_DIR="$STATE_DIR/mtls-client"

# curl arguments for the client's certificate, one per line; none if it has none.
mtls_cert_args() {
  [[ -f "$MTLS_CLIENT_DIR/client.crt" ]] || return 0
  printf '%s\n' --cert "$MTLS_CLIENT_DIR/client.crt" --key "$MTLS_CLIENT_DIR/client.key"
}

# mtls_call [curl args...] -- call the route as the client does; prints the HTTP status.
mtls_call() {
  local args=()
  mapfile -t args < <(mtls_cert_args)
  curl -sS -o /dev/null -w '%{http_code}' --cacert "$CERTS_DIR/ca.crt" \
    --resolve "$LAB_HOST:$PROXY_MTLS_PORT:127.0.0.1" "${args[@]}" "$@" "https://$LAB_HOST:$PROXY_MTLS_PORT/"
}

# mtls_cert_check -- "none", "valid", or "invalid<TAB>reason", for the client's
# certificate, checked the way nginx does: against the lab CA, as a client certificate.
mtls_cert_check() {
  local out
  [[ -f "$MTLS_CLIENT_DIR/client.crt" ]] || { echo none; return; }
  if out="$(openssl verify -CAfile "$CERTS_DIR/ca.crt" -purpose sslclient "$MTLS_CLIENT_DIR/client.crt" 2>&1)"; then
    echo valid
  else
    printf 'invalid\t%s\n' "$(grep -o 'error [0-9]*.*' <<<"$out" | head -n1)"
  fi
}

mtls_cert_summary() {
  openssl x509 -in "$MTLS_CLIENT_DIR/client.crt" -noout -subject -enddate | tr '\n' ' ' | sed 's/ $//'
}

# mtls_client_set <crt> <key> -- give the client this certificate and key.
mtls_client_set() {
  mkdir -p "$MTLS_CLIENT_DIR"
  install -m 644 "$1" "$MTLS_CLIENT_DIR/client.crt"
  install -m 600 "$2" "$MTLS_CLIENT_DIR/client.key"
}
mtls_client_restore() { mtls_client_set "$CERTS_DIR/mtls-client.crt" "$CERTS_DIR/mtls-client.key"; }

# --- MFA: brute-force protection ----------------------------------------------------
# The realm locks an account for a while after repeated failed logins (wrong
# passwords or wrong one-time codes): see failureFactor in the realm import.
# These read and clear a user's record as the admin console's "Unlock" does.
kc_user_id() { kc_api GET "/$REALM/users?username=$1&exact=true" | jq -r '.[0].id // empty'; }

# --- Background users -------------------------------------------------------------------
# Other staff whose ordinary logins are the evidence packs' background traffic
# (scripts/evidence-packs.sh): judy and kevin in Keycloak, laura and mike in
# the directory, all with DEMO_PASSWORD and no MFA. No scenario uses them.
# The realm and directory imports only run on a fresh volume, so
# background_users_ensure adds any that a running lab is missing. Nothing
# here prints a password.
BG_KC_USERS="judy:Judy:Jenkins kevin:Kevin:Knight"
BG_LDAP_USERS="laura:Laura:Lewis mike:Mike:Morgan"
background_users_ensure() {
  local entry u first last role id found base=dc=idlab,dc=example ldif=""
  for entry in $BG_KC_USERS; do
    IFS=: read -r u first last <<<"$entry"
    [[ -n "$(kc_user_id "$u")" ]] && continue
    jq -n --arg u "$u" --arg f "$first" --arg l "$last" --rawfile pw <(printf '%s' "$DEMO_PASSWORD") \
      '{username: $u, email: "\($u)@idlab.example", emailVerified: true, firstName: $f, lastName: $l, enabled: true,
        credentials: [{type: "password", value: $pw, temporary: false}]}' \
      | { body="$(cat)"; kc_api POST "/$REALM/users" "$body" >/dev/null; } || die "could not add $u to realm $REALM"
    id="$(kc_user_id "$u")"; [[ -n "$id" ]] || die "added $u, but cannot find them"
    role="$(kc_api GET "/$REALM/roles/lab-user")"
    kc_api POST "/$REALM/users/$id/role-mappings/realm" "[$role]" >/dev/null
    ok "added background user $u to realm $REALM"
  done
  for entry in $BG_LDAP_USERS; do
    IFS=: read -r u first last <<<"$entry"
    found="$(printf '%s' "$LDAP_BIND_PASSWORD" | compose exec -T ldap ldapsearch -LLL -x -H ldaps://ldap:1636 \
      -D "cn=keycloak-svc,ou=services,$base" -y /dev/stdin -b "ou=people,$base" "(uid=$u)" dn 2>/dev/null)" \
      || die "could not search the directory for $u"
    [[ -n "$found" ]] && continue
    ldif+="dn: uid=$u,ou=people,$base
objectClass: inetOrgPerson
uid: $u
cn: $first $last
givenName: $first
sn: $last
mail: $u@idlab.example
userPassword: @HASH@

dn: cn=lab-user,ou=groups,$base
changetype: modify
add: member
member: uid=$u,ou=people,$base

"
  done
  [[ -n "$ldif" ]] || return 0
  # The hash is made in the container from stdin; the LDIF waits in a 0600
  # temporary file there, and the admin password reaches ldapmodify on stdin.
  # shellcheck disable=SC2016  # expanded by the ldap container's shell
  printf '%s' "$DEMO_PASSWORD" | compose exec -T ldap sh -c \
    'umask 077; h="$(slappasswd -h "{SSHA}" -T /dev/stdin)" && printf "%s" "$h" >/tmp/bg-hash' \
    || die "could not hash the background users' password"
  # shellcheck disable=SC2016
  printf '%s' "$ldif" | compose exec -T ldap sh -c \
    'umask 077; h="$(cat /tmp/bg-hash)"; sed "s|@HASH@|$h|" >/tmp/bg.ldif; rm -f /tmp/bg-hash' \
    || die "could not stage the background users' LDIF"
  # shellcheck disable=SC2016
  printf '%s' "$LDAP_ADMIN_PASSWORD" | compose exec -T ldap sh -c \
    'ldapmodify -a -x -H ldaps://ldap:1636 -D cn=admin,dc=idlab,dc=example -y /dev/stdin -f /tmp/bg.ldif >/dev/null; rc=$?; rm -f /tmp/bg.ldif; exit $rc' \
    || die "could not add the background users to the directory"
  ok "added background users to the directory: $(grep -o '^dn: uid=[a-z]*' <<<"$ldif" | cut -d= -f2 | tr '\n' ' ')"
}

# bf_status <user> -- the user's brute-force record: numFailures, disabled, ...
bf_status() {
  local id
  id="$(kc_user_id "$1")"; [[ -n "$id" ]] || { echo "no user $1 in realm $REALM" >&2; return 1; }
  kc_api GET "/$REALM/attack-detection/brute-force/users/$id"
}

# bf_clear <user> -- forget the user's failed logins and unlock them.
bf_clear() {
  local id
  id="$(kc_user_id "$1")"; [[ -n "$id" ]] || { echo "no user $1 in realm $REALM" >&2; return 1; }
  kc_api DELETE "/$REALM/attack-detection/brute-force/users/$id" >/dev/null
}

# --- MFA: new starters ----------------------------------------------------------------
# ivan has no authenticator yet: the realm import gives him the
# CONFIGURE_TOTP required action, so Keycloak's setup page appears at his
# next login. He is the only new starter.
user_enrols_totp() { [[ "$1" == ivan ]]; }

# new_starter_reset <user> -- remove the user's authenticators and ask them
# to set one up at their next login, as an admin does to re-enrol someone.
new_starter_reset() {
  local id cid user
  id="$(kc_user_id "$1")"; [[ -n "$id" ]] || { echo "no user $1 in realm $REALM" >&2; return 1; }
  for cid in $(kc_api GET "/$REALM/users/$id/credentials" | jq -r '.[] | select(.type == "otp") | .id'); do
    kc_api DELETE "/$REALM/users/$id/credentials/$cid" >/dev/null
  done
  user="$(kc_api GET "/$REALM/users/$id")"
  kc_api PUT "/$REALM/users/$id" "$(jq -c '{requiredActions: ((.requiredActions // []) - ["CONFIGURE_TOTP"] + ["CONFIGURE_TOTP"])}' <<<"$user")" >/dev/null
}

# _kc_form_action <form id> -- the action URL of that form in the HTML on stdin.
_kc_form_action() { grep -o "<form[^>]*id=\"$1\"[^>]*" | grep -o 'action="[^"]*"' | head -n1 | sed 's/^action="//; s/"$//; s/&amp;/\&/g'; }

# kc_form_login <user> <code> -- sign in to the OIDC RP's client through
# Keycloak's login forms with curl, as a script or a person at a browser
# would: the demo password, then <code> on the one-time code form. Prints
# where it ended: "code-refused", "password-refused", "login-ok" or
# "unexpected". Nothing it sends is printed or put on a command line: the
# password and code go to curl on stdin.
kc_form_login() {
  local user="$1" code="$2" jar base page action rc=0
  jar="$(mktemp -d)"
  base="https://$LAB_HOST:$KC_PORT/realms/$REALM"
  # The authorisation request oidc-rp would send. PKCE is required for this
  # client; any well-formed challenge will do, since no code is redeemed.
  page="$(kc_curl -c "$jar/c" -b "$jar/c" -G "$base/protocol/openid-connect/auth" \
    -d client_id=oidc-rp -d response_type=code -d scope=openid \
    --data-urlencode "redirect_uri=https://$LAB_HOST:$OIDC_RP_PORT/auth/callback" \
    -d "state=$(openssl rand -hex 16)" -d "code_challenge=$(openssl rand -hex 32 | head -c 43)" \
    -d code_challenge_method=S256)" || rc=$?
  action="$(_kc_form_action kc-form-login <<<"$page")"
  if (( rc == 0 )) && [[ -n "$action" ]]; then
    page="$(printf '%s' "$DEMO_PASSWORD" | kc_curl -c "$jar/c" -b "$jar/c" "$action" \
      --data-urlencode "username=$user" --data-urlencode "password@-")" || rc=$?
    action="$(_kc_form_action kc-otp-login-form <<<"$page")"
    if (( rc == 0 )) && [[ -n "$action" ]]; then
      page="$(printf '%s' "$code" | kc_curl -c "$jar/c" -b "$jar/c" -w '\n%{http_code}' "$action" \
        --data-urlencode "otp@-" -d login=Sign+In)" || rc=$?
      if grep -qF 'Invalid authenticator code.' <<<"$page"; then echo code-refused
      elif [[ "$(tail -n1 <<<"$page")" == 302 ]]; then echo login-ok
      else echo unexpected; fi
    elif grep -qF 'Invalid username or password.' <<<"$page"; then echo password-refused
    else echo unexpected; fi
  else
    echo unexpected
  fi
  rm -rf "$jar"
}
