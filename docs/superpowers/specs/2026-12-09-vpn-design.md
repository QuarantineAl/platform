# VPN for platform servers: design

Date: 2026-12-09. Status: approved direction, design for review.

## Why

An operator of a platform server (first: QualitechAl's prod server) wants a
WireGuard VPN into it, at `vpn.<domain>`, for two things:

1. **Reach internal services from a laptop**: the shared Postgres (with a
   desktop client), Garage's admin API, and other services that today only
   exist on the server's private Docker networks.
2. **A full tunnel while traveling**: all traffic leaves through the
   server.

The operator manages it alone. When someone else needs access, the
operator makes a profile and sends it to them. Those other people get the
tunnel only, not the internal services.

It belongs in the core platform because "let a company's admins into
their server" is not specific to one customer. Every organization can
switch it on per environment.

## Goals

- `quarantine vpn add|list|remove|show` on the server, and a web page at
  `https://vpn.<domain>` behind Zitadel sign-in, doing the same things.
- Two kinds of profile:
  - **full**: internal services and the internet through the tunnel.
  - **internet-only**: the internet through the tunnel, nothing on the
    server or its Docker networks.
- The server enforces the kind. Editing a profile file on a device cannot
  widen its access.
- Internal services are reachable only on the VPN address. Nothing new is
  published on the public IP except the WireGuard UDP port.
- Survives a rebuild: with the encrypted secrets and the latest backup,
  every existing profile works again without being re-sent.
- Off unless an environment asks for it.

## Non-goals

- Self-service: people do not sign up for VPN access.
- Signing in to WireGuard itself with Zitadel. Zitadel guards the web
  page only. A profile file is the credential.
- More than two kinds of profile, per-person rules, or time limits.
- Site-to-site links, meshes, several servers per VPN.
- IPv6 inside the tunnel (first version is IPv4 only).
- Replacing or touching existing by-hand tunnels. On QualitechAl's server
  `wg0` (the backup tunnel to prod-vm, 10.66.0.0/24, port 51820) stays
  exactly as it is.

## Anti-goals (it fails if any of these happen, even if it "works")

- Postgres, Garage's admin API or any other internal service answers on
  the public IP.
- An internet-only profile reaches anything on the server or its Docker
  networks.
- The web page can be used by anyone without the Zitadel admin role.
- Profile private keys are kept on the server after the profile is shown.
- A VPN change leaves the org repo checkout on the server dirty (the
  platform's rule: the server never needs a commit).

## Approaches considered

1. **Own engine and own UI (chosen).** A small engine on the server owns
   the WireGuard interface, the profile list and the firewall rules. The
   CLI and a small web app both talk only to it. Everything we need is
   enforced in one place. Most to build.
2. **wg-easy owns the VPN.** A ready-made container with a good UI,
   running on the host network; the platform adds Zitadel in front, a CLI
   wrapper over its API and extra firewall rules. Less to build, but
   "internet-only" becomes our rules bolted onto its address ranges, its
   storage and upgrades are another project's, and the CLI wraps someone
   else's API. Rejected: the two hard requirements (Postgres only for full
   profiles; others internet-only) would be workarounds, not design.
3. **By hand on one server.** Fast, but nothing reusable, lost on rebuild,
   every profile a manual job. Rejected (may still be used as a stopgap
   before this ships).

Also decided in the conversation:

- **WireGuard runs on the host, not in a container.** The kernel already
  has it (Ubuntu 24.04); `wireguard-tools` is a small package that
  `install.sh` installs, like `age`, `sops` and `yq`. A container would
  need host networking and extra privileges anyway.
- **Profiles are server data, like Zitadel users, not config in git.**
  They live in a state file on the server that `quarantine backup`
  includes, so the CLI and the web page change them instantly, with no
  pull request. Only the VPN's own key and settings are in git.
- **Where the code lives:** the engine, CLI, systemd units and the catalog
  entry in `QuarantineAl/platform`; the web page in a new repo,
  `QuarantineAl/vpn-ui`, publishing a public image that core's catalog
  pins (the same way core pins `noooste/garage-ui`). Core builds no
  images.

## Design

### Turning it on

An environment opts in with `vpn: true` in its `manifest.yaml`, like
`runner: true` and `observability: true` today. Settings, in
`environments/<env>/settings.env` (defaults in `defaults.env`):

| Setting | Default | What |
|---|---|---|
| `VPN_PORT` | `51820` | WireGuard UDP port on the public IP. QualitechAl sets `51821`, because its `wg0` uses 51820. |
| `VPN_SUBNET` | `10.67.0.0/24` | Tunnel addresses. The server is the first address (`10.67.0.1`). |
| `VPN_DNS` | `1.1.1.1, 9.9.9.9` | DNS servers written into profiles. |
| `VPN_ENDPOINT` | `vpn.${DOMAIN}` | Host name written into profiles. |
| `VPN_SERVICES` | `postgres:5432 garage:3903` | Internal services full profiles reach, as `container:port`. Each answers on `10.67.0.1:<port>`. |

The UI is a separate catalog app, `vpn-ui` (subdomain `vpn`), added to the
manifest like any app. `vpn: true` without `vpn-ui` is a CLI-only VPN.
`vpn-ui` without `vpn: true` is refused by `quarantine check`.

`quarantine check` also refuses a `VPN_SUBNET` that overlaps any Docker
network or any other WireGuard interface on the host (it can check the
settings statically; the host check happens at start).

### Secrets and state

Everything the VPN keeps is server data, in `/opt/quarantine/vpn/` (root
only), and nothing is in git. Generating anything into `secrets.sops.yaml`
on the server would leave the checkout dirty and block the next deploy.

- **`server.key`:** the server's WireGuard private key, made by
  `quarantine vpn install`. A rebuilt server gets it back from the backup,
  together with the profiles, so existing profiles still connect.
- **`peers.json`:** the profile list. Each entry: name, kind (`full` or `internet-only`),
  public key, tunnel address, created at, created by. No private keys.
- **Audit log:** `/opt/quarantine/vpn/audit.log`, one JSON line per add or
  remove: when, what, by whom (CLI: `root@host`; web: the Zitadel email).
- `quarantine backup` includes `/opt/quarantine/vpn/` whenever the
  environment has `vpn: true`. That is a core change to the backup
  provisioner, not an extension hook.

### The engine

The engine is the `quarantine vpn` subcommands (bash, in `bin/` and
`lib/`), plus systemd units. No long-running daemon. **It only ever acts on
the host.** Deploys run `start` and `app deploy` inside the runner
containers (only `docker.sock` and `/opt/quarantine` mounted), so there
`wg`, `iptables` and `systemctl` would be the container's. When a `vpn`
command finds itself in a container (the existing `_in_container` check),
it re-runs itself on the host through a short-lived privileged helper
container (`--privileged --net=host --pid=host`, `nsenter` into the host),
the same pattern `_migrate_relink_via_docker` already uses.

- `quarantine vpn install` (once per server, by hand, as root on the
  host): installs `wireguard-tools` and `qrencode`, makes `server.key`,
  installs and enables the systemd units (the interface, the API socket,
  and a boot unit that runs `vpn up` after Docker is up). `install.sh`
  does the same on new servers. Core updates never install packages, so
  on an existing server this is a "do this by hand" step in the release
  notes.
- `quarantine vpn up`: writes `/etc/wireguard/wg-quarantine.conf` from the
  server key and `peers.json`, brings the interface up
  (`wg-quick@wg-quarantine`, enabled so it survives reboots), and applies
  the firewall rules. Idempotent. `quarantine start` calls it when the
  manifest has `vpn: true` (through the helper when in a container); if
  `vpn install` has not been run, `start` stops with that one command to
  run. With `vpn` turned off, `start` leaves a running
  VPN alone and says how to stop it (the same rule as observability).
- `quarantine vpn add <name> --full|--internet-only`: makes a key pair,
  assigns the next free address, adds the peer to `peers.json` and to the
  live interface (`wg set`, no restart: other connections stay up),
  appends to the audit log, and prints the profile once, as text and as a
  terminal QR code (`qrencode`). The private key is then gone.
- `quarantine vpn remove <name>`: removes it from `peers.json` and the
  live interface. Existing connections of that profile drop at once.
- `quarantine vpn list [--json]`: name, kind, address, created, last
  handshake, data in/out (from `wg show`).
- `quarantine vpn down`: takes the interface and its rules away; profiles
  stay in `peers.json`.

Names are unique, lowercase letters, digits and hyphens. Changes to
`peers.json` are serialized with a VPN-only lock that waits (a few
seconds, then a clear error), not the environment lock: that one fails at
once and is held for all of `start`, so a web-page add would fail during
any deploy, and `vpn up` inside `start` would trip over it.

### Firewall

Rules live in their own chains (`QUARANTINE-VPN-*`), created and removed
as a whole by `vpn up` / `vpn down`, so they never mix with Docker's or
ufw's rules.

- **Inbound:** UDP `VPN_PORT` accepted. On a host with ufw active, `vpn up`
  checks the port is allowed and, if not, stops with the exact
  `ufw allow` command to run. The platform does not change ufw itself.
- **Internet through the tunnel (both kinds):** forwarding from the VPN
  interface to the public interface, with masquerade.
- **Internal services (full only), through a gateway container.** Postgres
  and Garage's admin port sit on `internal: true` Docker networks, which
  Docker keeps unreachable from any other interface, and container
  addresses change when containers are recreated. So the VPN does not
  route to them. A platform container, `vpn-gateway` (a small TCP proxy,
  e.g. HAProxy), joins each internal network a `VPN_SERVICES` entry needs
  plus its own bridge network `quarantine-vpn` with a **fixed address**
  (the builder picks a subnet that cannot clash, checked like
  `VPN_SUBNET`). It forwards `<port>` to `<container>:<port>` by name, so
  container restarts don't matter. The host DNATs `10.67.0.1:<port>` from
  full peers to the gateway's fixed address. This needs one narrow rule
  in Docker's `DOCKER-USER` chain (accept from the VPN interface's full
  range to the gateway's address and ports only), added and removed by
  `vpn up`/`vpn down` with a comment marking it as the VPN's. It is the
  only place the VPN touches Docker's rules. The builder checks it on
  both of Docker's firewall backends (iptables and nftables).
- **Internet-only:** a peer's tunnel address is in a separate range
  (the upper half of `VPN_SUBNET`), and that range is dropped for every
  destination in private address space (10/8, 172.16/12, 192.168/16,
  100.64/10, link-local), which covers the tunnel address, the host's
  Docker networks and the gateway, before any accept rule. Of the host's
  public IP it may reach only ports 80 and 443 (the organization's own
  websites, `vpn.<domain>` included); every other port there is
  dropped. Full
  profiles get the lower half. The server, not the profile, decides the
  range: a device that edits its address is simply not routed.
- Nothing is published with Docker `ports:`; internal services stay off
  the public IP.

### The engine's door for the web page

A systemd socket unit, `quarantine-vpn-api.socket`, listens on a unix
socket, `/run/quarantine-vpn/api.sock` (mode 0660, a dedicated group).
Each connection starts `quarantine vpn api` once (inetd style,
`Accept=yes`): it reads one JSON request, runs the same functions as the
CLI, writes one JSON reply, and exits.

Requests: `list`, `add {name, kind, by}`, `remove {name, by}`, `status`.
The unit runs as root on the host, so the API always acts on the host,
never inside a container.
`add` returns the profile text once. `by` is the email of the signed-in
person, written to the audit log. The socket is the only way in: anything
that can open it is trusted, so only the `vpn-ui` container mounts it.

### The web page (`QuarantineAl/vpn-ui`)

- A small web app built with `@quarantineal/ui`, server-rendered, talking
  to the engine only through the mounted socket. No database of its own.
- Catalog entry `vpn-ui` in core: subdomain `vpn`, `needs_oidc: true`,
  role `vpn-ui:admin`, role required to sign in. Sign-in through an
  oauth2-proxy sidecar, as Uptime Kuma does; the app reads the email from
  the proxy's headers for the audit log.
- Pages:
  - **Profiles:** name, kind, created (and by whom), last seen, data in/out.
  - **New profile:** name and kind (internet-only selected by default).
    After saving, shows the profile once: QR code, the text, and a
    download of `<name>.conf`, with a clear "this is the only time" note.
  - **Revoke:** with a confirm step naming the profile.
- Public image `ghcr.io/quarantineal/vpn-ui:<version>` (amd64 and arm64),
  released from that repo. Core's catalog pins the version.

### DNS

`vpn.<domain>` is the WireGuard endpoint and the web page at once: one
name, the server's IP. On a domain with a wildcard record it already
exists. The UI's certificate comes from the usual wildcard.

## Rollout

1. Core: engine, CLI, units, firewall, backup inclusion, `vpn-ui` catalog
   entry, docs, tests. Released as **v1.12.0**.
2. `QuarantineAl/vpn-ui`: the app and its image, first release.
3. QualitechAl: on the server, once, `quarantine vpn install` as root
   (the by-hand step). Then a pin bump to v1.12.0 (QualitechAl/platform is moving to 1.11.0,
   with a Wishora Zitadel org), `vpn: true`, `vpn-ui` in the
   manifest, `VPN_PORT=51821`, and `ufw allow 51821/udp`. Then the
   operator's own full profile, and a check that Postgres answers on
   `10.67.0.1:5432` from the laptop and not on the public IP.

## Testing (what must be shown)

- Unit tests in `tests/` with `wg`, `iptables` and `qrencode` faked:
  add/remove/list against `peers.json`, address allocation per kind,
  name rules, the API request/reply, config file rendering, idempotent
  `vpn up`.
- `quarantine check` tests: `vpn-ui` without `vpn: true`, overlapping
  subnets.
- In-container behaviour: a `vpn` command run in a container goes through
  the host helper (faked in tests) and never calls `wg`/`iptables`
  locally.
- A real test on a disposable server before release: a full profile
  reaches Postgres on the VPN address; an internet-only profile can't
  (Postgres, Garage, the host's own ports, another Docker container),
  even after editing its own address, but does open the org's websites on
  the public IP (80/443); both browse the internet; the public IP still
  refuses Postgres; a deploy through the GitHub runner (in its container)
  leaves the VPN working; Postgres stays reachable after it is recreated; a reboot keeps the VPN; a backup
  restore brings the profiles back.

## Calls made after the builder check

A fresh reader planned from the first draft and found five places where
it did not fit how the platform works. Settled by the author, not asked
of the operator:

1. **Host vs container:** the engine only acts on the host; from a runner
   container it goes through a privileged helper container, like
   `_migrate_relink_via_docker`. Packages and units come from a one-time
   `quarantine vpn install` (and `install.sh` on new servers).
2. **Server key:** server data in `/opt/quarantine/vpn/`, backed up, not
   in `secrets.sops.yaml`, so nothing on the server ever needs a commit.
3. **Reaching internal networks:** a `vpn-gateway` proxy container on
   those networks with a fixed address, plus one narrow `DOCKER-USER`
   rule, instead of routing to container addresses.
4. **Internet-only and the org's own websites:** allowed on 80/443 of the
   public IP; everything else on the server stays blocked.
5. **Locking:** a separate, waiting VPN lock, not the environment lock.

## Left to the builder

- Exact file layout in `lib/`, the JSON shapes of the API, and the CLI's
  wording.
- How the UI is structured inside, its look within `@quarantineal/ui`.
- How `quarantine status` shows the VPN.
- Whether `qrencode` is installed by `install.sh` or the QR is drawn
  another way.
