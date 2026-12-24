#!/usr/bin/env bash
# The step 50 patch of the dotfiles bootstrap: host ports for dev containers, declared in /etc/anvil/host-access.d.
# Applies the patch to a COPY of the bootstrap and runs it with that bootstrap's own test harness (fake root).
#   ANVIL_BOOTSTRAP_SRC=/path/to/dotfiles/bootstrap bash test_step50_patch.sh
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
patch=$here/../dotfiles-step50-host-access.patch
src=${ANVIL_BOOTSTRAP_SRC:-$HOME/development/worktrees/dotfiles-anvil-base/bootstrap}
[ -f "$src/steps/50-nftables.sh" ] || { echo "SKIP: no bootstrap at $src (set ANVIL_BOOTSTRAP_SRC)"; exit 0; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cp -a "$src" "$work/bootstrap"
cp -a "$src" "$work/original"
if grep -q 'host-access.d' "$src/steps/50-nftables.sh"; then
  echo "note: the source already has the patch; testing it as it is"
else
  [ -f "$patch" ] || { echo "FAIL: missing $patch"; exit 1; }
  (cd "$work/bootstrap" && GIT_CEILING_DIRECTORIES=$work git apply -p2 "$patch") || { echo "FAIL: the patch does not apply"; exit 1; }
fi

# shellcheck disable=SC1091
. "$work/bootstrap/tests/lib.sh"
STEP=50-nftables.sh
MAC1=52:54:00:00:00:11 MAC2=52:54:00:00:01:11 MAC3=52:54:00:00:02:21
ARGS=(--dev-container "personal,198.51.100.11,$MAC1" --dev-container "clubpetro,203.0.113.11,$MAC2"
  --hindsight-container "ai,192.0.2.21,$MAC3" --reranker-ip 192.0.2.31)
DIR=/etc/anvil/host-access.d
RULES=/etc/anvil/nftables-host.nft
EXPECTED=/etc/anvil/isolation.expected
declare_access() { mkdir -p "$ROOT$DIR"; printf '%s\n' "$@" >"$ROOT$DIR/anvil-s10-adb.conf"; chmod 0644 "$ROOT$DIR/anvil-s10-adb.conf"; }
line_of() { grep -nF -- "$1" "$ROOT$RULES" | head -1 | cut -d: -f1; }

echo "-- without a declaration nothing changes"
new_env
run_script "$work/original/steps/$STEP" "${ARGS[@]}"
assert_rc 0 "the original step applies"
original=$(file_text $RULES)
end_env
new_env
run_script "$work/bootstrap/steps/$STEP" "${ARGS[@]}"
assert_rc 0 "the patched step applies"
assert_eq "$(file_text $RULES)" "$original" "same rules as before the patch"

echo "-- declared ports are opened for that role's containers only"
new_env
declare_access '# S10' 'personal,15037' 'clubpetro,15038'
run_script "$work/bootstrap/steps/$STEP" "${ARGS[@]}"
assert_rc 0 "apply exits 0"
rules=$(file_text $RULES)
assert_contains "$rules" "iifname \"anvil-personal\" ip saddr 198.51.100.11 ether saddr $MAC1 tcp dport 15037 accept" "personal: bridge + IP + MAC"
assert_contains "$rules" "iifname \"anvil-clubpetro\" ip saddr 203.0.113.11 ether saddr $MAC2 tcp dport 15038 accept" "clubpetro: bridge + IP + MAC"
assert_eq "$(grep -cE 'dport 1503[78] accept' "$ROOT$RULES")" 2 "no other accept: not the other role, not tailscale0, not lo"
assert_contains "$rules" "tcp dport 15037 drop" "15037 dropped for everyone else"
assert_contains "$rules" "tcp dport 15038 drop" "15038 dropped for everyone else"
if [ "$(line_of 'dport 15037 accept')" -lt "$(line_of 'dport 15037 drop')" ] && [ "$(line_of 'dport 15037 drop')" -lt "$(line_of 'ct state')" ]; then pass
else fail "the drop must come after the accept and before the generic accepts of the bridges"; fi
assert_contains "$(file_text $EXPECTED)" "rule input iifname=anvil-personal;ip.saddr=198.51.100.11;ether.saddr=$MAC1;tcp.dport=15037;accept" "the isolation test expects the rule"

echo "-- reapplying keeps the ports"
reset_calls
run_script "$work/bootstrap/steps/$STEP" "${ARGS[@]}"
assert_rc 0 "second apply exits 0"
assert_eq "$(file_text $RULES)" "$rules" "same rules"

echo "-- a role with no dev container gets the drop and no accept"
new_env
declare_access 'admin,15039'
run_script "$work/bootstrap/steps/$STEP" "${ARGS[@]}"
assert_rc 0 "apply exits 0"
assert_contains "$(file_text $RULES)" "tcp dport 15039 drop" "closed"
assert_not_contains "$(file_text $RULES)" "tcp dport 15039 accept" "to everyone"

echo "-- bad declarations stop the step before writing"
for bad in 'personal,8443' 'personal,53' 'personal,22' 'personal,40000' 'personal,15037,10.0.0.1' 'lab,15037' \
  'personal,x' 'personal' 'personal,15037 accept' 'personal,015037x'; do
  new_env
  declare_access "$bad"
  run_script "$work/bootstrap/steps/$STEP" "${ARGS[@]}"
  assert_rc 78 "refused: $bad"
  assert_no_file $RULES "nothing written for: $bad"
  end_env
done
new_env
declare_access 'personal,15037'
chmod 0666 "$ROOT$DIR/anvil-s10-adb.conf"
run_script "$work/bootstrap/steps/$STEP" "${ARGS[@]}"
assert_rc 77 "a file writable by others is refused"

echo "-- the bootstrap's own step 50 tests still pass with the patch"
for t in test_step50_nftables.sh test_step50_packets.sh; do
  if out=$(bash "$work/bootstrap/tests/$t" 2>&1); then pass; else fail "$t" "$(tail -20 <<<"$out")"; fi
  echo "$t: $(tail -1 <<<"$out")"
done

printf '%d passed, %d failed\n' "$T_PASS" "$T_FAIL"
[ "$T_FAIL" = 0 ]
