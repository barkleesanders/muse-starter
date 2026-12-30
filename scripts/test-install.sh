#!/usr/bin/env bash
# Sandbox test for install.sh: every mode, in a fake HOME, with seeded
# conflicts (existing identity file, existing tracker marker, existing
# config). Asserts placements, the held-back gate, the discovery test,
# and the no-overwrite rule. Run before publishing any installer change:
#   bash scripts/test-install.sh
set -euo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail() { echo "test-install FAIL: $1" >&2; exit 1; }

# A fake crontab goes first on PATH so no run ever reads the real one.
# It answers only `crontab -l`: it prints $FAKE_CRONTAB if that file
# exists, and otherwise fails the way crontab does with no crontab.
mkdir -p "$TMP/fakebin"
cat > "$TMP/fakebin/crontab" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = "-l" ] || { echo "fake crontab: only -l is supported" >&2; exit 1; }
if [ -n "${FAKE_CRONTAB:-}" ] && [ -f "$FAKE_CRONTAB" ]; then cat "$FAKE_CRONTAB"; exit 0; fi
echo "no crontab for user" >&2; exit 1
EOF
chmod +x "$TMP/fakebin/crontab"
export PATH="$TMP/fakebin:$PATH"
export FAKE_CRONTAB="$TMP/no-such-crontab"

run_install() { # $1 = label, rest = args
  local label="$1"; shift
  HOME="$TMP/$label" MUSE_WORKSPACE="$TMP/$label/workspace" bash "$SRC/install.sh" "$@"
}

# Runs the installer with stdout+stderr captured in OUT and the exit
# code in RC, so a failing run can be asserted on instead of aborting.
run_capture() {
  RC=0
  OUT="$(run_install "$@" 2>&1)" || RC=$?
}

# Seed an "existing system": identity file, foundation-style config,
# beads tracker marker — the installer must report and respect all three.
seed() {
  mkdir -p "$TMP/$1/workspace"
  echo "MY EXISTING SOUL" > "$TMP/$1/SOUL.md"
  echo "MY EXISTING CONFIG" > "$TMP/$1/workspace/MUSE.md"
  mkdir -p "$TMP/$1/workspace/.beads"
}

echo "--- mode: discoverable (default) ---"
seed a
OUT="$(run_install a)"
echo "$OUT" | grep -q "kept existing .*SOUL.md\|~/SOUL.md exists" || fail "default: existing SOUL.md not reported kept"
grep -q "MY EXISTING SOUL" "$TMP/a/SOUL.md" || fail "default: SOUL.md overwritten"
grep -q "MY EXISTING CONFIG" "$TMP/a/workspace/MUSE.md" || fail "default: MUSE.md overwritten"
echo "$OUT" | grep -q "tracker: beads" || fail "default: preflight missed existing beads tracker"
echo "$OUT" | grep -q "discovery test:" || fail "default: no discovery test output"
[ -f "$TMP/a/workspace/custom-skills/decompile/SKILL.md" ] || \
  [ -f "$TMP/a/workspace/skills/decompile/SKILL.md" ] || fail "default: decompile missing entirely"
# goal is a tracker skill: files-only by default, never discoverable
[ -f "$TMP/a/workspace/skills/goal/SKILL.md" ] || fail "default: goal should be filed as library"
[ ! -e "$TMP/a/workspace/custom-skills/goal" ] || fail "default: goal must NOT be discoverable without opt-in"
echo "$OUT" | grep -q "tools installed:.*none" || fail "default: summary must state no tools installed"
echo "$OUT" | grep -q "activated state:.*none" || fail "default: summary must state no state activated"

echo "--- mode: files-only ---"
seed b
OUT="$(run_install b --mode files-only)"
[ -f "$TMP/b/workspace/skills/decompile/SKILL.md" ] || fail "files-only: decompile not in library"
[ ! -e "$TMP/b/workspace/custom-skills" ] || fail "files-only: custom-skills must not be created"

echo "--- mode: activate (one gated skill) ---"
seed c
OUT="$(run_install c --activate goal)"
[ -f "$TMP/c/workspace/custom-skills/goal/SKILL.md" ] || fail "activate: goal not discoverable after --activate goal"
[ ! -e "$TMP/c/workspace/custom-skills/taskmaster" ] || fail "activate: taskmaster must stay held back"

echo "--- mode: activate (all) ---"
seed d
OUT="$(run_install d --mode activate)"
[ -f "$TMP/d/workspace/custom-skills/taskmaster/SKILL.md" ] || fail "activate-all: taskmaster not discoverable"
echo "$OUT" | grep -q "Activating opt-in skills" || fail "activate-all: opt-in list not printed first"

echo "--- preflight only ---"
seed e
OUT="$(run_install e --preflight)"
[ ! -e "$TMP/e/workspace/custom-skills" ] && [ ! -e "$TMP/e/workspace/skills" ] || fail "preflight: files were copied"

echo "--- crontab: only comments (Linux path) ---"
if [ "$(uname -s)" != "Darwin" ]; then
  printf '# only a comment\n' > "$TMP/crontab-comments"
  FAKE_CRONTAB="$TMP/crontab-comments" run_capture f --dry-run
  [ "$RC" = "0" ] || fail "crontab comments-only: exit $RC, output: $OUT"
  echo "$OUT" | grep -q "^dry run:" || fail "crontab comments-only: installer stopped before the plan"
  echo "$OUT" | grep -q "crontab already holds" && fail "crontab comments-only: comment counted as an entry"
  echo "$OUT" | grep -q "preflight: 0 existing-system" || fail "crontab comments-only: should count as zero items"

  echo "--- crontab: exists but empty ---"
  : > "$TMP/crontab-empty"
  FAKE_CRONTAB="$TMP/crontab-empty" run_capture g --dry-run
  [ "$RC" = "0" ] || fail "crontab empty: exit $RC, output: $OUT"
  echo "$OUT" | grep -q "^dry run:" || fail "crontab empty: installer stopped before the plan"

  echo "--- crontab: comments, blank line and one job, full install ---"
  printf '# header\n\n0 3 * * * /bin/true\n  # indented comment\n' > "$TMP/crontab-one"
  FAKE_CRONTAB="$TMP/crontab-one" run_capture h
  [ "$RC" = "0" ] || fail "crontab one job: exit $RC, output: $OUT"
  echo "$OUT" | grep -q "crontab already holds 1 entries" || fail "crontab one job: expected exactly 1 entry reported"
  echo "$OUT" | grep -q "discovery test:" || fail "crontab one job: install did not reach the discovery test"

  echo "--- crontab: none at all ---"
  run_capture i --dry-run
  [ "$RC" = "0" ] || fail "no crontab: exit $RC"
  echo "$OUT" | grep -q "^scheduled:" && fail "no crontab: should report no schedule line"
else
  echo "(skipped: crontab preflight only runs on non-Darwin)"
fi

echo "--- files-only + --activate (dry run) ---"
run_capture j --mode files-only --activate goal --dry-run
[ "$RC" = "0" ] || fail "files-only --activate dry run: exit $RC"
echo "$OUT" | grep -q "^dry run: discoverable: goal |" || fail "files-only --activate: goal not listed as the only discoverable skill"

echo "--- files-only + --activate (install) ---"
seed k
run_capture k --mode files-only --activate goal,ship
[ "$RC" = "0" ] || fail "files-only --activate: exit $RC, output: $OUT"
[ -f "$TMP/k/workspace/custom-skills/goal/SKILL.md" ] || fail "files-only --activate: goal not discoverable"
[ -f "$TMP/k/workspace/custom-skills/ship/SKILL.md" ] || fail "files-only --activate: ship not discoverable"
[ "$(ls "$TMP/k/workspace/custom-skills" | sort | tr '\n' ' ')" = "goal ship " ] || \
  fail "files-only --activate: custom-skills must hold only the named skills"
[ -f "$TMP/k/workspace/skills/decompile/SKILL.md" ] || fail "files-only --activate: other skills must stay in the library"
[ ! -e "$TMP/k/workspace/skills/goal" ] || fail "files-only --activate: goal must not also be filed as library"
echo "$OUT" | grep -q "discovery test: 2/2" || fail "files-only --activate: discovery test should cover the 2 named skills"

echo "--- --activate with an unknown name ---"
for args in "--activate gaol" "--mode files-only --activate gaol" "--activate goal,gaol" "--mode activate --activate gaol"; do
  label="bad$RANDOM"
  # shellcheck disable=SC2086
  run_capture "$label" $args
  [ "$RC" = "2" ] || fail "unknown --activate ($args): expected exit 2, got $RC"
  echo "$OUT" | grep -q "gaol" || fail "unknown --activate ($args): message must name the bad value"
  [ ! -e "$TMP/$label/workspace" ] && [ ! -e "$TMP/$label/SOUL.md" ] || \
    fail "unknown --activate ($args): files were copied before the error"
done
run_capture badpath --activate ../skills
[ "$RC" = "2" ] || fail "unknown --activate (path): expected exit 2, got $RC"

echo "test-install: ALL PASS"
