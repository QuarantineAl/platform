---
title: Running the platform for your organization
description: Where to start when your organization sets up the platform on its own servers, from its own private repository.
sidebar:
  order: 0
---

The platform's code is public, in
[QuarantineAl/platform](https://github.com/QuarantineAl/platform). Your
organization runs it from a private repository of its own, which started
from a platform release and takes new releases when you choose. Your
environments, apps, settings and encrypted secrets live there, and your
servers deploy from it.

| Guide | Read it when |
|---|---|
| [Use the platform for your organization](start.md) | You are setting up for the first time: repository, dev and prod servers, first app |
| [Take a platform update](upgrade.md) | A new platform release is out and you want it |
| [What is yours and what is the platform's](what-goes-where.md) | You want to know which files you may change, where settings and secrets go, or how to add your own commands |
| [Change a platform service](overrides.md) | A platform service needs another port, more memory, or should not run at all |
| [Pin a platform release](pinned.md) | You want your repository to hold only your own files, pinning one platform release instead of a copy of it |
