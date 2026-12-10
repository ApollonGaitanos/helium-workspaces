# Workspaces fork: changes against upstream Helium

Every change this fork makes to upstream Helium, and why. See `DESIGN.md`
for the overall design.

## Conventions

* Our Chromium patches live in `patches/helium-workspaces/` and form one
  contiguous block at the **end** of `patches/series`.
* New source files live under our own directories in `chromium/`. They
  are listed here, but they never conflict on a merge.
* Edits to Helium-owned files (anything in `chromium/` or `patches/` that
  isn't ours) are listed under "Upstream-file edits". Those are the expected
  merge-conflict points.

## Patches

_None yet. Phase 0 (unmodified build) has not run, and the design is
waiting for approval._

| Patch | Phase | Touches | Why |
|---|---|---|---|

## New files

| Path | Phase | Purpose |
|---|---|---|
| `DESIGN.md`, `CHANGES.md`, `docs/workspaces/` | 0 | Design and study notes |
| `workspaces-dev/bootstrap-linux.sh` | 0 | Prepares a build checkout on a Linux host (never starts a build) |
| `workspaces-dev/docker-dev.sh`, `workspaces-dev/dev.Dockerfile` | 0 | Runs the `he` dev loop (component build) inside helium-linux's Debian image on non-Debian hosts. Adds quilt, mounts the checkout at its host path, disables SELinux labelling for the container (`scripts/docker-build.sh` can't read its mount under Fedora's enforcing policy), and sets a memory limit |

## Upstream-file edits

_None._
