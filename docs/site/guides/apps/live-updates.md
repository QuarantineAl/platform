---
title: Live updates (SSE)
description: Push changes to open pages and apps with Server-Sent Events through Traefik - labels, heartbeats, Last-Event-ID, shutting down cleanly, and what was measured.
sidebar:
  order: 5
---

An app that wants an open page (or an open phone app) to learn about a change
right away, instead of polling every few seconds, can keep one HTTP response
open and write a line to it whenever something changes. That is
[Server-Sent Events](https://html.spec.whatwg.org/multipage/server-sent-events.html)
(SSE). The examples use the example app `billing`.

## Why SSE and not WebSockets

The server only has to say "something changed"; the page then fetches what
changed with a normal request. SSE does that over plain HTTP:

- It goes through Traefik like any other request: same router, same
  certificate, same ForwardAuth, nothing to configure for an upgrade.
- The browser's `EventSource` reconnects by itself and sends the last event id
  it saw, so the server can send what was missed.
- It works over HTTP/2, where many streams share one connection.

WebSockets give a two-way channel this doesn't need, and need their own
handling for reconnects, authentication and proxies.

## Labels

A stream needs no special Traefik labels: the app's normal router serves it.
Keep two things off the stream's route:

- a `compress` middleware, which may hold back small writes to compress them
  together;
- a `retry` middleware: a stream is not a request to repeat.

```yaml title="apps/first-party/billing/compose.yaml (labels)"
- traefik.http.routers.${SUBDOMAIN:-billing}.rule=Host(`${SUBDOMAIN:-billing}.${DOMAIN}`)
- traefik.http.routers.${SUBDOMAIN:-billing}.entrypoints=websecure
- traefik.http.routers.${SUBDOMAIN:-billing}.tls=true
- traefik.http.services.${SUBDOMAIN:-billing}.loadbalancer.server.port=8080
```

## The server side

Answer with these headers and write each event as soon as it happens (flush
it; don't let a framework buffer the response):

```http
HTTP/1.1 200 OK
Content-Type: text/event-stream
Cache-Control: no-cache
```

```text title="What the stream carries"
retry: 5000

id: 1042
event: count
data: {"unread":3}

: heartbeat

id: 1043
event: new
data: {"id":"n_81"}
```

- **Signals, not content.** Send "your count changed" or "new item `<id>`",
  and let the page fetch the item with a normal request. A lost signal then
  costs nothing: the next fetch catches up.
- **`id:` on every event.** After a reconnect, the browser sends it back as
  the `Last-Event-ID` header; send what came after it, or just "refetch" if
  that is too old.
- **`retry:`** tells the browser how long to wait before reconnecting
  (milliseconds).
- **A heartbeat every 25 seconds**, a comment line (`: heartbeat`). Traefik
  does not need it (see [What was measured](#what-was-measured)), but networks
  between the server and the person (phone networks, office proxies) close
  connections that look idle, and a write that fails is how the server finds
  out a client is gone.
- **Count open streams** per container. Each one holds a connection in
  Traefik and in the app for as long as the page is open.

## Shutting down

A deploy stops the old container. On `SIGTERM`, stop accepting new streams,
end the open ones (a short `retry:` first, so clients come back quickly to the
new container), then exit. Give the container time for that:

```yaml title="apps/first-party/billing/compose.yaml"
    stop_grace_period: 30s
```

Without it Docker kills the container after 10 seconds, and every client
sees the stream break instead of end.

## Signing in

A stream is checked once, when it opens: oauth2-proxy or a ForwardAuth
middleware sees the request that starts it, not the events that follow. A
person who signs out keeps an open stream until it ends. Send only signals on
it (never the data itself), and close streams after a while (for example 30
minutes) so the reconnect checks the person again.

## The browser side

```js
const events = new EventSource('/api/live');      // same host: no CORS
events.addEventListener('count', e => setUnread(JSON.parse(e.data).unread));
events.addEventListener('new', () => refetchList());
// EventSource reconnects by itself. Poll as a fallback for what a lost
// signal or a long disconnection missed:
setInterval(refetchList, 60_000);
```

## What was measured

Traefik v3.8.3 (the version the core pins), with the `websecure` entrypoint
as the core configures it (TLS, no `respondingTimeouts` set, so Traefik's
defaults apply), in front of a small SSE server. Measured on 2026-12-26 on a
local machine, not on a server.

| Stream | Held for | Cut by Traefik? | Delay, server write to client read |
|---|---|---|---|
| One event per second, HTTP/1.1 | 60 s | No | median 2 ms, max 99 ms |
| One event every 25 s, HTTP/1.1 | 10 min 10 s | No | median 6 ms, max 497 ms (machine under load) |
| One event every 25 s, HTTP/2 (curl `--http2`) | 10 min 10 s | No | all 25 events arrived |
| One event, then nothing at all | 10 min 10 s | No | |

So Traefik's defaults neither buffer a stream nor cut it, even when it is
silent for 10 minutes; the core sets no timeout for it. Each stream ended
only when the client closed it. Measure again when Traefik moves to a new
minor version.
