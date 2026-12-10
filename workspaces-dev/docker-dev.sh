#!/usr/bin/env bash
# Copyright 2026 The Helium Authors
# You can use, redistribute, and/or modify this source code under
# the terms of the GPL-3.0 license that can be found in the LICENSE file.
#
# Runs helium-linux's dev loop (scripts/dev.sh, the `he` command) inside a
# Debian build container, for hosts that aren't Debian (e.g. Fedora).
#
#   workspaces-dev/docker-dev.sh [--dir HELIUM_LINUX_DIR] --build-image
#   workspaces-dev/docker-dev.sh [--dir HELIUM_LINUX_DIR]            # interactive shell, `he` loaded
#   workspaces-dev/docker-dev.sh [--dir HELIUM_LINUX_DIR] CMD ARGS... # e.g. he setup / build -k 0 -j 16
#
# Differences from helium-linux's scripts/docker-build.sh:
# * the dev (component) build, not the official ThinLTO build;
# * the checkout is mounted at the SAME absolute path as on the host, so the
#   symlinks `he mount` creates and quilt's .pc paths also work on the host;
# * SELinux labelling is disabled for the container (a plain -v mount is
#   unreadable under Fedora's enforcing policy), without relabelling host files;
# * a memory limit, so an out-of-memory compile is killed inside the
#   container instead of freezing the desktop;
# * a persistent sccache directory inside the build dir;
# * QUILTRC=- so Debian's /etc/quilt.quiltrc can't override the
#   QUILT_REFRESH_ARGS from devutils/set_quilt_vars.sh. dev.sh does this with
#   an alias, which bash ignores in non-interactive shells such as ours.
#
# Environment: HELIUM_DOCKER_MEMORY (default 26g), HELIUM_DOCKER_MEMORY_SWAP
# (default 34g), SCCACHE_CACHE_SIZE (default 50G).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dir="${HOME}/helium-build/helium-linux"
image="helium-dev:trixie"

if [ "${1:-}" = --dir ]; then
    dir="$(cd "$2" && pwd)"
    shift 2
fi

if [ "${1:-}" = --build-image ]; then
    docker image inspect chromium-builder:trixie-slim >/dev/null 2>&1 || {
        echo "chromium-builder:trixie-slim missing: run bootstrap-linux.sh --docker-image first" >&2
        exit 1
    }
    docker buildx build --load -t "$image" -f "$here/dev.Dockerfile" "$here"
    exit 0
fi

[ -f "$dir/scripts/dev.sh" ] || { echo "$dir is not a helium-linux checkout" >&2; exit 1; }

tty_args=()
[ -t 0 ] && [ -t 1 ] && tty_args=(-t)

run=(docker run --rm -i "${tty_args[@]}" --init
    -u "$(id -u):$(id -g)"
    --security-opt label=disable
    --memory "${HELIUM_DOCKER_MEMORY:-26g}"
    --memory-swap "${HELIUM_DOCKER_MEMORY_SWAP:-34g}"
    -e TERM -e SCCACHE_DIR="$dir/build/sccache"
    -e QUILTRC=-
    -e SCCACHE_CACHE_SIZE="${SCCACHE_CACHE_SIZE:-50G}"
    -v "$dir:$dir" -w "$dir"
    "$image")

if [ $# -eq 0 ]; then
    exec "${run[@]}" bash --init-file scripts/dev.sh -i
fi
# shellcheck disable=SC2016
exec "${run[@]}" bash -c '. scripts/dev.sh && "$@"' bash "$@"
