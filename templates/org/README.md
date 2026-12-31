# Our platform

This repository describes our servers. The
[QuarantineAl platform](https://github.com/QuarantineAl/platform) runs them.

| | |
|---|---|
| `quarantine.yaml` | which release of the platform we use |
| `environments/<server>/` | what is on, on each server, and its passwords (encrypted) |
| `.github/workflows/` | deploys every merge, and lets the web panel make changes |

Keep this repository private. Most changes are easier in the web panel, at
`https://panel.<your domain>`.
