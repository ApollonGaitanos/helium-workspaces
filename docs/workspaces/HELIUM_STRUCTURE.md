# How Helium is built (study notes for the workspaces fork)

Studied at: this repo `033c8ac` (Chromium **159.0.8154.58**, Helium revision 1),
`imputnet/helium-linux` `main` (Dec 2026), and the matching Chromium tag
read from the public GitHub mirror.

## 1. The repositories

| Repo | Role |
|---|---|
| `imputnet/helium` (this repo, "helium-chromium") | Everything platform-independent: the patch series, Helium-authored source files, resources, translations, the build/patch tooling. |
| `imputnet/helium-linux` | Linux packaging and the Linux build/dev scripts. Has this repo as the `helium-chromium` git submodule. Adds `flags.linux.gn` and an extra `downloads.ini` (the Linux toolchain/prebuilts tarball). |
| `helium-macos`, `helium-windows` | Same role for the other platforms. |
| `imputnet/chromium-tarballs` | Produces the pre-pruned Chromium source tarballs (`tarballs.imput.net`) that builds start from. |
| `helium-onboarding`, `uBlock`, `helium-nonfree-assets` | Prebuilt components pulled in through `deps.ini`. |

## 2. Layout of this repo

```
chromium_version.txt   upstream Chromium version the series targets (159.0.8154.58)
version.txt / revision.txt   Helium's own version parts
downloads.ini          the prepared Chromium source tarball
deps.ini               onboarding page, uBlock, search-engine assets
flags.gn               GN args shared by every platform
pruning.list           binaries removed from the source tree before building
domain_substitution.list / domain_regex.list
                       ungoogled-chromium style domain scrubbing (applied after patches)
patches/series         the ordered quilt series (435 patches)
patches/<vendor>/      patches grouped by origin: ungoogled-chromium, inox-patchset,
                       iridium-browser, bromite, debian, brave, upstream-fixes, helium/
patches/helium/{core,ui,settings,linux,macos,windows}/   Helium's own patches (331)
chromium/              NEW files Helium adds, at their Chromium source path
                       (e.g. chromium/chrome/browser/ui/tabs/helium_pins_service.cc).
                       Since Dec 2026 (#3081) new files no longer live inside patches.
resources/             branding/icons copied over Chromium's
i18n/                  translations, applied by utils/i18n_apply.py
utils/                 the pipeline: downloads.py, prune_binaries.py, patches.py,
                       mount.py, domain_substitution.py, name_substitution.py, ...
devutils/              maintainer tools: validate_patches.py, update_lists.py,
                       resolve_patch_conflicts.py, set_quilt_vars.sh, import_brave.py
```

Rules from `CONTRIBUTING.md` that matter for us:

* Changes to existing Chromium files are quilt patches; **new files go in
  `chromium/`**, and patches must not touch files under `chromium/`.
* Every patch applies on every platform; platform code is gated in GN/C++.
* Commit titles are scope-first (`helium/ui/workspaces: ...`), at most 65 chars.
* Upstream Helium bans AI-written issues/PRs. That doesn't affect a private
  fork, but it matters if you ever want to upstream this.

## 3. The build pipeline (Linux)

`helium-linux/scripts/build.sh` → functions in `scripts/shared.sh`:

1. **fetch_sources**: `utils/downloads.py` gets
   `chromium-<ver>-base.tar.zst` (main `downloads.ini`) and
   `chromium-<ver>-linux-x64.tar.zst` (Linux `downloads.ini`) from
   `tarballs.imput.net`, verifies hashes published on the
   `chromium-tarballs` GitHub releases, and unpacks into `build/src`. Then
   `deps.ini` (onboarding, uBlock, search assets). `-c` clones Chromium
   instead (`utils/clone.py`), for versions without a tarball yet.
2. **apply_patches**: `prune_binaries.py` removes the binaries listed in
   `pruning.list`, then `utils/patches.py apply` runs the whole series in
   order. Before the first patch it copies `chromium/` into the tree
   (`utils/mount.py`, since #3081).
3. **apply_domsub**: domain substitution over the files in
   `domain_substitution.list`.
4. **helium_substitution**: `name_substitution.py` rebrands "Chromium" to "Helium".
5. Translations, version stamping (`helium_version.py`), resources.
6. **write_gn_args**: `flags.gn` + `flags.linux.gn` (+ `target_cpu`, PGO,
   ccache/sccache/remote exec) → `out/Default/args.gn`.
7. **gn gen**, then `autoninja` (siso) builds `chrome chromedriver`.
8. `scripts/package.sh` makes the tar.xz and AppImage (`MAKE_DEB=1` for .deb).

`scripts/docker-build.sh` runs all of this inside a Debian trixie image
(`docker/build.Dockerfile`), so the host distro doesn't matter.

**Development loop** (`source scripts/dev.sh`, which defines the `he` command):
`he setup` unpacks, prunes, mounts `chromium/` as **symlinks**, then
`quilt push -a`, and switches `is_official_build` → `is_component_build`
for fast links. After that you edit the tree, `quilt refresh` the patch
you're on, `he add <path>` for new files, `he build`, `he run`. `he wt`
makes reflinked worktrees for parallel branches.

## 4. How Helium moves to a new Chromium version

From the history (e.g. `merge: update to chromium 159.0.8154.58 (#3110)`):

1. ungoogled-chromium updates first; Helium merges that (`merge: update
   ungoogled-chromium to <ver>`), which bumps `chromium_version.txt`, the
   u-c patches, `pruning.list` and `domain_substitution.list`.
2. `patches: refresh for chromium <ver>`: unpack the new tarball,
   `quilt push` patch by patch, fix rejects, `quilt refresh`.
   `devutils/resolve_patch_conflicts.py` auto-resolves trivial git
   conflicts inside patch files after a merge; `validate_patches.py`
   checks that the whole series applies.
3. Follow-ups: flags exclusions, files in `chromium/` that broke against
   new APIs.
4. CI (`.github/workflows/ci.yml`) re-validates that the patches apply
   and regenerates and diffs the pruning/domsub lists.

### What this means for our fork

We have **two upstreams**: Chromium (which reaches us through Helium) and
Helium itself. To keep both merges cheap:

* Our patches live in **`patches/helium-workspaces/`** and are listed as
  **one block at the end of `patches/series`**. A Helium merge then
  conflicts in `series` at most, and only in a trivial way.
* Our new files live in our own directories under `chromium/`
  (`.../helium_workspaces/`), so they never conflict with Helium's.
* We don't edit Helium-owned files in `chromium/`. If we ever must,
  `CHANGES.md` lists the edit with the reason.
* After each upstream merge: `validate_patches.py`, then
  `quilt push` / `refresh` on our block only.

## 5. Build requirements

These are estimates for an x86-64 Linux build of Chromium 159 at Helium's
flags (`symbol_level=1`, `blink_symbol_level=0`, no debug).

| | Minimum | Comfortable |
|---|---|---|
| Free disk | ~100 GB (download cache + unpacked source + one `out/`) | 150–200 GB (ccache, a second worktree) |
| RAM | 16 GB (lower `-j`, add swap; the final link is the peak) | 32–64 GB |
| CPU | 8 threads | 16–32+ threads |
| First full build | ~6–10 h at 8 threads, ~3–4 h at 16, ~1.5–2 h at 32+ | |
| Incremental (component build, one C++ file + its deps) | a few minutes | |

Notes:
* Official (`is_official_build=true`) builds use ThinLTO and take longer
  and more RAM than the component dev build (`he setup` switches to
  `is_component_build`). For phase 0 I suggest the **dev/component
  build**. Release-style packaging can come later.
* SSD/NVMe matters a lot. btrfs or another filesystem with reflinks makes
  `he wt` cheap.
* Network: `tarballs.imput.net`, `github.com`/`objects.githubusercontent.com`
  (hashes, deps), Debian mirrors (Docker image).

### Why not this cloud session

This session's container has 4 vCPUs, 15 GB RAM and ~60 GB free disk. Its
network policy blocks `tarballs.imput.net`, and it is reclaimed after
inactivity. A first build would take more than a day here and doesn't fit
on the disk. The build has to run on your Linux machine (or a larger build
host). `workspaces-dev/bootstrap-linux.sh` prepares that and stops before
compiling.
