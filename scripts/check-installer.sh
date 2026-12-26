#!/usr/bin/env bash
# Regression guard for the installer/discovery contract.
#
# Founding incident: the 2026-11-07 refresh overwrote the earlier
# discovery fix and install.sh went back to copying skills into
# ~/workspace/skills/ — a folder Muse skill search does not scan — while
# the README still claimed auto-discovery. The pack "installed" and
# silently did nothing. This check fails loudly if that class returns:
#
#   1. install.sh must target custom-skills for discoverable skills.
#   2. README must not claim ~/workspace/skills/ is auto-discovered.
#   3. MANIFEST.json must cover every skill folder exactly.
#   4. Every skill must ship SKILL.md + skill.yaml (discovery requires both).
#   5. MUSE.md must give the custom-skills path, not the library path,
#      as where discovered skills live.
#   6. README What's-inside counts and the SETUP.md skill total must match
#      the tree: skills/ dirs, agents/*.md and commands/*.md (README.md in
#      agents/ and commands/ is an index file, not an agent/command).
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
err() { echo "check-installer FAIL: $1" >&2; fail=1; }

grep -q 'custom-skills' install.sh || err "install.sh does not target custom-skills"
if grep -E 'workspace/skills.*[Aa]uto-discovered' README.md >/dev/null; then
  err "README claims ~/workspace/skills/ is auto-discovered"
fi
grep -q 'custom-skills' MUSE.md || err "MUSE.md does not name the custom-skills discovery path"
[ -f SETUP.md ] || err "SETUP.md missing (beads + tools setup flow)"
grep -q 'bd init' SETUP.md 2>/dev/null || err "SETUP.md does not cover beads install/init"
grep -q 'SETUP.md' README.md || err "README does not link SETUP.md"

# 6. Pack counts must match the tree. README.md in agents/ and commands/ is
#    an index file, not an agent/command, so it is excluded from the counts.
count_ok=1
check_count() { # label expected(tree) found(doc)
  if [ -z "$3" ]; then
    err "$1: count not found (expected $2 from tree)"
    count_ok=0
  elif [ "$3" != "$2" ]; then
    err "$1: expected $2 (from tree), found $3"
    count_ok=0
  fi
}
tree_md_count() { find "$1" -maxdepth 1 -type f -name '*.md' ! -name 'README.md' 2>/dev/null | wc -l | tr -d ' ' || true; }
readme_count() { grep -oE "^- [*][*][0-9]+ $1[*][*]" README.md 2>/dev/null | grep -oE '[0-9]+' | head -n1 || true; }
for d in skills agents commands; do
  [ -d "$d" ] || err "$d/ directory missing"
done
tree_skills=$(find skills -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l | tr -d ' ' || true)
tree_agents=$(tree_md_count agents)
tree_commands=$(tree_md_count commands)
setup_skills=$(grep -oE 'the [0-9]+ skills reference each tool' SETUP.md 2>/dev/null | grep -oE '[0-9]+' | head -n1 || true)
check_count "README.md skills count" "$tree_skills" "$(readme_count skills)"
check_count "README.md agents count (agents/*.md minus README.md)" "$tree_agents" "$(readme_count agents)"
check_count "README.md commands count (commands/*.md minus README.md)" "$tree_commands" "$(readme_count commands)"
check_count "SETUP.md skill total" "$tree_skills" "$setup_skills"
if [ "$count_ok" = "1" ]; then
  echo "check-installer: counts match tree (skills=$tree_skills agents=$tree_agents commands=$tree_commands)"
fi

python3 - <<'PY' || exit 1
import json, sys
from pathlib import Path
dirs = sorted(p.name for p in Path("skills").iterdir() if p.is_dir())
d = json.load(open("MANIFEST.json"))
names = sorted(d["skills"])
if dirs != names:
    print(f"check-installer FAIL: MANIFEST covers {len(names)} skills, tree has {len(dirs)}; "
          f"missing={sorted(set(dirs)-set(names))} extra={sorted(set(names)-set(dirs))}", file=sys.stderr)
    sys.exit(1)
missing = [n for n in dirs
           if not (Path("skills")/n/"SKILL.md").exists() or not (Path("skills")/n/"skill.yaml").exists()]
if missing:
    print(f"check-installer FAIL: skills missing SKILL.md or skill.yaml: {missing}", file=sys.stderr)
    sys.exit(1)
print(f"check-installer: manifest covers {len(dirs)}/{len(dirs)} skills; all ship SKILL.md + skill.yaml")
PY

if [ "$fail" = "1" ]; then exit 1; fi
echo "check-installer: OK"
