# Choosing a role at sign-up: design

Date: 2026-12-20. Status: proposal, waiting for approval. Nothing is built
yet.

## Why

An app's catalog entry can already give everyone who signs up from that
app a default role (`zitadel_signup_roles`, see `ensure_signup_roles` in
`provisioners/zitadel.sh`). Some apps need the person to say what they are
when they sign up. The first is Beaumora: a professional, a supplier, a
trainer and a client each need a different role. Admin access is still
granted by hand.

## Goals

- A new optional catalog field, `zitadel_signup_role_choices`, lists the
  roles a person may pick from when they sign up from that app.
- Without the field, nothing changes for any app.
- With it, the person gets exactly one role from the list, or the
  `zitadel_signup_roles` default when they made no valid choice. No value
  sent by the browser can get them a role that is not on the list.
- Admin roles can never be on the list.
- Manual grants (Console, `quarantine user grant`) work as before. Nothing
  changes a person's roles after their account is created.

## Non-goals

- Changing a role after sign-up from the app. Admins do that by hand.
- Custom fields on Zitadel's Register form.
- Moving to Zitadel's v2 login.
- Prod. Beaumora is on dev only.

## What Zitadel v4.21.0 allows

Checked against the source at tag `v4.21.0` (commit `09bc53d6`) and
`github.com/zitadel/oidc/v3` v3.47.5, which that tag's `go.mod` uses.

1. **The Post Creation action can read the request's scopes.**
   `internal/actions/object/auth_request.go` (`AuthRequestFromDomain`) gives
   the action `ctx.v1.authRequest`, including `request.oidc.scopes` from
   `requestFromDomain`. Field names are lower camel case because
   `internal/actions/config.go` sets `goja.UncapFieldNameMapper()`. Both
   sign-up paths pass the original auth request:
   `register_handler.go:125` (Internal Authentication) and
   `external_provider_handler.go:913` (External Authentication), both
   calling `runPostCreationActions` in `custom_action.go`.
2. **Made-up scopes are dropped, project role scopes are kept.**
   `op.ValidateAuthReqScopes` (zitadel/oidc `pkg/op/auth_request.go`)
   removes every scope apart from the standard ones and those the client
   allows. Zitadel's `isScopeAllowed` (`internal/api/oidc/client_converter.go`)
   allows a fixed set of `urn:zitadel:iam:...` prefixes, plus
   `urn:zitadel:iam:org:project:role:<key>` for each role key of the
   client's own project. A scope such as `beaumora_role=trainer` therefore
   never reaches the action. `urn:zitadel:iam:org:project:role:beaumora:trainer`
   does.
3. **The trap: Zitadel adds every role scope on its own.**
   `assertProjectRoleScopesByProject` (`internal/api/oidc/auth_request.go`)
   appends a role scope for **every** project role when the request has
   none and the project has `projectRoleAssertion`. This platform turns that
   on for every project (`ensure_project_id`). So a normal sign-in with no
   choice reaches the action with all of the app's roles in its scopes. The
   action cannot treat "role scopes present" as "the person chose".
4. **`login_hint` is the user name field.** The v1 login fills the
   login-name box with it. It is not a place for a role.
5. **The v1 Register form has no custom fields**, and Actions v1 only run
   in the v1 login, which is the one this platform uses (`ensure-features`
   keeps `loginV2.required` off).

## Options

### A. A role scope in the login request (recommended)

Whatever starts the login adds one scope,
`urn:zitadel:iam:org:project:role:<chosen role>`, and sends the person to
Zitadel's register page (`prompt=create`). The app's sign-up action reads
the request's role scopes and grants the chosen one if it is allowed.

Rule in the action, in this order:

1. The request is not for this app's client id: do nothing (as today).
2. Collect every scope that starts with
   `urn:zitadel:iam:org:project:role:`.
3. If there is **exactly one**, and its role is in the choices list
   (written into the action by the provisioner from the catalog), grant
   only that role.
4. Otherwise grant `zitadel_signup_roles` (which may be empty).

Why exactly one: when nobody chose, Zitadel's own assertion adds every
project role (point 3 above), so there are always at least two. The
provisioner requires at least two choices, so an app with one role cannot
turn Zitadel's automatic scope into a "choice". A request with two or more
role scopes, chosen or forged, gets the default.

- **Security.** The browser controls the whole login URL, so the scope is
  untrusted. That is fine: every role on the list may be picked by anyone,
  so a forged scope for a listed role gets the person nothing they could
  not pick. A forged scope for any other role (an admin role, another
  app's role, a role of a different project, a made-up string) is either
  removed by Zitadel before the action runs or ignored by the action, and
  the person gets the default. The list is in the action's script, which
  only the provisioner writes. The action still runs only at account
  creation, so it never changes an existing person's roles.
- **Zitadel upgrades.** Depends on Actions v1, the v1 login, the
  `request.oidc.scopes` field and the role scope rules above. The existing
  `zitadel_signup_roles` already depends on the first two. If a later
  version stops passing role scopes, the person gets the default, since
  the action is `allowedToFail` and falls back. The bash tests check the
  generated script; the upgrade checklist gets one line: sign up with a
  choice on dev.
- **Work per app.** Catalog: one field. App: a page or buttons that start
  the login with the scope. Only on sign-up: a role scope on a normal
  sign-in limits that token's roles to the one asked for.
- **oauth2-proxy.** oauth2-proxy sends a fixed scope set
  (`OAUTH2_PROXY_SCOPE`), so an app behind it cannot add a scope per
  person. This works for apps that run their own OIDC login. Beaumora
  is moving there: beaumora#15 (the app's own Zitadel login, with a
  `/oauth2/login` that already sends `prompt=create` for sign-up) and
  platform-quarantine#235 (drops oauth2-proxy-beaumora). This design
  builds on those two.

### B. One oauth2-proxy per role

A page outside the gate links to `/oauth2-<role>/start`. Each role has
its own oauth2-proxy instance with the role scope in `OAUTH2_PROXY_SCOPE`.
The action is the same as in A.

- Security: the same as A.
- Zitadel upgrades: the same as A.
- Work per app: four more containers, routes, cookies and redirect URIs for
  Beaumora, and an extra one every time a role is added. The page in front
  of the gate is a new public surface.
- oauth2-proxy: the only option that keeps it. Not worth it, because
  Beaumora is dropping the gate anyway.

oauth2-proxy's alpha config can forward some query parameters to the
login URL (`loginURLParameters`). It is not verified that this can add a
scope, and the platform does not use alpha config. Not pursued.

### C. Zitadel's v2 login with a custom field

The v2 login (the `zitadel-login` container) is a separate Next.js app.
Its register form has no custom fields either, so this means a fork of
it. It also does not run Actions v1, so every existing
`signupRoles_<app>` action would stop working, and the choice would need
Actions v2 targets (a service we would write) instead. Console's redirect
into the v2 login dead-ends today (zitadel/zitadel#10526, #11134, #11142),
which is why `ensure-features` keeps it off.

- Security: as good as the fork and service.
- Zitadel upgrades: worst. A fork tracks every upstream login release.
- Work: highest, and it touches every app's sign-up.
- oauth2-proxy: unaffected.

### D. "Choose your access" page after sign-up

The person signs up and gets the default role. A platform page then asks
what they are and calls a small service. The service checks the person's
token and grants the chosen role through the Zitadel API.

- Security: the service needs a Zitadel token that can grant roles, which
  in Zitadel's model is org-wide (Org User Manager), so a bug or a leak is
  an escalation to any role in the org. It must also remember that a
  person already chose once, or they could switch role whenever they
  like, and it must never overwrite a grant an admin made.
- Zitadel upgrades: only the stable grant API.
- Work: a new service, its secret, its UI and its state, plus a re-login
  so the token has the new role.
- oauth2-proxy: works behind it.

### Decision

**A.** It is the smallest, has no new credential or service, and cannot
grant anything outside the list. Its upgrade risk is the one the platform
already takes for `zitadel_signup_roles`.

## Design

### Catalog

```yaml
zitadel_roles: [...]
zitadel_signup_roles: ["beaumora:client"]   # fallback, unchanged meaning
zitadel_signup_role_choices:                # new, optional
  - "beaumora:professional"
  - "beaumora:supplier"
  - "beaumora:trainer"
  - "beaumora:client"
```

The provisioner dies, before calling Zitadel, when the field:

- has a role that is not in `zitadel_roles`;
- has fewer than two roles (one role is a default: use
  `zitadel_signup_roles`);
- repeats a role;
- has an admin role. **Admin rule:** the part of the key after the last
  `:` is `admin`, or starts with `admin_` or `admin-` (case-insensitive).
  This catches `beaumora:admin` and Beaumora's `beaumora:admin_super`, etc.
  There is no override. An app that really needs a self-service role named
  like that should rename it. The rule is in one function, so an override
  can be added later if a real case comes up.

### Choosing one role, not several

One. Zitadel adds every role scope by itself when nobody chose (see
above), so "more than one" cannot be told apart from "no choice". It also
keeps a person in one clear group. Beaumora's own business, supplier and
academy roles are per organization inside the app anyway. Someone who is
both a trainer and a professional asks an admin for the second role.

### The action

Still one action per app, `signupRoles_<app>`, on the same two flows and
triggers. It exists when the app has `zitadel_signup_roles`, or
`zitadel_signup_role_choices`, or both. It is removed when it has
neither. For apps without choices, the script stays byte-for-byte what it
is today, so their action is not rewritten on upgrade.

With choices:

```js
function signupRoles_beaumora(ctx, api) {
  var request = ctx.v1.authRequest;
  if (!request || request.applicationId !== "<client id>") {
    return;
  }
  var choices = ["beaumora:professional", ...];
  var prefix = "urn:zitadel:iam:org:project:role:";
  var scopes = (request.request && request.request.oidc && request.request.oidc.scopes) || [];
  var asked = [];
  for (var i = 0; i < scopes.length; i++) {
    if (typeof scopes[i] === "string" && scopes[i].indexOf(prefix) === 0) {
      asked.push(scopes[i].substring(prefix.length));
    }
  }
  var roles = <zitadel_signup_roles>;
  if (asked.length === 1 && choices.indexOf(asked[0]) !== -1) {
    roles = [asked[0]];
  }
  if (roles.length > 0) {
    api.v1.appendUserGrant({ projectID: "<project id>", roles: roles });
  }
}
```

If no choice arrives and the app has no `zitadel_signup_roles`, the person
gets no role. With "role required to log in" on, Zitadel then refuses the
sign-in (APP-asb43). The docs say to set both fields.

### Tests (no Zitadel)

- `tests/test_zitadel_signup_roles.sh`: the action is created or kept when
  only choices are set; validation errors (not in `zitadel_roles`, fewer
  than two, duplicate, each admin shape); unchanged script for apps
  without choices.
- The generated script runs under `node` with fake `ctx`/`api` (skipped,
  with a message, when `node` is missing): a valid choice; no role
  scopes; all roles (Zitadel's own assertion); two chosen; an admin role;
  another project's role; a made-up string; a non-string scope; another
  client id; no default plus no choice.

### Docs and release

- The catalog field docs, next to `zitadel_signup_roles`, with the admin
  rule, the "exactly one" rule and how an app starts the login with the
  scope (`prompt=create` plus the one scope, only on sign-up).
- CHANGELOG: Added, plus "Do this by hand: nothing, unless you want the
  field." Minor version (1.16.0), per `docs/releasing.md`.
- Release with `scripts/release.sh`. Merging the release PR needs your
  approval.

## Beaumora

### Roles (please confirm)

| Zitadel role            | Self-pick at sign-up | Notes |
|-------------------------|----------------------|-------|
| `beaumora:professional` | yes | salon owners and staff |
| `beaumora:supplier`     | yes | |
| `beaumora:trainer`      | yes | Academy |
| `beaumora:client`       | yes, and the default | booking customers |
| `beaumora:admin`        | **never**: by hand | |

The existing `beaumora:access` and `beaumora:admin_*` roles stay. The
provisioner never deletes roles, and deleting one drops it from every
grant.

### platform-quarantine

- Bump core to the new release: `quarantine.yaml` version and commit, and
  the `uses:` commit in `.github/workflows/deploy.yml`.
- Beaumora entry: the new roles in `zitadel_roles`, the choices list,
  `zitadel_signup_roles` changed to `beaumora:client`, and `notes`.
- Builds on #235 (no oauth2-proxy for Beaumora).

### Beaumora app (builds on beaumora#15)

- `GET /oauth2/login?signup=1&role=<x>`: the API checks `<x>` against its
  own list and adds the one role scope only when it is valid and this is
  a sign-up. An invalid `<x>` is dropped, not sent on. This is a
  convenience. Security comes from the action.
- A sign-up page that asks "What brings you to Beaumora?" with the four
  choices, each one starting the login above. The existing sign-up links
  go there.
- After the callback, the role in the ID token's role claim decides where
  a new person lands (professional: business onboarding; supplier and
  trainer: their organisation setup; client: discover). The app's own
  permissions stay as they are. The Zitadel role does not replace them.

## Verification on dev

Sign up a test account from Beaumora with each of the four choices, one
with a forged `beaumora:admin` scope, one with two role scopes, and one
with none. Check each one's grants with `quarantine user show`. Sign up
once each from Wishora and Kujtime and check that they get only
`wishora:user` / `kujtime:access`. Remove every test account.
