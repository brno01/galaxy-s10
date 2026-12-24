#!/usr/bin/env bash
# The package the owner installs: what is in it, and the sha256 the README tells the owner to check.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
failed=0
ko() { failed=1; echo "  FAIL: $1" >&2; }
bash "$here/../pack.sh" "$T/one.tar.gz" >/dev/null || ko "pack"
sleep 1
bash "$here/../pack.sh" "$T/two.tar.gz" >/dev/null || ko "pack again"
cmp -s "$T/one.tar.gz" "$T/two.tar.gz" || ko "not reproducible"
list=$(tar -tzf "$T/one.tar.gz")
for f in anvil/adb/install.sh anvil/adb/anvil-s10-gate anvil/adb/container/setup.sh anvil/adb/container/anvil-s10-adb-proxy \
  anvil/adb/dotfiles-step50-host-access.patch atheron/s10-trabalho-adb; do
  grep -qx "$f" <<<"$list" || ko "missing $f"
done
grep -qE 'tests/|README|__pycache__|\.pyc' <<<"$list" && ko "package carries tests, README or caches"
sum=$(sha256sum "$T/one.tar.gz" | cut -d' ' -f1)
grep -qF "$sum" "$here/../README.md" || ko "README sha256 is stale: $sum"
[ "$failed" = 0 ] && echo "package ok"
exit "$failed"
