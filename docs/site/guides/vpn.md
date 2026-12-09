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

## Turn it on

1. Set `vpn: true` in `environments/<env>/manifest.yaml`.
2. If you want to change a setting, put it in `environments/<env>/settings.env`:

   | Setting | Default | What |
   |---|---|---|
   | `VPN_PORT` | `51820` | UDP port WireGuard listens on. A server that already has another WireGuard on 51820 must pick another port. |
   | `VPN_SUBNET` | `10.67.0.0/24` | Private /24 for the VPN. The server is the first address. To change it later, see [Change the subnet](#change-the-subnet). |
   | `VPN_DNS` | `1.1.1.1,9.9.9.9` | DNS servers written into profiles. |
   | `VPN_ENDPOINT` | `vpn.<domain>` | Name or IP devices connect to. |
   | `VPN_SERVICES` | `postgres:5432@quarantine-db,garage:3903@quarantine-garage-admin` | What `full` profiles can reach, as `container:port@network`, comma separated. |
   | `VPN_GATEWAY_SUBNET` | `172.31.67.0/29` | Private network between the VPN and its gateway container. |
   | `VPN_GATEWAY_IP` | `172.31.67.2` | The gateway container's address in that network. |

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

## Make a profile

```bash
quarantine vpn add laptop --full
quarantine vpn add guest --internet-only
```

The profile is printed once (with a QR code when run in a terminal, for
phones). The server does not keep the device's private key, so it cannot
show the profile again: if it is lost, remove it and make a new one.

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
`vpn down` turns it off.

## The web page

To manage profiles in a browser, add the `vpn-ui` app to the same manifest
(it needs `vpn: true`), then give people the role:

```bash
quarantine app add vpn-ui
quarantine start
quarantine user grant ada@qualisoft.example vpn-ui vpn-ui:admin
```

The page is at `https://vpn.<domain>`, behind sign-in. Only people with
the `vpn-ui:admin` role get in.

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

To bring the VPN back on a new server, after the platform is running there:

1. Get the folder out of the backup and put it in place (see
   [Restore](backups.md#restore)):

   ```bash title="On the server, as root"
   quarantine backup restore latest /root/restore
   mkdir -p /opt/quarantine/vpn
   cp -a /root/restore/host/vpn/. /opt/quarantine/vpn/
   chown -R root:root /opt/quarantine/vpn
   chmod 700 /opt/quarantine/vpn
   rm -rf /root/restore
   ```

   The last line matters: `/root/restore` holds the server's private key.

2. Run `quarantine vpn install` as root. It keeps the restored key.
3. Run `quarantine vpn up`.

Old profiles connect again, with no need to send new ones, once
`vpn.<domain>` (or `VPN_ENDPOINT`) points at the new server.
