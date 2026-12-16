#!/usr/bin/env bash
# tests/mutate-skip-marker-check.sh: each part of the CI-skip marker check is load-bearing.
# Every mutant runs in a pristine copy, prints its diff, and must make the suite FAIL;
# a no-op mutant is a harness defect, not a kill. Needs perl.
# shellcheck disable=SC2016  # each single-quoted string is a perl program; its $ belong to the mutated file
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
D=.github/actions/skip-marker-check
EXPECTED=7
killed=0 survived=0 defects=0
tmproot="$(mktemp -d "${TMPDIR:-/tmp}/skipmut.XXXXXX")"
trap 'rm -rf "$tmproot"' EXIT
# The control: the unmutated gate must pass here first. Without it, a gate that fails for any other reason (a
# missing tool, a broken interpreter) "kills" every mutant and the harness reports success on nothing.
bash "$here/skip-marker-check.sh" "$root/$D/check.py" "$root/$D/action.yml" >/dev/null 2>&1 || { echo "🔴 control: the unmutated gate fails, so no mutant can be judged"; exit 2; }

mutate() {
  local name="$1" file="$2" prog="$3" work
  work="$(mktemp -d "$tmproot/m.XXXXXX")"
  mkdir -p "$work/$D" "$work/tests"
  cp "$root/$D/check.py" "$root/$D/action.yml" "$work/$D/"
  cp "$root/tests/skip-marker-check.sh" "$work/tests/"
  perl -0pi -e "$prog" "$work/$file"
  if diff -q "$root/$file" "$work/$file" >/dev/null; then
    printf '⚠️  NO-OP  %s\n' "$name"; defects=$((defects + 1)); return
  fi
  if bash "$work/tests/skip-marker-check.sh" "$work/$D/check.py" "$work/$D/action.yml" > "$work/out" 2>&1; then
    printf '🔴 SURVIVED  %s\n' "$name"; survived=$((survived + 1))
  else
    printf '✅ killed    %s\n' "$name"; grep -E '^❌ FAIL' "$work/out" | head -2 | sed 's/^/              /'
    killed=$((killed + 1))
  fi
}

mutate "M1 case-sensitive matching"           "$D/check.py"  's/, re\.IGNORECASE\)\nTRAILER/)\nTRAILER/'
mutate "M2 the trailer is not checked"        "$D/check.py"  's/        if TRAILER\.match\(line\):\n            yield n, line, "skip-checks: true"\n//'
mutate "M3 the body is not checked"           "$D/check.py"  's/, \("the PR body", body\)\]/]/'
mutate "M4 commit messages are not checked"   "$D/check.py"  's/sources \+= \[/sources += [] and [/'
mutate "M5 an empty title passes"             "$D/check.py"  's/if not title\.strip\(\):/if False:/'
mutate "M6 allow folds case"                  "$D/action.yml" 's/if \[ "\$ALLOW" = "true" \]; then/if [ -n "\$ALLOW" ] \&\& [ "\$ALLOW" != "false" ]; then/'
mutate "M7 the action never reads commits"    "$D/action.yml" 's/if \[ "\$COMMITS" != "false" \]; then/if false; then/'

ran=$((killed + survived + defects))
printf '\nran %s, killed %s, survived %s, harness defects %s\n' "$ran" "$killed" "$survived" "$defects"
[ "$ran" -eq "$EXPECTED" ] && [ "$survived" -eq 0 ] && [ "$defects" -eq 0 ]
