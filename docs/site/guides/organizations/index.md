---
title: Running the platform for your organization
description: Where to start when your organization sets up the platform on its own servers, from its own private repository.
sidebar:
  order: 0
---

The platform's code is public, in
[QuarantineAl/platform](https://github.com/QuarantineAl/platform). Your
organization runs it from a private repository of its own, which names the
platform release it runs on and moves to a new release when you choose.
Your environments, apps, settings and encrypted secrets live there, and
your servers deploy from it.

| Guide | Read it when |
|---|---|
| [Use the platform for your organization](start.md) | You are setting up for the first time: one command, then a web page |
| [Set up by hand](by-hand.md) | You want to do or script each step yourself, or your servers already run |
| [Pin a platform release](pinned.md) | You want the details of how your repository pins a release, or a new platform release is out and you want it |
| [Take a platform update](upgrade.md) | Your repository is a copy of the platform (the fork layout), and a new release is out |
| [What is yours and what is the platform's](what-goes-where.md) | You want to know which files you may change, where settings and secrets go, or how to add your own commands |
| [Change a platform service](overrides.md) | A platform service needs another port, more memory, or should not run at all |
