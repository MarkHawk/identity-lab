# Changelog

What each phase added, and why an existing lab needs `scripts/setup.sh` then `scripts/test.sh --fresh` after it. See [Upgrading an existing lab](docs/operating.md#upgrading-an-existing-lab).

## FreeRADIUS TOTP stability (2026-12-14)

- Build the RADIUS server from upstream commit `fbebb1acb89b01ef91d198afc1384b91d3f1bf40`, which includes the original dedup memory-lifetime correction (`3e3f261`) and the follow-up allocator correction (`fbebb1ac`, upstream issue #6023). The unpatched 3.2.11 release is not used.
- Retain the lab's challenge-state validation, Message-Authenticator checks and 90-second spent-code cache. The NAS client remains on its existing pinned image.
- Add a regression check requiring fresh MFA logins and replay rejection before and after the internal dedup expiry interval. No authentication retry or weakened assertion is introduced.
- Allow additional CI build time for compiling FreeRADIUS packages. Rebuild the radius image when upgrading.

## Evidence packs: background traffic, stable ids, egress stages (2026-12-01)

**Added:**

- Background staff: judy and kevin (Keycloak) and laura and mike (directory), all `lab-user`, no MFA, and a second partner system (`CN=warehouse-sync`) with its own mTLS client certificate in `.state/mtls-background/`. No scenario uses them.
- `tests/background.py`: a fixed sequence of ordinary logins, one per route. `scripts/evidence-packs.sh` runs it after each break and before the affected user's login, leaving out the routes the scenario breaks for everyone, so every service's log has lines unless it genuinely receives nothing.
- `failure_stage` in the four egress scenarios' answer keys: `token exchange` for `proxy-auth-required`, `discovery` for the other three. The builder restarts the egress app before every pack; for `proxy-auth-required` it then signs one background user in, so discovery is cached when the break comes.
- `scripts/evidence-packs.sh --twice` and `tests/packs.py compare`: build a pack twice and check the two agree apart from times, durations, response sizes and connection reuse.
- A test check that each egress answer key has a valid `failure_stage`; 402 checks in all.

**Changed:**

- `tests/packs.py` renumbers per-build values that mean nothing (nginx pids, connections and temporary files; Squid connections; slapd threads, connections, ports and operations; FreeRADIUS request numbers), and names Keycloak's threads from the event, so the same event gives the same line on every build. Squid's fractional epoch is shifted exactly.
- The builder refuses to run when `docker compose logs --since` misses a service's latest line (seen with Docker 29.10 on containers created before a daemon restart).
- All 29 packs rebuilt.

**Why the upgrade steps:** `scripts/setup.sh` issues the second partner certificate and copies it to `.state/mtls-background/`, which the tests container mounts. No `--fresh`: the builder adds the four users to a running lab if they're missing.

## Scenarios 25 and 26: browser-side faults (2026-11-24)

**Added:**

- Scenario 25, `login-timeout`, with runbook 25: the realm's login timeout is cut to 20 s, so a Keycloak login page left open longer shows its form again with "Your login attempt timed out. Login will start from the beginning." The password is never checked. The runbook also covers the bookmarked login page, which fails whatever the timeout is ("Restart login cookie not found", or the app's "State not equal" error), and why starting from the app's URL is usually the answer.
- Scenario 26, `wrong-account`, with runbook 26: a shared PC's browser holds carol's Keycloak session (she signed out of the app, not of Keycloak), so alice's login there is silent and shows carol. Nothing on any server changes; the lab keeps the shared PC as a saved browser state, `.state/browser/shared-pc.json` (Keycloak's cookies only, mode 0600, gitignored). `scenario_detect` is broken only when that state and Keycloak's live session for carol agree, and reports `unknown` with `stale:` and a reason when they don't. Fix signs carol out through Keycloak's logout page, as a user would (it asks *Do you want to log out?* when no `id_token_hint` is sent), and deletes the state file.
- `tests/e2e.py`: `oidc-stale` (waits 30 s on the login page, then signs in), `oidc-bookmark` (opens a saved Keycloak URL with no cookies), and `oidc-pc-signin`, `oidc-shared-pc` and `oidc-pc-signout` for scenario 26.

- Tests: each scenario's break, check, fix, check cycle, with the browser evidence checks above; 391 checks in all, and no new secret in any saved HAR, cookie summary or console log.

**Changed:**

- The OIDC app's `oidc_login_ok` log line also carries `preferred_username`.
- `scripts/fix.sh` goes on to fix a scenario that reports `unknown` with a detail starting `stale:`, instead of stopping.
- `scripts/test.sh --fresh` and `scripts/setup.sh --force` delete `.state/browser/`'s contents.
- `compose.yaml` mounts `.state/browser/` into the tests container.

**Why the upgrade steps:** `scripts/setup.sh` creates `.state/browser/` (mode 0700); `scripts/test.sh` also creates it, so Docker never makes it as root. Then `scripts/test.sh` rebuilds the tests and OIDC app images. No `--fresh`: scenario 25 changes a realm setting through the Admin API at runtime, and scenario 26 uses users that already exist (alice and carol).

## One-time codes over RADIUS are refused when reused (2026-11-24)

**Fixed:** `rlm_totp` in FreeRADIUS 3.2.4 to 3.2.10, the lab's version, could accept a one-time code it had already accepted. That is an upstream bug, fixed on the v3.2.x branch in commit [3e3f261](https://github.com/FreeRADIUS/freeradius-server/commit/3e3f26119a14a2f9bb7c5c6dfbcd1a19c86164f5) ("duplicate key / passwd in the dedup structure"); no 3.2.x release includes the fix yet. FreeRADIUS v4 isn't affected. The lab now records each accepted `(user, code)` in `rlm_cache` (`radius/mods/cache`, `radius/sites/default`) and refuses it for as long as the code stays valid, whatever `rlm_totp` does. `scripts/test.sh` checks that a spent code is refused when replayed 30 times alongside other RADIUS logins.

**Why the upgrade steps:** none beyond the usual: `scripts/test.sh` rebuilds the RADIUS image.

## Browser evidence, and scenario 24: cookie dropped (2026-11-24)

**Added:**

- Browser evidence with every `scripts/test.sh` login, next to the screenshot and page HTML (`tests/evidence.py`): a redacted HAR of the login (`<app>-<time>.har`), the cookie jar's names and attributes after each step, never values, with the cookies the browser refused (`<app>-<time>-cookies.json`), and the browser console (`<app>-<time>-console.txt`). Refused-cookie reasons come from Chromium's DevTools protocol, so they're Chromium-only; cookies a `Set-Cookie` set that never reached the jar are also inferred from the HAR. The unredacted HAR never leaves a temporary folder inside the browser's container.
- Scenario 24, `cookie-dropped`, with runbook 24: the direct SAML SP's session cookie becomes `SameSite=None` without `Secure`, browsers refuse it, and every login ends on "Your session has expired. Please log in again." while Keycloak and the SP log success.
- Tests: the redactor and the evidence scanner prove themselves on made-up values; every browser run saved all three files; no saved HAR, cookie summary or console log holds a secret, token, code, SAML message or cookie value; no cookie value the browser held is in any container's log; and Keycloak's successful `LOGIN` events hold no secret. 369 checks in all.

**Changed:**

- Keycloak logs successful events (`type="LOGIN"` and the like) at info instead of debug, so its log shows good logins next to failures.
- The SAML SP reads its session cookie's `SameSite` and `Secure` from `.state/saml-sp/session-cookie.conf` on every response (the SP behind the proxy keeps the built-in defaults); logs `event=saml_session_missing` with whether a session cookie was sent, never its value, when a protected page has no session, and then shows "Your session has expired"; and logs the user agent on `saml_authn_request`, so `scripts/status.sh`'s probes (`idlab-status`) can be told from logins.

**Why the upgrade steps:**

- `scripts/setup.sh` writes `.state/saml-sp/session-cookie.conf`. Without it the SP uses the same healthy defaults, so nothing breaks, but run it anyway.
- No `--fresh` needed: the Keycloak change is an environment variable, so `scripts/test.sh` (or `docker compose up -d`) recreates the container with its database intact.

## Phase 4: multi-factor authentication with one-time codes (2026-11-03)

**Added:**

- `grace`, a Keycloak demo user with a TOTP authenticator (RFC 6238) enrolled at realm import. Keycloak's built-in browser flow asks her for a one-time code after the password. Her secret is `GRACE_TOTP_SECRET` in `.env`, generated by `setup.sh` and replaced by `--rotate`.
- The `authenticator` container, grace's "phone": it makes codes from the same secret, with its own clock and no network. `scripts/authenticator.sh code grace` shows the current code; `scripts/authenticator.sh otpauth grace --qr` adds her to your own phone, on your own screen only.
- Brute-force protection for the realm: 5 failed logins lock an account for 5 minutes.
- `ivan`, a new starter with the *Configure OTP* required action, and admin events for the realm (without details).
- `heidi`, a directory user in a new RADIUS policy group, `cn=mfa-required,ou=radius`, with her own TOTP secret (`HEIDI_TOTP_SECRET`). The RADIUS server answers her password with an Access-Challenge, and the NAS (`nas-auth`) answers it with her code, after checking its Message-Authenticator.
- Scenario 20, `totp-clock-drift`, scenario 21, `otp-policy-changed`, scenario 22, `mfa-lockout`, and scenario 23, `radius-challenge-unsupported`, with runbooks 20 to 23.
- Tests: the authenticator's RFC 6238 test vectors and that it has no network; heidi's RADIUS logins with a challenge, a reused, wrong or forged-`State` second round, and tampered challenges; grace's MFA logins to the OIDC and SAML apps; a reused and a wrong code refused, logged, counted, and cleared; that alice and dave have no failed logins recorded; and that no TOTP secret or submitted code appears in any container's log, saved page or `test.log`.

**Fixed:** `e2e.py` printed the whole URL of a stuck login into `test.log`, and for Keycloak's login-action URLs that included `client_data`, which holds the OAuth state (`ldap-bind-failure` and `proxy-rate-limit` each left one). It now prints scheme, host and path only, and `scripts/test.sh` scans `test.log` for authorisation codes, OAuth state and the other one-time login values, as it already did the containers' logs.

**Why the upgrade steps:**

- `scripts/setup.sh` adds `GRACE_TOTP_SECRET` and `HEIDI_TOTP_SECRET` to your existing `.env` and writes `.state/authenticator/faketime.rc`. Compose refuses to start until the new `.env` value exists.
- `scripts/test.sh --fresh`: grace, her authenticator, ivan, admin events and the brute-force settings are created at realm import, which only happens when the Keycloak database is new, and heidi and `ou=radius` when the directory is first seeded. The NAS's new challenge-response setting is added to an existing NAS volume when it starts.

## Scenario 14 keeps its evidence (2026-10-23)

**Changed:** `scripts/break.sh proxy-bypass` and `scripts/fix.sh proxy-bypass` recreate `oidc-rp-egress`, which used to drop the broken container's logs, failed logins included. They now save them first to `.state/oidc-rp-egress/logs/<UTC time>/logs/oidc-rp-egress.log` (`docker logs --timestamps`, newest 5 kept). That's the layout identity-support-splunk's `hec_send.py replay` reads. `scripts/test.sh` checks that the fix's saved log has the `backchannel_failed` line. Runbook 14 and the walkthrough's side ticket say so.

**Why the upgrade steps:** none. The scripts create the folder the next time they recreate the container.

## Phase 3, Part C, round two: 503, mutual TLS and CORS (2026-10-22)

**Added:**

- A mutual-TLS route on the reverse proxy, port 8189 (`PROXY_MTLS_PORT`). nginx accepts only clients with a certificate from the lab CA (`ssl_verify_client on`) and answers itself; its log line carries `ssl_client_verify`, and its error log is at `info`, where nginx says why it refused a certificate. A partner client certificate, `certs/mtls-client.*`, with the client's own copy in `.state/mtls-client/`.
- CORS in the API, and **Call the API from the browser** on the direct OIDC app's debug page: a cross-origin call from `https://LAB_HOST:8182`. The API answers preflights for any origin, standing in for a gateway, and sets its own `Access-Control-Allow-Origin` on real responses from `.state/api/cors-allow-origin`. `api_request_ok` now also logs the request's `Origin` and that header.
- Scenario 17, `proxy-maintenance` (503 from maintenance mode left on); scenario 18 in two variants, `client-cert-missing` (nginx 496) and `client-cert-expired` (495); scenario 19, `cors-blocked`. Runbooks 17, 18 and 19.
- Tests: the API's preflight, the mutual-TLS route with and without a certificate (curl and Chromium, through Playwright's client certificates), the browser's cross-origin API call with its console messages, the four new scenarios, and that no private key appears in any container's log or `test.log`.

**Changed:** port 8189 is now used, so all ten lab ports are taken. The Codespaces dev container forwards it too.

**Why the upgrade steps:**

- `scripts/setup.sh` adds `PROXY_MTLS_PORT=8189` to your existing `.env`, issues the partner client certificate, and writes `.state/mtls-client/`, `.state/api/cors-allow-origin` and the proxy's new `kc-maintenance.conf`. Compose refuses to start until the new `.env` value exists.
- `scripts/test.sh` (no `--fresh` needed) rebuilds the API, OIDC app and tests images, and recreates the proxy for its new port. Nothing new is stored in Keycloak's database.

## Log changes (2026-10-22)

**Changed:** the API's `api_token_rejected` and `api_request_ok` lines now carry the token's `iat` next to its `exp`, so a log search can compute the lifetime the IdP gave it (`exp - iat`). `scripts/test.sh` checks for both.

**Changed:** the reverse proxy's access and error logs now also mask `nonce`, `code_challenge`, `Signature` (on SAML redirect-binding messages), and Keycloak's `session_code` and `client_data` as `***`, as they already did `code` and `state`. `client_data` is base64 JSON that holds the OAuth state. `scripts/test.sh` fails if an unmasked value of any of them appears in any container's log, and checks that the proxy's log holds each of them masked.

**Why the upgrade steps:** `scripts/test.sh` rebuilds the API's image and recreates its container. The proxy reads `proxy/mask.awk` from a bind mount only when it starts, so run `docker compose up -d --force-recreate proxy` (or `scripts/test.sh --fresh`). A plain restart isn't enough: it keeps the container's log, whose older lines were written unmasked and fail the new check.

## Phase 3, Part C, round one: redirect loop and API bearer 401s (2026-10-22)

**Added:**

- `oidc-rp-edge`, a fourth copy of the OIDC app, published by the reverse proxy on port 8187. TLS ends at the proxy and the app gets plain HTTP, trusts `X-Forwarded-Proto` from one hop, and forces HTTPS.
- An API (resource server, `apps/api`) on port 8188 that accepts Keycloak access tokens and answers failures with RFC 6750 `WWW-Authenticate` challenges. The direct OIDC app calls it (**Call the API**), and shows the raw token on request at `/debug/access-token`, for token-inspector.
- Scenario 15, `redirect-loop`, and scenario 16 in two variants, `api-bearer-audience` and `api-bearer-expired`, with runbooks 15 and 16.
- Tests for the edge app, the API's challenges, and that no JWT appears in any container's log, saved page or `test.log`. The access loggers also mask `access_token=` in query strings.

**Why the upgrade steps:**

- `scripts/setup.sh` adds the ports `PROXY_EDGE_RP_PORT=8187` and `API_PORT=8188` and the `oidc-rp-edge` client secret (`OIDC_EDGE_CLIENT_SECRET`) to your existing `.env`. It reissues the TLS certificate with the name `api`, and writes the proxy's new `edge-location.conf` to `.state/proxy/`. Compose refuses to start until the new `.env` values exist.
- `scripts/test.sh --fresh`: Keycloak's `oidc-rp-edge` client and the `idlab-api` audience mapper on `oidc-rp` are created at realm import, which only happens when the Keycloak database is new.

## Restart fixes (2026-10-22)

**Fixed:** Squid no longer loops on "FATAL: Squid is already running" after its container restarts: `/tmp`, where it keeps its PID file, is now a tmpfs that starts empty, and `scripts/test.sh` restarts Squid and runs scenario 11 again to prove it.

**Fixed:** the nginx reverse proxy no longer returns 502 for up to 10 seconds after `docker compose up` recreates Keycloak or an app it fronts: it now restarts with them (`depends_on` with `restart: true`), so it starts with their new addresses.

**Fixed:** image builds no longer fail when Debian or Ubuntu replace a package version: CI started failing on 22 Oct when Ubuntu replaced the pinned `libnss3-tools` in the tests image. apt packages in every Dockerfile now follow the distribution's security updates; base images stay pinned by tag and digest.

## Phase 3, Part B: Squid egress proxy (2026-10-21)

**Added:** a Squid 7.7 egress (forward) proxy, built from source, on a new internal network; `oidc-rp-egress`, a third copy of the OIDC app on port 8186 whose calls to Keycloak can only go through Squid; scenarios 11 to 14 (`proxy-auth-required`, `proxy-policy-block`, `proxy-tls-interception`, `proxy-bypass`) with runbooks; and a test that no secret from `.env` appears in any container's log.

**Why the upgrade steps:**

- `scripts/setup.sh` adds port 8186, the `oidc-rp-egress` client secret (`OIDC_EGRESS_CLIENT_SECRET`) and the egress proxy's password (`EGRESS_PROXY_PASSWORD`) to your existing `.env`. It creates the proxy's own inspection CA in `certs/squid-ca.*`, and writes the egress proxy's settings to `.state/squid/` and `.state/oidc-rp-egress/`.
- `scripts/test.sh --fresh`: Keycloak's `oidc-rp-egress` client is created at realm import, which only happens when the Keycloak database is new.
- The first build compiles Squid, which takes about 8 minutes on 4 cores.

## Phase 3, Part A: nginx reverse proxy (2026-10-20)

**Added:** an nginx reverse proxy publishing Keycloak and a second copy of each app on ports 8183 to 8185, with Keycloak taking its port and scheme from the request; scenarios 6 to 10 (`proxy-bad-gateway`, `proxy-gateway-timeout`, `proxy-rate-limit`, `proxy-forwarded-headers`, `proxy-header-too-large`) with runbooks.

**Why the upgrade steps:**

- `scripts/setup.sh` adds the proxy's ports and the `oidc-rp-proxied` client secret (`OIDC_PROXIED_CLIENT_SECRET`) to your existing `.env`. It reissues the TLS certificate with the name `proxy`, and writes the proxy's settings to `.state/proxy/`.
- `scripts/test.sh --fresh`: Keycloak's clients for the apps behind the proxy are created at realm import, which only happens when the Keycloak database is new.

## Phase 2: OpenLDAP directory and FreeRADIUS (2026-10-13 to 2026-10-14)

**Added:** an OpenLDAP directory that Keycloak federates users from; a FreeRADIUS server and a NAS that authenticate the same directory users; scenarios 4 and 5 (`ldap-bind-failure`, `radius-shared-secret-mismatch`) with runbooks; and a dev container for GitHub Codespaces.

**Why the upgrade steps:**

- `scripts/setup.sh` adds the new secrets (`LDAP_ADMIN_PASSWORD`, `LDAP_BIND_PASSWORD`, `RADIUS_LDAP_BIND_PASSWORD`, `RADIUS_SECRET`) and the directory's certificate (`certs/ldap.*`) to your existing `.env` and `certs/`.
- `scripts/test.sh --fresh`: the LDAP federation is created at realm import, which only happens when the Keycloak database is new. The directory's `radius-svc` account is created when the directory is first seeded.
