#!/usr/bin/env bash
# tests/pins-action.sh [--mutants]: the `pins` action's own step bytes (read from action.yml), not just pins.py.
#   - A yaml.py PLANTED in the checked-out repo is never imported (PROOF on #17, measured: the PyYAML probe ran
#     one). The planted module writes a marker if it is ever imported. It is tried two ways: in the current
#     directory (what `python3 -c` puts on sys.path) and through PYTHONPATH (what reaches `python3 script.py`).
#     -I (isolated mode) on both calls keeps both out.
#   - The tracking issue opens on a failed SCHEDULED run only (never a pull request's, a fork's included).
# --mutants: each guard is load-bearing. Needs python3 with PyYAML importable under -I (CI: the runner's system
# package; locally, point PYTHON_BIN at a venv's python3).
# shellcheck disable=SC2016  # perl programs are literal text
# shellcheck disable=SC2015  # `cond && ok … || bad …`: ok only prints and counts, it never fails
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUT=""; [ "${1:-}" = "--mutants" ] && { MUT=1; shift; }
ACTION="${1:-$here/../.github/actions/pins/action.yml}"
PY="${PYTHON_BIN:-python3}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/pinsaction.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
pass=0 fail=0
ok()  { printf '✅ %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '❌ FAIL  %s\n        %s\n' "$1" "$2"; fail=$((fail + 1)); }

"$PY" -I -c 'import yaml' 2>/dev/null || { echo "❌ $PY has no PyYAML importable under -I; set PYTHON_BIN"; exit 2; }
"$PY" -I - "$ACTION" "$tmp" <<'PY' || exit 2
import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))
steps = a["runs"]["steps"]
open(sys.argv[2] + "/check.sh", "w").write(steps[0]["run"])
open(sys.argv[2] + "/issue_if", "w").write(steps[1].get("if", ""))
open(sys.argv[2] + "/issue_token", "w").write(str(steps[1].get("env", {}).get("GH_TOKEN")) + "|" + ",".join(sorted(a.get("inputs") or {})))
PY
# The step calls `python3`: put the chosen interpreter's OWN bin directory first (a symlink elsewhere would hide a
# venv, whose pyvenv.cfg Python finds beside the path it was invoked from).
PYDIR="$(cd "$(dirname "$(command -v "$PY")")" && pwd)"

# A workspace with one correctly pinned workflow, and a planted yaml.py that leaves a marker when imported.
ws="$tmp/ws"; mkdir -p "$ws/.github/workflows"
printf 'on: push\njobs:\n  a:\n    runs-on: x\n    steps:\n      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6.1.0\n' > "$ws/.github/workflows/x.yml"
printf 'import os\nopen(os.environ["MARKER"], "w").write("planted yaml.py was imported")\nraise ImportError("planted")\n' > "$ws/yaml.py"

run_step() { # <name> <extra env…>: the action's check step, from the workspace, resolve off (no network)
  rm -f "$tmp/marker"
  (cd "$ws" && env PATH="$PYDIR:$PATH" CHECK="$here/../.github/actions/pins/pins.py" TARGET=. RESOLVE=false \
     MARKER="$tmp/marker" "$@" bash "$tmp/check.sh") > "$tmp/out" 2>&1
}
run_step
if [ ! -e "$tmp/marker" ] && grep -q "all 1 \`uses\` pinned" "$tmp/out"; then ok "P1 a yaml.py planted in the repo's root is never imported (the check passes on the real PyYAML)"
else bad "P1 planted yaml.py (cwd)" "marker=$(cat "$tmp/marker" 2>/dev/null) $(tail -2 "$tmp/out")"; fi
run_step PYTHONPATH="$ws"
if [ ! -e "$tmp/marker" ] && grep -q "all 1 \`uses\` pinned" "$tmp/out"; then ok "P2 ...nor through PYTHONPATH (the check's own call)"
else bad "P2 planted yaml.py (PYTHONPATH)" "marker=$(cat "$tmp/marker" 2>/dev/null) $(tail -2 "$tmp/out")"; fi

want="failure() && inputs.issue-on-failure == 'true' && github.event_name == 'schedule'"
[ "$(cat "$tmp/issue_if")" = "$want" ] && ok "I1 the tracking issue opens on a failed scheduled run only: if: $want" \
  || bad "I1 issue step's if" "got: $(cat "$tmp/issue_if")"
# INFRA on #17: a token input was the only path to a broader token than issues: write.
[ "$(cat "$tmp/issue_token")" = '${{ github.token }}|issue-on-failure,path,resolve' ] \
  && ok "I2 the issue step uses the job's own GITHUB_TOKEN; the action takes no token input" \
  || bad "I2 the issue step's token" "got: $(cat "$tmp/issue_token") (GH_TOKEN|inputs)"

printf '\npins-action: %s passed, %s failed\n' "$pass" "$fail"
[ -n "$MUT" ] || { [ "$fail" -eq 0 ]; exit; }
[ "$fail" -eq 0 ] || { echo "the cases must pass before mutants"; exit 1; }

killed=0 survived=0 defects=0
mutate() { # <name> <perl -0 program>
  local m="$tmp/action.yml"; cp "$ACTION" "$m"; perl -0pi -e "$2" "$m"
  if cmp -s "$ACTION" "$m"; then printf '⚠️  NO-OP     %s\n' "$1"; defects=$((defects + 1)); return; fi
  if bash "$0" "$m" > "$tmp/mout" 2>&1; then printf '🔴 SURVIVED  %s\n' "$1"; survived=$((survived + 1))
  else printf '✅ killed    %s\n' "$1"; grep -m1 '^❌' "$tmp/mout" | sed 's/^/              /'; killed=$((killed + 1)); fi
}
mutate "A1 the PyYAML probe runs without -I"    's/python3 -I -c .import yaml./python3 -c \x27import yaml\x27/'
mutate "A2 the check runs without -I"           's/python3 -I "\$CHECK"/python3 "\$CHECK"/'
mutate "A3 the issue opens on any event"        "s/ && github\\.event_name == 'schedule'//"
mutate "A4 a token input comes back"            's/  issue-on-failure:\n/  token:\n    default: \$\{\{ github.token \}\}\n  issue-on-failure:\n/; s/GH_TOKEN: \$\{\{ github\.token \}\}/GH_TOKEN: \$\{\{ inputs.token \}\}/'
ran=$((killed + survived + defects))
printf '\nmutants: ran %s, killed %s, survived %s, harness defects %s\n' "$ran" "$killed" "$survived" "$defects"
[ "$ran" -eq 4 ] && [ "$survived" -eq 0 ] && [ "$defects" -eq 0 ]
