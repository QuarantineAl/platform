# Changelog

What changed in each release of the platform core. Read the "Do this by
hand" part of every release between your version and the one you take; see
[Take a platform update](docs/site/guides/organizations/upgrade.md).
Maintainers: [docs/releasing.md](docs/releasing.md).

## 1.0.1

### Changed

Nothing.

### Fixed

- The tests now fail when `VERSION` and the newest entry in this file
  disagree, so a release cannot ship with one of them forgotten.

### Do this by hand

Nothing.

## 1.0.0

The first public release.

### Changed

- The platform core is public. It holds the `quarantine` CLI, the shared
  services (Traefik, Postgres, Zitadel, optional observability and GitHub
  Actions runners), the shared apps in `catalog.yaml`, and the template for
  a new environment.
- An organization runs it from its own private repository, created from
  this release. Its environments, its apps (`catalog.org.yaml`,
  `apps/first-party/`), its settings (`settings.env`), its secrets and its
  own commands (`extensions/`) live there, and it takes later releases by
  merging their tags.

### Fixed

Nothing.

### Do this by hand

Nothing.
