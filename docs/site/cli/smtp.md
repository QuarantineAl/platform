---
title: quarantine smtp
description: Test the mail server that invitations and password emails go through, and where its settings are.
sidebar:
  order: 8.5
---

```text
quarantine smtp test <email>
```

Sends a test message to `<email>` through Zitadel's mail server. When the mail
server refuses it, the command fails and says at which step: reaching it, the
name and password, the sender, or the message.

## Set the mail server

On a new server, use the panel: **Email** on the first page. It tries the mail
server with a real message before it saves anything.

By hand, put the address and the sender in `environments/<env>/settings.env`:

```bash title="environments/prod/settings.env"
ZITADEL_SMTP_HOST=smtp.example.com
ZITADEL_SMTP_PORT=587
ZITADEL_SMTP_USER=mailer
ZITADEL_SMTP_FROM=noreply@qualisoft.example
ZITADEL_SMTP_NAME=QualiSoft
```

The password goes into `secrets.sops.yaml` as `core.smtp.password`; see
[Change secrets](../guides/secrets.md). The next deploy sets both in Zitadel. The
connection is always encrypted, so use the port your provider names for TLS or
STARTTLS, mostly 465 or 587.

Without `ZITADEL_SMTP_HOST`, the platform leaves Zitadel's mail server alone. So
one that you added in the Zitadel Console stays as it is.
