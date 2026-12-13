---
title: VPN
description: Turn on the WireGuard VPN for an environment, make profiles for devices, and bring it back after a restore.
sidebar:
  order: 16
---

`quarantine vpn` runs a WireGuard VPN on the server. A device that connects
can reach some internal services (the shared Postgres, Garage's admin API)
that are otherwise closed, and can send its internet traffic out through the
server.

It is off unless the environment asks for it.

## What a profile can reach

Each device gets a profile (a small WireGuard config). There are two kinds:

| Kind | Reaches |
|---|---|
| `full` | The internet, the internal services (on `10.67.0.1:<port>`, for example `10.67.0.1:5432` for Postgres), and the organization's websites |
| `internet-only` | The internet and the organization's websites (ports 80 and 443 of the server's public IP) |

The website ports follow `TRAEFIK_HTTP_PORT` and `TRAEFIK_HTTPS_PORT` if you changed them.

Nothing on the server itself is reachable over the VPN, SSH included. The
server decides what a profile may do, so editing the profile file on a
device does not widen it.

No profile reaches the network the server sits on, or any other private
network (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10`):
on a server at home, your home network stays closed. A `full` profile gets
only the internal services listed in `VPN_SERVICES`.

The VPN needs Docker's default `iptables` firewall backend. With
`"firewall-backend": "nftables"` in `/etc/docker/daemon.json`, Docker's own
rules block `full` profiles from the internal services. Nothing is exposed,
but `10.67.0.1:<port>` stops answering.

## Turn it on

1. Set `vpn: true` in `environments/<env>/manifest.yaml`. If the
   environment has its own `compose.yaml`, also uncomment its
   `infra/vpn/vpn-gateway/compose.yaml` line; `quarantine check` and
   `start` refuse until it is there. Without a `compose.yaml`, `start`
   adds the gateway itself.
2. If you want to change a setting, put it in `environments/<env>/settings.env`:

   | Setting | Default | What |
   |---|---|---|
   | `VPN_PORT` | `51820` | UDP port WireGuard listens on. A server that already has another WireGuard on 51820 must pick another port. |
   | `VPN_SUBNET` | `10.67.0.0/24` | Private /24 for the VPN. The server is the first address. To change it later, see [Change the subnet](#change-the-subnet). |
   | `VPN_DNS` | `1.1.1.1,9.9.9.9` | DNS servers written into profiles. |
   | `VPN_ENDPOINT` | `vpn.<domain>` | Name or IP devices connect to. |
   | `VPN_SERVICES` | `postgres:5432@quarantine-db,garage:3903@quarantine-garage-admin` | What `full` profiles can reach, as `container:port@network`, comma separated. |
   | `VPN_GATEWAY_SUBNET` | `10.67.255.0/29` | Private network between the VPN and its gateway container. It must not overlap `VPN_SUBNET` or another Docker network. |
   | `VPN_GATEWAY_IP` | `10.67.255.2` | The gateway container's address in that network (not the first address: Docker uses it). |

3. Make `vpn.<domain>` point at the server (a DNS record that is not
   proxied), or set `VPN_ENDPOINT` to the server's IP.
4. Run the one-time setup by hand, as root on the server:

   ```bash title="On the server, as root"
   quarantine vpn install
   ```

   It installs `wireguard-tools` and `qrencode`, makes the server's
   WireGuard key, and installs the systemd units. It is safe to run again:
   an existing key is kept.

5. If `ufw` is on, open the port:

   ```bash title="On the server, as root"
   ufw allow 51820/udp
   ```

   Use your `VPN_PORT` if you changed it.

6. Run `quarantine start` (or let your deploy do it). With `vpn: true`,
   `start` refuses to run until step 4 is done, and brings the VPN up.

A VPN that is running is never stopped by `start`, even if you later remove
`vpn: true`. Stop it with `quarantine vpn down`.

The other way round, while `vpn: true` is set, the next `quarantine start`
(or deploy) brings a VPN you stopped with `vpn down` back up. To keep it
off, set `vpn: false` first.

## Make a profile

```bash
quarantine vpn add laptop --full
quarantine vpn add guest --internet-only
```

The profile is printed once (with a QR code when run in a terminal, for
phones). The server does not keep the device's private key, so it cannot
show the profile again: if it is lost, remove it and make a new one.

To save it as a file instead, redirect it; the note about it being shown
once goes to the terminal, not the file:

```bash
quarantine vpn add laptop --full > laptop.conf
```

```bash
quarantine vpn list
quarantine vpn remove guest
```

`list` shows each profile's kind, address, created date, when it last
connected and how much traffic it has moved. Add `--json` for scripts.

## Start and stop

```bash
quarantine vpn up
quarantine vpn down
```

`up` is what `start` runs. After a reboot the VPN comes back by itself, but
only on a server where `vpn up` has worked: it turns the boot unit on, and
`vpn down` turns it off. `down` also stops the gateway container. With
`vpn: true` still set, the next `start` brings both back.

## The web page

To manage profiles in a browser, add the `vpn-ui` app to the same manifest
(it needs `vpn: true`), then give people the role:

```bash
quarantine app add vpn-ui
quarantine start
quarantine user grant ada@qualisoft.example vpn-ui vpn-ui:admin
```

The page is at `https://vpn.<domain>`, behind sign-in. Only people with
the `vpn-ui:admin` role get in. On it you can see whether the VPN is on and
who is connected, make a profile (shown once, as a QR code and a file) and
revoke one. It follows the browser's light or dark setting.

Without `--version`, `app add` takes the vpn-ui version this core release
was tested with. The image is public at `ghcr.io/quarantineal/vpn-ui`, so
the server needs no GitHub login to pull it. To take a newer one, see the
[vpn-ui releases](https://github.com/QuarantineAl/vpn-ui/releases) and run
`quarantine app add vpn-ui --version <version>`, then `quarantine start`.

## Change the subnet

Profiles carry addresses from the old subnet, so they all have to go.
`remove` does not depend on the subnet setting, but do it first, while the
VPN is still up, so each device is dropped at once:

```bash
quarantine vpn remove laptop
quarantine vpn remove guest
quarantine vpn down
```

Then change `VPN_SUBNET` in `settings.env`, run `quarantine start`, and make
new profiles with `quarantine vpn add`.

## Backups and restore

With `vpn: true`, `quarantine backup` also saves the VPN folder,
`/opt/quarantine/vpn`, which holds the server key and the profile list
(public keys only). See [Backups and restore](backups.md).

On a rebuilt server, put the VPN back **before the first
`quarantine start`**: with `vpn: true`, `start` refuses to run until the
VPN is installed, and a fresh install would make a new server key, which
no old profile knows. The order, all as root on the server:

1. Install the platform, run `quarantine init`, and connect the backup
   repository with `quarantine backup init` (steps 1 and 2 of
   [A whole VM](backups.md#a-whole-vm)).
2. Get the folder out of the backup and put it in place:

   ```bash title="On the server, as root"
   quarantine backup restore latest /root/restore
   mkdir -p /opt/quarantine/vpn
   cp -a /root/restore/host/vpn/. /opt/quarantine/vpn/
   chown -R root:root /opt/quarantine/vpn
   chmod 700 /opt/quarantine/vpn
   ```

3. Run `quarantine vpn install`. It keeps the restored key.
4. If `ufw` is on, open the port: `ufw allow 51820/udp` (or your `VPN_PORT`).
5. Go on with the rest of [A whole VM](backups.md#a-whole-vm) (Postgres
   first, then `quarantine start`). The same `/root/restore` holds the
   Postgres dump. `start` brings the VPN up.
6. Delete the restore folder when you are done:

   ```bash title="On the server, as root"
   rm -rf /root/restore
   ```

   This matters: `/root/restore` holds the server's private key.

Old profiles connect again, with no need to send new ones, once
`vpn.<domain>` (or `VPN_ENDPOINT`) points at the new server.
