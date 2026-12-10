#!/usr/bin/env bash
# Copyright 2026 The Helium Authors
# You can use, redistribute, and/or modify this source code under
# the terms of the GPL-3.0 license that can be found in the LICENSE file.
#
# Prepares a Linux build checkout of this fork. It does NOT compile anything.
#
#   workspaces-dev/bootstrap-linux.sh [--dir DIR] [--fork URL] [--branch NAME]
#                                     [--docker-image]
#
# Result: DIR/helium-linux, with DIR/helium-linux/helium-chromium being a clone
# of this fork (a real directory, because the Docker build only mounts
# helium-linux and a symlink would point outside the container).
#
# Then either
#   Dev loop, any distro:    workspaces-dev/docker-dev.sh --build-image, then
#                            workspaces-dev/docker-dev.sh --dir DIR/helium-linux he setup
#   Dev loop (Debian-based): cd DIR/helium-linux && source scripts/dev.sh && he setup && he build
#   Official build:          cd DIR/helium-linux && scripts/docker-build.sh
#                            (fails under SELinux enforcing: its -v mount has no label option)
set -euo pipefail

dir="${HOME}/helium-build"
fork="$(git -C "$(dirname "$0")/.." config --get remote.origin.url || true)"
branch="$(git -C "$(dirname "$0")/.." rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)"
linux_repo="https://github.com/imputnet/helium-linux.git"
docker_image=false

while [ $# -gt 0 ]; do
    case "$1" in
        --dir) dir="$2"; shift 2;;
        --fork) fork="$2"; shift 2;;
        --branch) branch="$2"; shift 2;;
        --docker-image) docker_image=true; shift;;
        -h|--help) sed -n 6,21p "$0"; exit 0;;
        *) echo "unknown argument: $1" >&2; exit 2;;
    esac
done

warn() { echo "WARNING: $*" >&2; }

echo "== Checking the host"
threads=$(nproc)
ram_gb=$(awk '/MemTotal/ {printf "%d", $2/1024/1024}' /proc/meminfo)
mkdir -p "$dir"
free_gb=$(df -BG --output=avail "$dir" | tail -1 | tr -dc 0-9)
echo "threads=$threads ram=${ram_gb}GB free_disk(${dir})=${free_gb}GB"
[ "$threads" -ge 8 ] || warn "fewer than 8 threads, so the first build will take many hours"
[ "$ram_gb" -ge 15 ] || warn "less than 16 GB RAM, so linking may fail without swap"
[ "$free_gb" -ge 100 ] || warn "less than 100 GB free in $dir"

for tool in git python3 curl zstd; do
    command -v "$tool" >/dev/null || warn "missing tool: $tool"
done
command -v quilt >/dev/null || warn "quilt not found (needed for the dev loop / editing patches)"
if command -v docker >/dev/null; then
    docker info >/dev/null 2>&1 || warn "docker is installed but not usable by this user"
    if [ "$(getenforce 2>/dev/null)" = Enforcing ]; then
        warn "SELinux is enforcing: use workspaces-dev/docker-dev.sh, not scripts/docker-build.sh"
    fi
else
    warn "docker not found (needed for scripts/docker-build.sh on non-Debian distros)"
fi

echo "== Network reachability (HEAD requests only)"
for url in https://tarballs.imput.net https://github.com https://objects.githubusercontent.com; do
    if curl -fsS -o /dev/null -I --max-time 15 "$url" 2>/dev/null || \
       curl -sS -o /dev/null --max-time 15 "$url" 2>/dev/null; then
        echo "ok   $url"
    else
        warn "cannot reach $url"
    fi
done

echo "== Preparing $dir/helium-linux"
if [ ! -d "$dir/helium-linux/.git" ]; then
    git clone "$linux_repo" "$dir/helium-linux"
fi

main="$dir/helium-linux/helium-chromium"
if [ -z "$fork" ]; then
    echo "no fork URL (pass --fork)" >&2
    exit 1
fi
if [ -d "$main/.git" ] || [ -f "$main/.git" ]; then
    echo "$main already exists, leaving it alone"
else
    # The submodule directory is empty until initialised; we use our fork instead.
    rmdir "$main" 2>/dev/null || true
    git clone --branch "$branch" "$fork" "$main"
fi
git -C "$main" log --oneline -1

if [ "$docker_image" = true ]; then
    echo "== Building the Docker build image (no compilation)"
    (cd "$dir/helium-linux/docker" && docker buildx build --load \
        -t chromium-builder:trixie-slim -f ./build.Dockerfile \
        --build-arg "UID=$(id -u)" --build-arg "GID=$(id -g)" .)
fi

cat <<EOF

Ready. Nothing has been compiled.
Chromium version: $(cat "$main/chromium_version.txt")

Next step (only once you decide to start the multi-hour build):
  Dev loop in Docker: workspaces-dev/docker-dev.sh --build-image
                      workspaces-dev/docker-dev.sh --dir $dir/helium-linux he setup
                      workspaces-dev/docker-dev.sh --dir $dir/helium-linux build -k 0 -j 16
  Dev loop (Debian):  cd $dir/helium-linux && source scripts/dev.sh && he setup && he build && he run
  Official build:     cd $dir/helium-linux && scripts/docker-build.sh
EOF
