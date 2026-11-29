#!/usr/bin/env bash
# tests/skip-marker-check.sh [check.py] [action.yml]: the CI-skip marker check against the
# shapes that skip CI on main, the shapes that must not trip it, and the action's own step
# bytes against a stub gh.
#
# The markers are built from pieces (LB + "skip ci" + RB) so this file can never carry one
# literally into a commit or a squash message.
#
# Runs on bash 3.2 (macOS) and later.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="${1:-$here/../.github/actions/skip-marker-check/check.py}"
action="${2:-$here/../.github/actions/skip-marker-check/action.yml}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/skipmark.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

LB='[' RB=']'
pass=0 fail=0
ok()  { printf '✅ %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '❌ FAIL  %s\n        %s\n' "$1" "$2"; fail=$((fail + 1)); }

# case_ <name> <want rc> <want substring or ""> <title> <body> [commits json]
case_() {
  local name="$1" want="$2" why="$3" out rc
  printf '%s' "$4" > "$tmp/t"; printf '%s' "$5" > "$tmp/b"
  local extra=()
  if [ "$#" -ge 6 ]; then printf '%s' "$6" > "$tmp/c"; extra=(--commits "$tmp/c"); fi
  out="$(python3 -I "$check" --title "$tmp/t" --body "$tmp/b" ${extra[@]+"${extra[@]}"} 2>&1)"
  rc=$?
  if [ "$rc" -ne "$want" ]; then bad "$name" "exit $rc, want $want: $out"; return; fi
  if [ -n "$why" ] && ! printf '%s' "$out" | grep -qF -- "$why"; then bad "$name" "exit $rc, but not saying '$why': $out"; return; fi
  ok "$name (exit $rc)"
}

echo "── every GitHub marker, in the title, is caught ─────────────────────────────────"
for m in "skip ci" "ci skip" "no ci" "skip actions" "actions skip"; do
  case_ "title carries ${LB}${m}${RB}" 1 "in the PR title" "fix: a newer ${LB}${m}${RB} commit fails loudly" ""
done
case_ "upper case ${LB}SKIP CI${RB} is caught (wider than GitHub on purpose)" 1 "in the PR title" "${LB}SKIP CI${RB} docs" ""
case_ "tf-workflows#17's real title shape" 1 "carries '${LB}skip ci${RB}'" \
  "fix: run-all on .github/actions/**, and a newer ${LB}skip ci${RB} commit fails the older apply loudly" ""

echo "── in the body, the trailer, and the commits ────────────────────────────────────"
case_ "body carries a marker on line 3" 1 "in the PR body::line 3" "fix: x" "one
two
it greps ${LB}ci skip${RB} now"
case_ "body ends with a skip-checks: true trailer" 1 "'skip-checks: true'" "fix: x" "text


skip-checks: true"
case_ "skip-checks:true (no space) trailer" 1 "'skip-checks: true'" "fix: x" "text

skip-checks:true"
case_ "a commit message carries a marker" 1 "in commit 0123456789ab" "fix: x" "" \
  '[{"sha":"0123456789abcdef","message":"fix: grep '"${LB}"'no ci'"${RB}"'"},{"sha":"fedcba9876543210","message":"ok"}]'
case_ "three hits are all reported, and counted" 1 "3 CI-skip marker(s)" "${LB}skip ci${RB}" "${LB}no ci${RB}" \
  '[{"sha":"aaaaaaaaaaaaaaaa","message":"'"${LB}"'actions skip'"${RB}"'"}]'

echo "── shapes that must NOT trip it ─────────────────────────────────────────────────"
case_ "the words 'CI-skip marker' (how we write it)" 0 "no CI-skip marker in the title and body" \
  "fix: a newer CI-skip marker commit fails the older apply" "We grep for the CI-skip marker family."
case_ "'skip ci' without brackets" 0 "" "docs: skip ci for docs-only paths (paths-ignore)" ""
case_ "a mention of skip-checks mid-line" 0 "" "fix: x" "we never set skip-checks: true on main"
case_ "an empty body" 0 "" "fix: x" ""
case_ "clean commits" 0 "1 commit message(s)" "fix: x" "" '[{"sha":"0123456789abcdef","message":"fix: x\n\nbody"}]'

echo "── bad input is refused, never passed ───────────────────────────────────────────"
case_ "an empty title (no PR in the event)" 2 "title is empty" "" ""
case_ "commits that aren't {sha, message}" 2 "bad input" "fix: x" "" '["just a string"]'
case_ "commits that aren't JSON" 2 "bad input" "fix: x" "" 'not json'

echo "── the action's own step, against a stub gh ─────────────────────────────────────"
body="$(awk '
  /^      run: \|$/ { inside = 1; next }
  inside && /^[^ ]/ { exit }
  inside { sub(/^        /, ""); print }
' "$action")"
if [ -z "$body" ]; then bad "extract the action's run: block" "found nothing"; fi
stub="$tmp/stub"; mkdir -p "$stub"
cat > "$stub/gh" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_CALLS"
cat "$GH_COMMITS"
STUB
chmod +x "$stub/gh"
# step <event> <allow> <commits> <title> <commits-jsonl>; rc → $?
step() {
  : > "$tmp/calls"
  printf '%s' "$5" > "$tmp/jsonl"
  env PATH="$stub:$PATH" GH_CALLS="$tmp/calls" GH_COMMITS="$tmp/jsonl" RUNNER_TEMP="$tmp" \
      ALLOW="$2" COMMITS="$3" GH_TOKEN=stub CHECK="$check" EVENT_NAME="$1" REPO="sbe-devops/x" \
      PR_NUMBER=7 PR_TITLE="$4" PR_BODY="" \
    bash -euo pipefail -c "$body" > "$tmp/out" 2>&1
}
c_bad='{"sha":"0123456789abcdef","message":"wip '"${LB}"'skip ci'"${RB}"'"}'
c_ok='{"sha":"0123456789abcdef","message":"fix: x"}'
if step pull_request false true "fix: x" "$c_ok"; then ok "step: clean title and commits → pass"; else bad "step: clean" "$(cat "$tmp/out")"; fi
if grep -qx 'gh api --paginate repos/sbe-devops/x/pulls/7/commits --jq .\[\] | {sha: .sha, message: .commit.message}' "$tmp/calls"; then
  ok "step: reads the PR's commits from the pulls/7/commits endpoint"
else bad "step: commits endpoint" "$(cat "$tmp/calls")"; fi
if step pull_request false true "fix: x" "$c_bad"; then bad "step: a marker in a COMMIT fails" "exit 0"
elif grep -qF "in commit 0123456789ab" "$tmp/out"; then ok "step: a marker in a COMMIT fails, naming the commit"
else bad "step: a marker in a commit" "failed, but not for that: $(cat "$tmp/out")"; fi
if step pull_request false false "fix: x" "$c_bad"; then
  if [ -s "$tmp/calls" ]; then bad "step: commits: false reads no commits" "it called gh"; else ok "step: commits: false reads no commits (and passes)"; fi
else bad "step: commits: false" "$(cat "$tmp/out")"; fi
if step pull_request false true "x ${LB}skip ci${RB}" "$c_ok"; then bad "step: a marker in the TITLE fails" "exit 0"
elif grep -qF "in the PR title" "$tmp/out"; then ok "step: a marker in the TITLE fails, naming the title"
else bad "step: a marker in the title" "failed, but not for that: $(cat "$tmp/out")"; fi
if step pull_request true true "x ${LB}skip ci${RB}" "$c_bad" && grep -qF "allow: true" "$tmp/out"; then
  ok "step: allow: true lets it through, and says so"
else bad "step: allow: true" "$(cat "$tmp/out")"; fi
for v in "" "True" "yes" "1"; do
  if step pull_request "$v" true "x ${LB}skip ci${RB}" "$c_ok"; then bad "step: allow='$v' still checks" "it passed"; else ok "step: allow='$v' still checks"; fi
done
if step push false true "fix: x" "$c_ok"; then bad "step: a push event is refused" "exit 0"
elif grep -qF "pull_request only" "$tmp/out"; then ok "step: a push event is refused (runs on pull_request only)"
else bad "step: push" "$(cat "$tmp/out")"; fi

echo
printf 'skip-marker-check: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
