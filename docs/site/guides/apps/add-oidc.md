---
title: Add OIDC to an app
description: Put an app behind Zitadel sign-in with an oauth2-proxy sidecar, or wire native OIDC, and the identity contract backends must follow.
sidebar:
  order: 2
---

There are two ways an app gets Zitadel sign-in:

| Pattern | Use when | Examples |
|---|---|---|
| **oauth2-proxy forward-auth** | The whole host should require sign-in and the app has no OIDC code | n8n, uptime-kuma |
| **Native OIDC** | Some pages must stay public, or non-browser clients cannot carry a proxy cookie | Vaultwarden |

Both start the same way: in the app's catalog entry set `needs_oidc: true`
and list the callback. For your own app, the entry is in `catalog.org.yaml`.
The example app here is `billing`:

```yaml title="catalog.org.yaml"
  - name: billing
    kind: app
    compose_path: apps/first-party/billing/compose.yaml
    subdomain: billing
    needs_db: false
    needs_oidc: true
    oidc_redirect_uris:
      - "https://billing.${DOMAIN}/oauth2/callback"
    zitadel_roles:
      - "billing:access"
      - "billing:admin"
```

On the next `quarantine start` with `billing` in the manifest,
`provisioners/zitadel.sh` creates a Zitadel project `billing` (role required to
log in), the roles listed in `zitadel_roles`, and an OIDC application
`billing` in it (code flow, refresh
tokens, web app, `client_secret_basic`, `idTokenUserinfoAssertion` and
`idTokenRoleAssertion` on), stores the client id
and secret in `secrets.sops.yaml`, and exports `OIDC_CLIENT_ID_BILLING` and
`OIDC_CLIENT_SECRET_BILLING` into the environment's `.env`. List only the
persistent host's callback; PR sandboxes add their own at runtime with
`quarantine app add-redirect`.

## Pattern 1: oauth2-proxy sidecar

### Add a proxy block

Copy an `oauth2-proxy-<app>` block from another app's `compose.yaml` into yours and rename every
`-<app>` suffix (service key, `container_name`, `profiles`, the two OIDC
variables, and every router, service and middleware name; Traefik names are
global, so collisions break other apps silently):

- **Single host, no PR sandboxes**: copy `oauth2-proxy-n8n` from
  `apps/third-party/n8n/compose.yaml`. Give it a unique
  `OAUTH2_PROXY_COOKIE_NAME`.
- **Several hosts (frontend + API) or PR-sandboxed**: start from the same
  block, and template every hostname, `container_name` and router name from
  `${SUBDOMAIN}` so each sandbox gets its own (see
  [PR sandboxes](../pr-sandboxes.md)).

Key settings:

| Setting | Value | Why |
|---|---|---|
| `OAUTH2_PROXY_OIDC_ISSUER_URL` | `https://auth.${DOMAIN}` | Per-environment issuer |
| `OAUTH2_PROXY_EMAIL_DOMAINS` | `"*"` | Safe only because Zitadel's project role check already refused anyone without a role in this app |
| `OAUTH2_PROXY_UPSTREAMS` | `static://202` | Traefik does the proxying; oauth2-proxy only answers `/oauth2/auth` |
| `OAUTH2_PROXY_REDIRECT_URL` | `https://<sub>.${DOMAIN}/oauth2/callback` | Must match the catalog |
| `OAUTH2_PROXY_COOKIE_DOMAINS`, `OAUTH2_PROXY_WHITELIST_DOMAINS` | `.${DOMAIN}` | Only for multi-host apps, so the cookie and the `rd` return URL work on the API host too |
| `forwardauth.address` | `http://quarantine-oauth2-proxy-<app>:4180/oauth2/auth` | Target the container name; a service alias would round-robin between PR sandboxes |

### Attach the middlewares to your routers

```yaml title="apps/first-party/billing/compose.yaml (labels)"
- traefik.http.routers.billing.middlewares=oauth2-errors-billing,oauth2-auth-billing
```

Order matters: `oauth2-errors-<app>` first (turns 401 into a redirect to
`/oauth2/sign_in`), `oauth2-auth-<app>` second. Give your catch-all `Host()`
router a priority below 100 so `/oauth2/*` reaches the proxy's own router
(10 works). For a separate API host, add a higher-priority
`Method(\`OPTIONS\`)` router without the middlewares, or CORS preflights fail.

### Identity contract for backends

If the backend needs to know who the user is:

- Set `OAUTH2_PROXY_SET_AUTHORIZATION_HEADER: "true"` and keep `Authorization`
  in `authResponseHeaders`. The backend then receives
  `Authorization: Bearer <id_token>`.
- Request scopes `openid email profile urn:zitadel:iam:user:resourceowner urn:zitadel:iam:org:projects:roles`
  (add `offline_access` for refresh).
- **Verify the JWT in the backend** (signature against
  `https://auth.<domain>/oauth/v2/keys`, issuer, expiry, audience). Do not trust
  forwarded headers alone.
- The token's audience list holds the app's client ID **and its Zitadel
  project ID**. An app that only accepts its own client ID rejects the login
  (Vaultwarden: "is not a trusted audience"). Tell it to trust the project
  ID too; `quarantine start` exports it as `ZITADEL_PROJECT_ID_<APP>`.
- Own login page look and own users: set `zitadel_org: <Name>` in the
  catalog entry. The app's project then lives in that Zitadel organization
  (set its branding in the Console under that organization). Add the scope
  `urn:zitadel:iam:org:id:<id>` to the login request, with the id from
  `ZITADEL_ORG_ID_<APP>`: the login page then shows that organization's
  branding, and people who sign up land in it. Without the scope the login
  falls back to the platform's organization.
- Read the issuer from an environment variable (for example
  `ZITADEL_ISSUER_URL`), never a literal.
- `idTokenUserinfoAssertion` must be on, or the ID token has no email or name.
  New applications get it; older ones need the Console toggle "User Info
  inside ID Token". For roles in the ID token, also enable "User Roles Inside
  ID Token" (see [Grant a role](../users/grant-a-role.md)).
- Exclude the container healthcheck path from JWT checks; healthchecks never
  pass through Traefik.
- Keep a switch for local development without a proxy (for example
  `AUTH_MODE=required|off`).

## Pattern 2: native OIDC

Point the app at `https://auth.${DOMAIN}` with `${OIDC_CLIENT_ID_<APP>}` and
`${OIDC_CLIENT_SECRET_<APP>}`, and use the callback path the app expects in
`oidc_redirect_uris` (Vaultwarden: `/identity/connect/oidc-signin`). No proxy
block. An app that serves several hosts from one application adds each
host's callback with, for example,
`quarantine app add-redirect billing https://eu-billing.dev.qualisoft.example/api/auth/callback`.

## Check it

```bash title="On the VM after quarantine start"
quarantine app list-redirects billing
curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' https://billing.dev.qualisoft.example/
# 302 https://auth.dev.qualisoft.example/oauth/v2/authorize?... for a proxied app
```

## Who can sign in

Only people with a role in the app's project. Anyone can register on
Zitadel's login page, so keep the default role check unless the app is meant
to be public (then set `zitadel_role_check: false` and decide access in the
app). Grant access with
`quarantine user grant <email> billing billing:access`. See
[Add a user](../users/add-a-user.md).

Zitadel makes this check, before oauth2-proxy ever sees the person. That is
why a sidecar can set `OAUTH2_PROXY_EMAIL_DOMAINS` to `"*"`. The
sidecars share one cookie secret (`core.oauth2_proxy.cookie_secret`), which
only signs each sidecar's own session cookie. notify's has a secret of its
own, so its sessions can be ended without signing people out elsewhere.

One case needs more. If several instances of one app share a single Zitadel
application (for example a shared instance plus one instance per customer),
their members all hold the same roles and Zitadel cannot tell the instances
apart. Give each instance's sidecar its own email allowlist as well.
