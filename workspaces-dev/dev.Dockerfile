# Dev-loop image for the workspaces fork: helium-linux's build image plus the
# tools scripts/dev.sh needs that the build image lacks (quilt for `he setup`
# and patch editing, btrfs-progs so `he setup` / `he wt` can use subvolumes).
# Built by workspaces-dev/docker-dev.sh --build-image.
FROM chromium-builder:trixie-slim

USER root
RUN apt-get -y update && \
    apt-get -y install --no-install-recommends quilt btrfs-progs && \
    rm -rf /var/lib/apt/lists/*

USER builder
