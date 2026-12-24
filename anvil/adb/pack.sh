#!/usr/bin/env bash
# Builds the package the owner pulls into the host with `incus file pull` (README). Reproducible: the same sources give
# the same sha256, so the README can state it. Usage: pack.sh [OUTPUT.tar.gz]
set -euo pipefail
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
out=${1:-$HOME/.cache/anvil-tmp/anvil-s10-adb.tar.gz}
mkdir -p "$(dirname "$out")"
tar -C "$repo" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner --mode='u+rwX,go+rX,go-w' --format=gnu -cf - \
  anvil/adb/anvil-s10-gate anvil/adb/container anvil/adb/dotfiles-step50-host-access.patch anvil/adb/install.sh \
  atheron/s10-trabalho-adb | gzip -n -9 >"$out"
sha256sum "$out"
