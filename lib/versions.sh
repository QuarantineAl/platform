# shellcheck shell=bash
# shellcheck disable=SC2034  # read by the scripts that source this file
# lib/versions.sh — the pinned versions and SHA-256 checksums of the tools
# bin/quarantine needs, and the images backups run. Read by
# scripts/install-deps.sh, provisioners/backup.sh and provisioners/host.sh.
#
# install.sh keeps its own copy of the sops and yq lines: it runs through
# `curl | sudo bash` before the repo is cloned, so it has no file to read.
# tests/test_install_deps.sh fails when the two copies differ, so bump both.
#
# Checksums are from each project's published release checksums.

SOPS_VERSION="3.13.3"
SOPS_SHA256_AMD64="e5bec3346a873ae91d871550f3e698c1aad962aff462a080e40f25fde17fef6b"
SOPS_SHA256_ARM64="53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77"

YQ_VERSION="4.53.3"
YQ_SHA256_AMD64="fa52a4e758c63d38299163fbdd1edfb4c4963247918bf9c1c5d31d84789eded4"
YQ_SHA256_ARM64="578648e463a11c1b6db6010cbf41eafed6bee79466fcffa1bb446672cf7945ea"

# install.sh takes age from apt instead, so it has no age pin.
AGE_VERSION="1.3.1"
AGE_SHA256_AMD64="bdc69c09cbdd6cf8b1f333d372a1f58247b3a33146406333e30c0f26e8f51377"
AGE_SHA256_ARM64="c6878a324421b69e3e20b00ba17c04bc5c6dab0030cfe55bf8f68fa8d9e9093a"

# Images the nightly backup runs with `docker run --rm` (provisioners/backup.sh).
# No container keeps them between runs, so `quarantine host prune` keeps
# them by name: a backup must not depend on the registry being up.
BACKUP_RESTIC_IMAGE="restic/restic:0.20.0"
BACKUP_SQLITE_IMAGE="python:3.13-alpine"
