---
title: quarantine component
description: Stop SigNoz or the VPN after turning it off in the manifest.
sidebar:
  order: 19
---

`quarantine start` never stops SigNoz or the VPN, even when the manifest says
`false`, so a deploy can't end them by accident. This command is the second
step. [The panel](../guides/panel.md#change-components) runs it by itself.

```bash title="On the server"
quarantine component stop signoz
quarantine component stop vpn
```

Change the manifest first (`observability: false` or `vpn: false`) and deploy.
While it still says `true`, the command refuses.

| Command | Stops | Keeps |
|---|---|---|
| `component stop signoz` | SigNoz and its collectors | logs, traces, dashboards and alert rules |
| `component stop vpn` | the VPN, like [`quarantine vpn down`](vpn.md) | the server's key and all profiles |

To turn one on again, set the line back to `true` and deploy.
