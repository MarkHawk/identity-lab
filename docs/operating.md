# Operating the lab

How to use the lab day to day, once it's running. Start with the [Quick start](../README.md#quick-start) in the README.

- [Open the apps: HTTPS only](#open-the-apps-https-only): the URLs, the certificate warning, and why not to trust the lab CA
- [Demo users](#demo-users): who to sign in as, and how to see the password
- [MFA: grace's one-time codes](#mfa-graces-one-time-codes): the authenticator app, and adding grace to your own phone
- [First logins](#first-logins): OIDC, SAML and single sign-on, then one scenario end to end
- [More scenarios to try](#more-scenarios-to-try): break, check and fix commands for a few more
- [Scenario reference](#scenario-reference): every scenario, what it breaks, the exact error and log line
- [How the scenarios work](#how-the-scenarios-work): what each kind of scenario changes, and how it's detected
- [Tests](#tests): what `scripts/test.sh` checks
- [Rotating secrets](#rotating-secrets): when and how
- [Upgrading an existing lab](#upgrading-an-existing-lab): after pulling a new version
- [Troubleshooting](#troubleshooting): `ERR_EMPTY_RESPONSE` and plain `http://` URLs

## Open the apps: HTTPS only

Use a browser on a machine that resolves `LAB_HOST` to the lab host. **Every URL is `https://`.** There is no plain-HTTP listener and no redirect, so `http://` URLs fail with `ERR_EMPTY_RESPONSE` (see [Troubleshooting](#troubleshooting)).

| Service | URL |
|---|---|
| Keycloak (IdP); admin console at `/admin/` | **https://idlab.home:8180** |
| SAML service provider | **https://idlab.home:8181** |
| OIDC relying party | **https://idlab.home:8182** |
| Keycloak through the reverse proxy | **https://idlab.home:8183** |
| SAML service provider through the reverse proxy | **https://idlab.home:8184** |
| OIDC relying party through the reverse proxy | **https://idlab.home:8185** |
| OIDC relying party whose calls to Keycloak go through the egress proxy | **https://idlab.home:8186** |
| OIDC relying party behind the reverse proxy, plain HTTP behind it | **https://idlab.home:8187** |
| API (resource server); called by the OIDC RP on `:8182`, from its server and from the browser | **https://idlab.home:8188** |
| Mutual-TLS route on the reverse proxy; needs a client certificate (curl: see scenarios 18a and 18b) | **https://idlab.home:8189** |

If you set a different `LAB_HOST`, use that instead of `idlab.home`.

Sign in to the apps as one of the [demo users](#demo-users). The Keycloak admin console user is `admin`. To see its password on your own screen, run `grep '^KC_ADMIN_PASSWORD=' .env | cut -d= -f2`.

### The certificate warning is expected

The first time you open each URL, the browser warns *"Your connection is not private"* (`NET::ERR_CERT_AUTHORITY_INVALID` in Chrome and Edge). That's because `setup.sh` created the lab's **own certificate authority**, and your browser has never heard of it. For a lab, it's fine to click **Advanced → Continue/Proceed**.

Accept the warning on each URL you'll use **before** you first log in. Otherwise the hand-off from Keycloak back to an app can stop at a warning page. If that happens, accept it and start the login again. For **Call the API from the browser**, accept it on https://idlab.home:8188/healthz too: until you do, the browser refuses the page's call with a certificate error, which the page reports as `Failed to fetch`, like a CORS refusal. Private/incognito windows ask again.

### Don't install the lab CA as trusted on your computer

You could make the warnings go away by importing `certs/ca.crt` into your operating system's or browser's trusted root store. **Don't**, especially on a machine you use for anything else:

- **The CA is not limited to the lab.** It can sign certificates for *any* hostname: your bank, your email, your company's SSO.
- **Its private key isn't protected like a real CA's.** `certs/ca.key` sits unencrypted on the lab server, readable by anyone who gets that user account, a backup or a copy of the repo directory.
- **Together, that means interception.** Anyone with the key could issue certificates your computer would accept silently, and intercept HTTPS traffic without a single warning. Trusting a root on Windows applies system-wide (Edge, Chrome and other apps), not just to this lab.

Clicking through the warning gives exactly the same lab experience without that risk. The automated tests do trust the CA, but only inside a throwaway browser container that's deleted after each run.

If you imported it earlier, remove it:

- **Windows:** `certmgr.msc` → *Trusted Root Certification Authorities* → *Certificates* → delete **identity-lab Local CA**.
- **macOS:** Keychain Access → delete it from the *System* or *login* keychain.

## Demo users

| User | Email | Lab roles | Use it for |
|---|---|---|---|
| `alice` | alice@idlab.example | `lab-user`, `lab-admin` | The default user: the walkthrough and the automated tests sign in as alice. She has every lab role, so the `role` attribute and `realm_roles` claim are fully populated. |
| `bob` | bob@idlab.example | `lab-user` | An ordinary user. Compare his debug pages with alice's to see how a role difference shows up in the SAML assertion and the ID token. |
| `carol` | carol@idlab.example | *none* | Signed in but not authorised. Also the previous person at the shared PC in `wrong-account` (scenario 26). Logging in succeeds because authentication only proves who she is. The sample apps don't enforce roles, so carol gets in; a real app would check `role` / `realm_roles` and refuse her. |
| `dave` | dave@idlab.example | `lab-user` (LDAP group) | **From LDAP.** The automated tests use dave for the directory logins, the RADIUS logins, and the `ldap-bind-failure` and `radius-shared-secret-mismatch` scenarios. |
| `erin` | erin@idlab.example | `lab-user`, `lab-admin` (LDAP groups) | From LDAP, with every lab role, like alice. |
| `frank` | frank@idlab.example | *none* | From LDAP, in no group, like carol. |
| `heidi` | heidi@idlab.example | `lab-user` (LDAP group) | **From LDAP, with MFA over RADIUS.** She's in `cn=mfa-required,ou=radius`, so after her password the RADIUS server asks the NAS for a one-time code (Access-Challenge). Her authenticator is `HEIDI_TOTP_SECRET`; read a code with `scripts/authenticator.sh code heidi`. Through Keycloak she signs in with her password only. |
| `grace` | grace@idlab.example | `lab-user` | **Multi-factor.** A Keycloak user with a TOTP authenticator enrolled, so after the password Keycloak asks for a one-time code. See [MFA](#mfa-graces-one-time-codes). |
| `judy`, `kevin` | judy@idlab.example, kevin@idlab.example | `lab-user` | **Other staff.** Keycloak users whose ordinary logins are the evidence packs' background traffic. No scenario uses them. |
| `laura`, `mike` | laura@idlab.example, mike@idlab.example | `lab-user` (LDAP group) | **Other staff, from LDAP**, for the same background traffic: laura through Keycloak, mike over RADIUS. |
| `ivan` | ivan@idlab.example | `lab-user` | **A new starter.** A Keycloak user with no authenticator yet: at login, Keycloak asks him to set one up (the *Configure OTP* required action). The tests reset him before each login, so he enrols from scratch every time. |

alice, bob, carol, grace, ivan, judy and kevin live in Keycloak's own database. dave, erin, frank, heidi, laura and mike live in the directory under `ou=people,dc=idlab,dc=example`. Keycloak imports each one on their first login, and maps their LDAP groups (`ou=groups`) to the realm roles of the same name. So the claims look the same whichever kind of user signs in. In the admin console, federated users show a *Federation link* to `idlab-ldap`.

Over RADIUS, only the directory users can log in, and heidi also needs a one-time code: FreeRADIUS reads the directory, not Keycloak, so alice, bob and carol get Access-Reject from the NAS.

Every user also carries Keycloak's default roles (`default-roles-idlab`, `offline_access`, `uma_authorization`), and these show up in the claims too. In SAML, the `role` attribute also includes the built-in `account` client's roles (`view-profile`, `manage-account`, …). The OIDC `realm_roles` claim has realm roles only.

**Password:** all nine share `DEMO_PASSWORD`, which `setup.sh` generates at random into `.env`. It isn't written anywhere else. To see it on your own screen, run this on the lab host:

```bash
grep '^DEMO_PASSWORD=' .env | cut -d= -f2
```

Don't paste it into tickets, chats or screenshots. If it does leak, [rotate the secrets](#rotating-secrets).

## MFA: grace's one-time codes

grace signs in with the demo password and then a one-time code: a time-based one-time password (TOTP, RFC 6238), the 6-digit code an authenticator app such as Google Authenticator shows. Her authenticator is enrolled in advance. `setup.sh` generates its secret into `.env` as `GRACE_TOTP_SECRET`, and the realm import gives it to Keycloak.

Keycloak's standard browser flow asks for a code only from users who have an authenticator enrolled. So alice, bob, carol and the directory users sign in exactly as before.

**The authenticator app.** The `authenticator` container plays grace's phone. It holds her secret, has its own clock and no network. Ask it for the code it shows now:

```bash
scripts/authenticator.sh code grace     # 6 digits; a new one every 30 seconds
```

Then open **https://idlab.home:8182**, click **Log in with OIDC**, sign in as `grace` with the demo password, and type the code when Keycloak asks. Each code works once: to sign in again within the same 30 seconds, wait for the next code.

**Add grace to your own phone** (optional). This prints her secret, so run it on your own screen only:

```bash
scripts/authenticator.sh otpauth grace --qr   # a QR code to scan with your authenticator app
scripts/authenticator.sh otpauth grace        # the otpauth:// URI, for apps that take one
```

It refuses to write to a pipe or a file. Don't scan it during a screen share, and don't paste the URI into a ticket, chat or screenshot. If it leaks, [rotate the secrets](#rotating-secrets) and add grace to your phone again. Your phone's codes and the lab's are the same, so a code used on one is used up for both.

## First logins

Start with the lab up, the IdP certificate pinned, and `scripts/status.sh` showing every scenario **healthy**. Use one **normal** browser window for steps 1–3, because single sign-on needs the same browser session. Step 4 uses a private window.

**1. OIDC as alice (≈3 min)**

1. Open **https://idlab.home:8182** and click **Log in with OIDC**.
2. You're sent to Keycloak at `:8180`, realm *Northgate Supplies*. Sign in as `alice` with the [demo password](#demo-users).
3. You land on **OIDC login succeeded**. Look at:

| Claim | What it tells you |
|---|---|
| `iss` | `https://idlab.home:8180/realms/idlab`, the issuer. The RP rejects tokens from anyone else, so a hostname or realm mismatch here is a classic failure. |
| `aud` / `azp` | `oidc-rp`: the token was issued to *this* client. |
| `sub` | A UUID that never changes for alice. Apps should key users on this, not on email. |
| `email`, `preferred_username`, `realm_roles` | Profile data and authorisation input (alice: `lab-user`, `lab-admin`). |
| `iat` → `exp` | Issued at, and expires 5 minutes later. Compare with "RP clock now". |
| `nonce` | Ties this token to this login attempt, which protects against replay. |
| Header `kid` | Which realm key signed the token. Compare with Keycloak's *Realm settings → Keys*. |

**2. SAML, and single sign-on (≈3 min)**

1. In the **same window**, open **https://idlab.home:8181** and click **Log in with SAML**.
2. This time **there's no password prompt**. The browser bounces through Keycloak and lands straight on **SAML login succeeded**. Keycloak recognised the session from step 1 and issued a SAML assertion to a different app, over a different protocol. That's single sign-on.
3. Look at:

| Field | What it tells you |
|---|---|
| NameID | `alice@idlab.example`, in emailAddress format. This is the SAML subject. |
| Issuer / Audience | The same realm as before, and this SP's entity ID. |
| Signatures | Response **signed**, assertion **signed**. |
| Timing | `NotBefore` → `NotOnOrAfter` is about a 1-minute window. **SP clock − IssueInstant** should be a few seconds at most. |
| Attributes | `email`, `givenName`, `surname`, `role`. |
| IdP signing certificates | The certificate this SP pinned, and whether it's valid. |

**3. Compare (≈1 min)**

It's the same person through two protocols, but the identifiers differ. OIDC `sub` is a UUID; SAML NameID is an email address. Mapping one onto the other is a classic integration mistake. Lifetimes differ too: the ID token lasts 5 minutes, while the SAML assertion must be used within about 1 minute.

**4. Run a scenario end to end (≈3 min)**

1. On the lab host, run `scripts/break.sh clock-skew` and read what it prints.
2. Open a **new private window**, so the sessions from steps 1–2 can't hide anything. Go to **https://idlab.home:8181**, accept the certificate warning again, click **Log in with SAML** and sign in as `alice`.
3. The SP shows **"Could not validate timestamp: expired. Check system clock."** Under *Assertion timing vs SP clock*, `NotOnOrAfter` is about 9 minutes **before** "SP clock now", and **SP clock − IssueInstant** reads **+600 s**.
4. Open [runbook 02](../runbooks/02-clock-skew.md) and follow *Where to look*. For example, `date -u; docker compose exec saml-sp date -u` shows the two clocks 10 minutes apart.
5. Run `scripts/fix.sh clock-skew`. Close the private window, open a new one and log in again. It succeeds, and **SP clock − IssueInstant** is back near 0.

Then try the other scenarios the same way, using `scripts/break.sh` with no argument to list them.

## More scenarios to try

Each block breaks one scenario, shows where the evidence is, and fixes it. `scripts/fix.sh --all` puts everything back.

```bash
scripts/break.sh radius-shared-secret-mismatch
docker compose exec nas nas-auth dave   # nas: no reply from radius:1812 after 3 attempts (6s): RADIUS server not responding
scripts/fix.sh radius-shared-secret-mismatch

scripts/break.sh proxy-rate-limit       # now log in at https://idlab.home:8185: 429 Too Many Requests
docker compose logs proxy | grep 'limiting requests'
scripts/fix.sh proxy-rate-limit

scripts/break.sh proxy-tls-interception # now log in at https://idlab.home:8186: certificate verify failed
docker compose logs squid | grep TLS_LIB_ERR
scripts/fix.sh proxy-tls-interception

scripts/break.sh api-bearer-audience    # log in at https://idlab.home:8182, then "Call the API": 401 invalid_token
docker compose logs api | grep api_token_rejected
scripts/fix.sh api-bearer-audience

scripts/break.sh cors-blocked           # log in at https://idlab.home:8182, then "Call the API from the browser"
docker compose logs api | grep api_request_ok   # a success; the reason it failed is in the browser console (F12)
scripts/fix.sh cors-blocked
```

## Scenario reference

Every scenario, what it breaks and the exact error and log line. The [README](../README.md#scenarios) has the short version.

| # | Scenario | App | What breaks | What the user sees | Runbook |
|---|---|---|---|---|---|
| 1 | `expired-signing-cert` | SAML | The IdP signing certificate pinned on the SP passes its `notAfter` date | `IdP signing certificate expired on <date>; the SP has no valid IdP certificate pinned` | [01-expired-signing-cert](../runbooks/01-expired-signing-cert.md) |
| 2 | `clock-skew` | SAML | The SP's clock runs 10 minutes fast (libfaketime in the SP container only). The SAML SP behind the proxy reads the same clock offset, so it's affected too. | `Could not validate timestamp: expired. Check system clock.` | [02-clock-skew](../runbooks/02-clock-skew.md) |
| 3 | `redirect-uri-mismatch` | OIDC | The client's registered redirect URI no longer matches what the app sends | Keycloak: `We are sorry... Invalid parameter: redirect_uri` | [03-redirect-uri-mismatch](../runbooks/03-redirect-uri-mismatch.md) |
| 4 | `ldap-bind-failure` | Both (tested on OIDC) | Keycloak's stored LDAP bind password no longer matches the service account, so the directory returns result 49, invalid credentials. Only LDAP users are affected; alice still logs in. | Keycloak (as dave): `Unexpected error when handling authentication request to identity provider.` A directory user who has never logged in gets `Invalid username or password.` | [04-ldap-bind-failure](../runbooks/04-ldap-bind-failure.md) |
| 5 | `radius-shared-secret-mismatch` | RADIUS (NAS) | The NAS's copy of the RADIUS shared secret no longer matches the server's client entry, so the server can't verify its requests and drops them. Web SSO for the same LDAP users still works. | NAS: `nas: no reply from radius:1812 after 3 attempts (6s): RADIUS server not responding`. Server log: `invalid Message-Authenticator!  (Shared secret is incorrect.)` | [05-radius-shared-secret-mismatch](../runbooks/05-radius-shared-secret-mismatch.md) |
| 6 | `proxy-bad-gateway` | OIDC through the proxy | The proxy's upstream for the OIDC RP says `http://` where the app only speaks HTTPS. The app is healthy, and `:8182` still works. | nginx: `502 Bad Gateway`, before the app's page. Proxy log: `upstream prematurely closed connection while reading response header from upstream` | [06-proxy-bad-gateway](../runbooks/06-proxy-bad-gateway.md) |
| 7 | `proxy-gateway-timeout` | OIDC through the proxy | The app's login callback takes 10 s, the proxy waits 5 s. The app finishes the login anyway, after the user has seen the error. | nginx: `504 Gateway Time-out`, 5 s after the password. Proxy log: `upstream timed out (110: Operation timed out) while reading response header from upstream` | [07-proxy-gateway-timeout](../runbooks/07-proxy-gateway-timeout.md) |
| 8 | `proxy-rate-limit` | OIDC through the proxy | The proxy's limit on Keycloak's `/realms/` goes from 10 r/s (burst 20) to 6 r/m, no burst. Every browser shares one client address, so all logins share the limit. | nginx: `429 Too Many Requests` when the password is submitted, with no `Retry-After`. Proxy log: `limiting requests, excess: ... by zone "kc_login"` | [08-proxy-rate-limit](../runbooks/08-proxy-rate-limit.md) |
| 9 | `proxy-forwarded-headers` | SAML through the proxy (OIDC breaks too) | The proxy sends Keycloak `X-Forwarded-Port 443` instead of 8183, so Keycloak's issuer and URLs lose the port. | Keycloak: `We are sorry... Invalid Request`. Keycloak log: `error="invalid_authn_request", reason="invalid_destination"`. The OIDC login form posts to port 443: `ERR_CONNECTION_REFUSED` | [09-proxy-forwarded-headers](../runbooks/09-proxy-forwarded-headers.md) |
| 10 | `proxy-header-too-large` | SAML through the proxy (OIDC breaks too) | The proxy's `proxy_buffer_size` for Keycloak goes from 16k to 1k; Keycloak's login page sends about 2 KB of headers (its session cookies). | nginx: `502 Bad Gateway` where the login page should be. Proxy log: `upstream sent too big header while reading response header from upstream` | [10-proxy-header-too-large](../runbooks/10-proxy-header-too-large.md) |
| 11 | `proxy-auth-required` | OIDC through the egress proxy | Squid starts requiring a login (Basic, account `egress-svc`); the app behind it has no proxy credentials. | App: `Tunnel connection failed: 407 Proxy Authentication Required`, after the password. Squid log: `TCP_DENIED/407 ... CONNECT keycloak:8180` | [11-proxy-auth-required](../runbooks/11-proxy-auth-required.md) |
| 12 | `proxy-policy-block` | OIDC through the egress proxy | A filtering rule on Squid (`dstdomain keycloak`) refuses the IdP. | App: `Tunnel connection failed: 403 Forbidden`, after the password. Squid log: `TCP_DENIED/403 ... CONNECT keycloak:8180` | [12-proxy-policy-block](../runbooks/12-proxy-policy-block.md) |
| 13 | `proxy-tls-interception` | OIDC through the egress proxy | Squid turns on TLS inspection and re-signs Keycloak's certificate with its own inspection CA, which the app doesn't trust. | App: `certificate verify failed: self-signed certificate in certificate chain`. Squid log: `SQUID_TLS_ERR_ACCEPT+TLS_LIB_ERR=A000418` (*tlsv1 alert unknown ca*) | [13-proxy-tls-interception](../runbooks/13-proxy-tls-interception.md) |
| 14 | `proxy-bypass` | OIDC through the egress proxy | The app's `NO_PROXY` gains `keycloak`, so its IdP calls skip the proxy; its network has no other route. | App: `Failed to resolve 'keycloak'`, straight after **Log in**. Squid logs nothing. | [14-proxy-bypass](../runbooks/14-proxy-bypass.md) |
| 15 | `redirect-loop` | OIDC behind the reverse proxy on plain HTTP | A `proxy_set_header X-Request-ID` added to the edge app's location makes nginx stop sending the server's `X-Forwarded-Proto` there. The app, which forces HTTPS, sees plain HTTP and redirects to the URL the browser is already on. | Browser: `ERR_TOO_MANY_REDIRECTS` (*redirected you too many times*), before any login. App log: `event=force_https ... x_forwarded_proto=-` | [15-redirect-loop](../runbooks/15-redirect-loop.md) |
| 16a | `api-bearer-audience` | OIDC RP calling the API | The `oidc-rp` client's audience mapper names `idlab-api-staging`, so its access tokens are for another API. The login still works. | After **Call the API**: `401`, `WWW-Authenticate: Bearer ... error="invalid_token", error_description="The access token audience (idlab-api-staging account) does not include idlab-api"` | [16-api-bearer-401](../runbooks/16-api-bearer-401.md) |
| 16b | `api-bearer-expired` | OIDC RP calling the API | The `oidc-rp` client's access token lifespan drops to 10 seconds; the app never refreshes the token it got at login. | **Call the API** more than 10 s after login: `401`, `error="invalid_token", error_description="The access token expired at <time>"`. Straight after login it works. | [16-api-bearer-401](../runbooks/16-api-bearer-401.md) |
| 17 | `proxy-maintenance` | SAML through the proxy (OIDC breaks too) | The proxy is left in maintenance mode after a Keycloak upgrade: a `return 503` with a maintenance page and `Retry-After` in front of Keycloak, which is healthy. The proxy's health check stays green. | Proxy: `Sign-in is down for planned maintenance` (HTTP 503) where Keycloak's login page should be. Proxy log: `503 ... upstream=- upstream_status=-` (nginx answered by itself, unlike 502 and 504) | [17-service-unavailable](../runbooks/17-service-unavailable.md) |
| 18a | `client-cert-missing` | Partner client on the proxy's mutual-TLS route | The partner system is redeployed without its client certificate and connects without one. | nginx: `400 Bad Request`, `No required SSL certificate was sent` (496 inside nginx). Proxy log: `ssl_client_verify=NONE`; at info level, `client sent no required SSL certificate` | [18-client-cert](../runbooks/18-client-cert.md) |
| 18b | `client-cert-expired` | Partner client on the proxy's mutual-TLS route | The partner's client certificate expired yesterday; it still sends it. | nginx: `400 Bad Request`, `The SSL certificate error` (495 inside nginx). Proxy log: `ssl_client_verify=FAILED:certificate has expired` | [18-client-cert](../runbooks/18-client-cert.md) |
| 19 | `cors-blocked` | OIDC RP's page calling the API from the browser | The API's `Access-Control-Allow-Origin` gains a trailing slash, `https://LAB_HOST:8182/`. The preflight still allows the call, so the API answers it with 200. The RP's server-side call still works. | Page: `API call from the browser failed: TypeError: Failed to fetch`. Console: `has been blocked by CORS policy: The 'Access-Control-Allow-Origin' header has a value 'https://idlab.home:8182/' that is not equal to the supplied origin`. API log: `event=api_request_ok`, a success | [19-cors-blocked](../runbooks/19-cors-blocked.md) |

| 20 | `totp-clock-drift` | OIDC (MFA user grace) | The clock on grace's authenticator app (the `authenticator` container, libfaketime) runs 3 minutes fast: her codes are 6 steps of 30 s ahead, and Keycloak accepts only 1 step either side. Keycloak's clock is right. | Keycloak (as grace, after her password): `Invalid authenticator code.` Keycloak log: `type="LOGIN_ERROR", ... userId="<grace>", error="invalid_user_credentials", ... selected_credential_id="<her OTP credential>"` | [20-totp-clock-drift](../runbooks/20-totp-clock-drift.md) |

| 21 | `otp-policy-changed` | OIDC (new starter ivan) | An admin sets the realm's OTP policy to HmacSHA256 and 8 digits. Enrolments keep their own values, so grace still signs in; ivan's app, like many, ignores those values in the QR code and makes SHA1, 6-digit codes. | Keycloak's Mobile Authenticator Setup page (as ivan): `Invalid authenticator code.` Keycloak's log: nothing (it raises no event for a refused setup code). Admin events: `UPDATE REALM` at the time of the change | [21-otp-policy-changed](../runbooks/21-otp-policy-changed.md) |

| 22 | `mfa-lockout` | OIDC (MFA user grace) | Five wrong one-time codes, 3 s apart, lock grace's account for 5 minutes (brute-force protection, `failureFactor` 5; the gaps keep the quick-login rule out of it). Her right password and code fail until an admin unlocks her. | Keycloak (as grace, after her correct password): `Invalid username or password.` Keycloak log: `type="LOGIN_ERROR", ... error="user_temporarily_disabled", ... username="grace"`, after five `invalid_user_credentials` at the code step | [22-mfa-lockout](../runbooks/22-mfa-lockout.md) |

| 23 | `radius-challenge-unsupported` | RADIUS (NAS), MFA user heidi | heidi is in the directory's `mfa-required` group, so after her password the server answers Access-Challenge. The NAS's challenge-response setting is off, so, as RFC 2865 requires of a NAS that can't prompt, it treats the challenge as a reject. dave, without MFA, still logs in. | NAS: `nas: Access-Reject`, with no prompt for a code. Server log: `Auth: Challenge sent: [heidi] (from client nas port 0)` and then nothing for that attempt: no second Access-Request | [23-radius-challenge-unsupported](../runbooks/23-radius-challenge-unsupported.md) |

| 24 | `cookie-dropped` | SAML | The direct SP's session cookie becomes `SameSite=None` without `Secure` (its settings file loses the Secure line), and browsers refuse it. Keycloak and the SP both log a successful login. The SAML SP behind the proxy has its own settings and still works. | SP, straight after the password: `Your session has expired. Please log in again.`, and again on every retry. SP log: `event=saml_login_ok`, then `event=saml_session_missing path=/debug session_cookie=absent`. Keycloak log: `type="LOGIN"`. Browser (DevTools Issues; not the console): `SameSiteNoneInsecure` | [24-cookie-dropped](../runbooks/24-cookie-dropped.md) |
| 25 | `login-timeout` | OIDC | The realm's login timeout (`accessCodeLifespanLogin`) is cut from 1800 s to 20 s, through the Admin API. A login page left open longer than that has no login session behind it on the server. | After a 30 s wait on the login page, on pressing **Sign In**: the login form again with `Your login attempt timed out. Login will start from the beginning.` Keycloak log: `type="LOGIN_ERROR"`, `error="expired_code"`, `userId="null"`. Browser (HAR, not the console): the form POST sent with `AUTH_SESSION_ID`, more than 20 s after the page, answered by a redirect back to the login form. A saved login URL opened with no cookies: `Restart login cookie not found.`, `error="cookie_not_found"` | [25-login-timeout](../runbooks/25-login-timeout.md) |
| 26 | `wrong-account` | OIDC | A shared PC's browser holds carol's Keycloak session (she signed out of the app, not of Keycloak). The lab keeps that browser as `.state/browser/shared-pc.json` (Keycloak's cookies, mode 0600, gitignored) and `break` fills it. Nothing on any server changes. | alice's login at that PC shows no form, and the app shows `carol@idlab.example`, with carol's roles (no `lab-user`). App log: `event=oidc_login_ok ... preferred_username=carol`. Keycloak log: a `type="LOGIN"` for carol with the session id of her earlier login. HAR: the authorisation request carries `KEYCLOAK_IDENTITY` and is redirected straight to the app, with no `login-actions` POST. Keycloak's sessions list for carol: one session, started before the attempt | [26-wrong-account](../runbooks/26-wrong-account.md) |

## How the scenarios work

Every scenario is:

- **reproducible:** driven by scripts, with no manual clicking
- **reversible:** `fix.sh` restores a working state
- **idempotent:** `break` and `fix` read the *live* state first (Keycloak Admin API and its LDAP connection test, container clocks, SP trust store, the NAS's secret, the proxies' settings as their containers see them, the issuer Keycloak reports through the reverse proxy, what the edge app answers through it, the egress app's proxy variables as its process has them, the mTLS client's certificate checked as nginx checks it, and the `Access-Control-Allow-Origin` the API really sends), so running either twice is a no-op

The proxy scenarios change one setting file each in `.state/proxy/` (healthy defaults in `proxy/defaults/`) and reload nginx with `nginx -t && nginx -s reload`, as an admin would. If nginx rejects a change, the previous file is put back. `proxy-gateway-timeout` changes the app behind the proxy instead, through `.state/oidc-rp-proxied/callback-delay`; the proxy keeps its timeout. `redirect-loop` works like the other proxy scenarios, on `.state/proxy/edge-location.conf`, but is detected by what the app answers through the proxy: a redirect to the URL that was asked for.

`proxy-maintenance` is a proxy scenario too, on `.state/proxy/kc-maintenance.conf`, included in the Keycloak locations of the `:8183` server but not in `/nginx-healthz`. The OIDC app behind the proxy fails in one of two ways: if it hasn't cached Keycloak's discovery document since it started, its own back-channel request gets the 503 and it shows `503 Server Error: Service Temporarily Unavailable for url: https://proxy:8183/...`; otherwise the browser gets the maintenance page.

The client-cert scenarios change the client, not the proxy: they remove the partner's certificate and key from `.state/mtls-client/`, or replace them with a lab-CA certificate that expired yesterday. `cors-blocked` changes the API's `.state/api/cors-allow-origin`, which it re-reads on every request.

`cookie-dropped` changes the direct SAML SP's `.state/saml-sp/session-cookie.conf`, which it re-reads on every response (healthy default in `apps/saml-sp/session-cookie.conf`); the SP behind the proxy doesn't read it. It is detected from the `Set-Cookie` the SP really sends on `/login`, fetched with the user agent `idlab-status`, which the SP logs on its `saml_authn_request` line so that status checks can be told from real logins.

`login-timeout` changes the realm's `accessCodeLifespanLogin` through the Admin REST API, sending the whole realm back as the admin console does, and is detected from the live value (healthy: 1800). It needs no `--fresh`. The Admin API accepts any value from 1 s and refuses 0 or less (`cannot be 0`); the admin console may enforce a larger minimum, which wasn't tried. The lab uses 20 s, and the browser test (`oidc-stale` in `tests/e2e.py`) waits 30 s on the login page. A user who signs in straight away is unaffected. Its second check, `oidc-bookmark`, opens a saved Keycloak URL with no cookies, which fails whatever the timeout is.

`wrong-account` is a fault in the user's browser, which the lab can't reach, so the lab keeps a stand-in for the shared PC: its saved browser state, `.state/browser/shared-pc.json` (the tests container mounts `.state/browser/`). `break` runs `e2e.py oidc-pc-signin` as carol: she signs in at the OIDC app, clicks **Clear local session** (the app's own session ends, Keycloak's doesn't) and the state keeps only Keycloak's cookies. The scenario's login, `oidc-shared-pc` as alice, loads that state, so Keycloak signs her in as carol with no form; the test reports `wrong-identity`. Any other login, including `oidc alice`, uses a fresh browser and is unaffected. `fix` runs `oidc-pc-signout` in the saved browser: Keycloak's logout page (*Do you want to log out?*, then **Logout**, clicked through as a user would), a check that Keycloak then asks for a login, and deletion of the state file, so no cookie value stays on disk. `scenario_detect` reports **broken** only when the state file's `KEYCLOAK_IDENTITY` is carol's and Keycloak still has that session; a state file with no live session, or a carol session with no state file (a restart, an idled-out session, a stray login), is reported as `unknown` with `stale:` and the reason, and `fix.sh` clears it (the browser sign-out if there is state, then any session left through the Admin API). `scripts/test.sh --fresh` and `scripts/setup.sh --force` also delete the saved state, since the session it holds went with the database.

`totp-clock-drift` shifts the authenticator container's clock through `.state/authenticator/faketime.rc`, as `clock-skew` does the SAML SP's. `otp-policy-changed` changes the realm's OTP policy through the Admin REST API, sending the whole realm back with the policy changed, as the admin console does: Keycloak ignores a partial update without `otpPolicyType`. Its evidence is a silence: `scripts/test.sh` checks that Keycloak logged no `*_ERROR` event for the refused setup. `radius-challenge-unsupported` changes the NAS, not the server, like `radius-shared-secret-mismatch`: its challenge-response setting is a file in the NAS's volume, `/var/lib/nas/challenge` (`yes` or `no`). `mfa-lockout` signs in through Keycloak's login forms with curl five times, with the demo password and a wrong code, and is detected from the account's brute-force record in the Admin REST API; fix is the admin's *Unlock*.

The API scenarios change Keycloak, not the API, through the Admin REST API like `redirect-uri-mismatch`: the `audience idlab-api` mapper on the `oidc-rp` client, or that client's access token lifespan. Tokens issued before a change keep their old values until they expire, so test with a new login.

The egress proxy scenarios 11 to 13 work the same way on Squid: one include file each in `.state/squid/` (healthy defaults in `squid/defaults/`), applied with `squid -k parse && squid -k reconfigure`. `proxy-bypass` changes the app instead: its `HTTPS_PROXY` and `NO_PROXY` are in `.state/oidc-rp-egress/proxy.env`, and as with any environment variable the container is recreated to pick them up. For 11 to 13 the app fails after the password, at the token request, because it already has Keycloak's discovery document; if it has restarted since its last login, the same error appears straight after **Log in**.

## Evidence packs

`evidence-packs/` holds what a support engineer would see from each tool while a scenario is happening: one pack for the healthy lab and one for each of the 28 scenarios, as redacted JSON for the support-training game. The answer keys (`evidence-packs/answers/`) are separate from the packs and are never shown with them. [FORMAT.md](../evidence-packs/FORMAT.md) describes the files.

```bash
scripts/evidence-packs.sh             # healthy, then every scenario: break, capture, fix
scripts/evidence-packs.sh <name>...   # only these (healthy, or scenario names)
scripts/evidence-packs.sh --twice <name>...   # build each twice, and check the two agree
```

A full build breaks and fixes every scenario in turn and takes about 25 minutes; the lab ends healthy. After any change to the builder or the redaction, rebuild all 29, so every pack comes from the same builder.

While each pack is captured, other staff (judy, kevin, laura, mike, and a second partner system with its own client certificate) sign in through every route the scenario leaves working, in a fixed order, so a rebuilt pack has the same lines as before. The builder adds those users to a running lab if they're missing, and `scripts/setup.sh` issues the partner's certificate. [FORMAT.md](../evidence-packs/FORMAT.md#background-traffic) has the details.

The builder stops if `docker compose logs --since` returns nothing for a service whose latest line it can see. Docker 29.10 did that for containers created before a daemon restart, which left their logs empty in every pack. Recreate the services it names with `docker compose up -d --force-recreate --no-deps <services>`, then build again.

## Tests

```bash
scripts/test.sh            # build, start or reuse the lab, run every check
scripts/test.sh --fresh    # also delete the volumes first (Keycloak database, directory, NAS secret), so everything is re-created
scripts/test.sh --down     # stop the lab afterwards
```

The 402 checks cover:

- container health, the OIDC issuer directly and through the proxy, the apps over TLS verified against the lab CA (directly, through the reverse proxy, and the egress proxy's OIDC app), and an `ldapwhoami` bind as Keycloak's service account over LDAPS
- that the OIDC app behind the egress proxy has no route to Keycloak without it
- that Keycloak ignores X-Forwarded headers sent by anyone but the proxy (a direct request with forged headers still gets the `:8180` issuer)
- that the API answers a call with no token with a bare `WWW-Authenticate: Bearer` challenge, and a malformed token with `error="invalid_token"`, and allows the browser's preflight from the OIDC app's origin
- that the proxy's mutual-TLS route accepts the partner client's certificate, from curl and from Chromium, and refuses a request without one with a 400
- a real Chromium login to each app, directly and through the reverse proxy (including the edge OIDC app it reaches over plain HTTP), and to the OIDC app behind the egress proxy (with its back channel in Squid's log), as a local user (alice) and as an LDAP user (dave)
- the direct OIDC app calling the API with its access token (with the token's `iat` and `exp` in the API's log), its debug page calling the API from the browser (cross-origin, under CORS), and handing out the raw token on `/debug/access-token`
- a RADIUS login from the NAS as dave (Access-Accept), and with a wrong password (Access-Reject)
- heidi's RADIUS login with MFA: her password gets an Access-Challenge whose Message-Authenticator the NAS verifies, and her code an Access-Accept; the same code again, a wrong code, and a `State` the server never issued all rejected; and, through a relay that tampers with the challenge (`tests/radius-tamper.pl`), the NAS refusing one without Message-Authenticator or with one that doesn't verify, and never answering it
- the authenticator app passing the RFC 6238 test vectors and having no network; grace's MFA logins to the OIDC and SAML apps with a code from it; Keycloak refusing a code she has already used and a wrong one with `Invalid authenticator code.` (and logging `LOGIN_ERROR ... error="invalid_user_credentials"`), counting both failures, and the admin's unlock clearing them; and ivan, a new starter, setting up an authenticator at his first login
- for every scenario: break (twice), detected as broken, the exact error in the browser (or in the NAS's output), the matching log line, fix (twice), detected as healthy, and a successful login again
- scenario by scenario, what still works and what else the break leaves behind:
  - `ldap-bind-failure`: alice (a local user) still logs in while LDAP users can't
  - `radius-shared-secret-mismatch`: dave still logs in to the OIDC app while RADIUS is broken
  - every proxy scenario: alice still logs in to the same app directly, bypassing the proxy
  - `proxy-auth-required`: the `egress-svc` account gets through Squid
  - `proxy-tls-interception`: the certificate presented for Keycloak is issued by the inspection CA
  - `redirect-loop`: alice still logs in to the OIDC app through the proxy's other route
  - `api-bearer-audience`: the login itself still works
  - `api-bearer-expired`: a call straight after login still works
  - `proxy-maintenance`: the 503 carries `Retry-After` and the proxy's health check still answers 200
  - the client-cert scenarios: curl gets the same 400 and the proxy's error log gives nginx's reason
  - `cors-blocked`: the server-side API call still works, and the API logged the browser's preflight and its successful `GET`
  - `proxy-bypass`: the fix saved the broken container's log, with its `backchannel_failed` line, before recreating it
  - `cookie-dropped`: alice still logs in to the SAML SP behind the proxy; Keycloak logged a successful `LOGIN` and the SP `saml_login_ok`; and the browser evidence shows the `Set-Cookie` with `SameSite=None` and no `Secure` on the `/saml/acs` response, Chromium's refusal (`SameSiteNoneInsecure`), and the cookie missing from the jar back at the app
  - `login-timeout`: alice still logs in straight away; the HAR shows the form POST more than 20 s after the login page, with its `AUTH_SESSION_ID` cookie, answered by a redirect back to the login form and never to the app; the cookie summary holds no `KEYCLOAK_IDENTITY`; Keycloak logged `expired_code`; a saved login-action URL opened with no cookies gets `Restart login cookie not found.` and `cookie_not_found`; and an admin event records the realm update
  - `wrong-account`: alice still logs in as herself in a fresh browser; the HAR shows `KEYCLOAK_IDENTITY` sent to Keycloak, a 302 straight to the app and no login form POST; the cookie summary shows Keycloak's session in the jar before the login; the saved page shows carol and not the `lab-user` role; carol has exactly one Keycloak session, and Keycloak logged a `LOGIN` for her; and after the fix the saved state is gone, carol has no session and alice is asked to sign in
- that brute-force protection, which is on for the whole realm, has recorded no failed login for alice or dave
- last, that no password or secret from `.env`, authorisation code, OAuth state or other one-time login value (`nonce`, `code_challenge`, `Signature`, `session_code`, `client_data`) appears in any container's log, that the proxy's log has each of those five masked as `***`, no JWT (access or ID token) in any container's log, saved page or `test.log`, no private key in any container's log or `test.log`, and no TOTP secret, or one-time code that was submitted, in any container's log, saved page or `test.log`. Those last two scanners first prove themselves on a temporary directory: they must report a made-up secret and code planted where a leak would show, and pass the same directory without them.
- the browser evidence (below): that every browser run saved a HAR, a cookie summary and its console; that none of them holds a secret from `.env`, a JWT, an authorisation code, OAuth state, one-time login value, SAML message, `RelayState` or any cookie value the browser held during the run, and that no HAR field survived redaction (cookie values, `Authorization`, form fields, response bodies); that `e2e.py`'s own check of each run found nothing; and that no cookie value the browser held appears in any container's log, nor in Keycloak's successful `LOGIN` events (at info level since this change, with session IDs and `code_id`, which are kept), which must also hold no secret, token or code. The redactor proves itself on a made-up HAR, and the scanner reports a planted HAR and cookie summary and passes the same files redacted.

`scripts/test.sh` never writes a secret to `test-results/`: the value of every password and secret from `.env` is replaced with `<redacted>` in its log. One-time codes reach the browser on its standard input, never on a command line, so they're not in the log either.

Screenshots, page HTML and a full log go to `test-results/`. Every browser run also saves, next to its screenshot:

- `<app>-<time>.har`: the login's HTTP traffic, redacted by `tests/evidence.py`. URLs, methods, status codes, redirects, header names, `Set-Cookie` attributes and timings are kept; cookie values, `Authorization` values, one-time values in URLs (`code`, `state`, `SAMLRequest`, `Signature`, `session_code`, `client_data`, ...) and form fields other than the username are masked, and response bodies are never recorded. The unredacted HAR Playwright records stays in a temporary folder inside the browser's container and is deleted when the run ends, however it ends.
- `<app>-<time>-cookies.json`: the cookie jar at the app, at Keycloak, back at the app and at the end: each cookie's name, domain, path, `Secure`, `HttpOnly`, `SameSite` and expiry, never its value. `refusedByBrowser` lists the cookies the browser refused and why (for example `SameSiteNoneInsecure`). Those reasons come from Chromium's DevTools protocol, so they're Chromium only; `inferredRefused` lists cookies a `Set-Cookie` header set that never reached the jar, worked out from the HAR, which any browser's HAR allows.
- `<app>-<time>-console.txt`: the browser console's messages.

[`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs the same script on `ubuntu-latest` with `LAB_HOST=localhost`.

## Rotating secrets

```bash
scripts/setup.sh --rotate     # new random value for every secret in .env; certificates untouched
scripts/test.sh --fresh       # recreate the lab with them, then prove it still works
```

`--rotate` replaces `KC_ADMIN_PASSWORD`, `POSTGRES_PASSWORD`, `DEMO_PASSWORD`, `OIDC_CLIENT_SECRET`, `OIDC_PROXIED_CLIENT_SECRET`, `OIDC_EGRESS_CLIENT_SECRET`, `OIDC_EDGE_CLIENT_SECRET`, `LDAP_ADMIN_PASSWORD`, `LDAP_BIND_PASSWORD`, `RADIUS_LDAP_BIND_PASSWORD`, `RADIUS_SECRET`, `EGRESS_PROXY_PASSWORD`, grace's `GRACE_TOTP_SECRET` and the two apps' session keys. It prints none of them.

The second step matters. Postgres, the Keycloak admin account, the demo users, the OIDC client secrets and the directory's passwords only receive their values when the databases are first created, and the NAS stores its copy of the RADIUS secret when its volume is first created. `--fresh` deletes the Keycloak, LDAP and NAS volumes, re-imports the realm, re-seeds the directory and the NAS. That also discards anything you changed by hand in the admin console. Afterwards, look up the new demo password with `grep '^DEMO_PASSWORD=' .env | cut -d= -f2`. Existing browser sessions will no longer work, so sign in again. If you added grace to your phone, add her again: the old entry's codes no longer work.

When you'd do it:

- **A secret has been seen** somewhere it shouldn't be: a screen share or recording, a screenshot, a chat or support ticket, a terminal transcript, a log, or an AI assistant session.
- **`.env` has left the machine**: copied to another host, a backup or a laptop.
- **Someone no longer needs access**: they had the admin or demo password and shouldn't keep it.
- **Before a demo or handing the lab to someone else**, and periodically as good hygiene.

If a **private key** may have been exposed, especially `certs/ca.key`, rotating `.env` isn't enough. Run `scripts/setup.sh --force` to regenerate the CA, TLS and signing keys as well as the secrets, then `scripts/test.sh --fresh`. Remove the old CA from anywhere you trusted it.

## Upgrading an existing lab

After pulling a new version, run:

```bash
scripts/setup.sh          # adds any new secrets, certificates and settings; keeps your existing secrets
scripts/test.sh --fresh   # rebuilds the lab from the repository and .env, and proves it works
```

`--fresh` deletes the lab's volumes: the Keycloak database (with anything you changed in the admin console), the LDAP directory and the NAS's copy of the RADIUS secret. They're re-created from the realm import, the seed LDIF and `.env`. Your `.env`, `certs/` and `.state/` are kept. [CHANGELOG.md](../CHANGELOG.md) lists what each phase added and why it needs these steps.

## Troubleshooting

### `ERR_EMPTY_RESPONSE`: "This page isn't working · idlab.home didn't send any data"

**Cause:** you opened an `http://` URL, such as `http://idlab.home:8181`. The lab's ports speak only TLS. When a plain-HTTP request arrives on a TLS port, the server can't parse it and closes the connection without replying. There's no HTTP listener to redirect you to HTTPS. Browsers often autocomplete the `http://` version once you've typed it.

**Fix:** type the full `https://` URL, for example `https://idlab.home:8181/`. If the address bar keeps suggesting the `http://` one, highlight that suggestion and press **Shift+Delete** (Chrome or Edge) to remove it.

**Check from the lab host:**

```bash
curl -sS http://localhost:8181/                                  # curl: (52) Empty reply from server
curl -sS --cacert certs/ca.crt https://localhost:8181/healthz    # {"status":"ok"}
```
