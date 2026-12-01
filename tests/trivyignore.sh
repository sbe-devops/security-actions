#!/usr/bin/env bash
# tests/trivyignore.sh [--mutants] [check_ignore.py]: the scan action's ignore-file check, offline, against what
# it must accept and every shape it must refuse. "Today" is pinned (--today 2026-12-01) so dates don't drift.
# Needs python3 with PyYAML. Runs on bash 3.2 (macOS) and later.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUT=""; [ "${1:-}" = "--mutants" ] && { MUT=1; shift; }
chk="${1:-$here/../.github/actions/scan/check_ignore.py}"
act="${2:-$here/../.github/actions/scan/action.yml}"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/trivyign.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
pass=0 fail=0
ok()  { printf '✅ %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf '❌ FAIL  %s\n        %s\n' "$1" "$2"; fail=$((fail + 1)); }

# run <file name> <content>: run the check from $tmp on that relative path; rc in $rc, output in $tmp/out
run() {
  printf '%s' "$2" > "$tmp/$1"
  (cd "$tmp" && python3 "$chk" "$1" --today 2026-12-01) > "$tmp/out" 2>&1; rc=$?
}
accept() { if [ "$rc" -eq 0 ]; then ok "$1"; else bad "$1" "refused: $(cat "$tmp/out")"; fi; }
refuse() { if [ "$rc" -eq 0 ]; then bad "$1" "ACCEPTED"; elif grep -qF -- "$2" "$tmp/out"; then ok "$1 (refused: $2)"; else bad "$1" "refused, not for '$2': $(cat "$tmp/out")"; fi; }
e() { printf '  - id: %s\n    statement: %s\n    expired_at: %s\n' "$1" "$2" "$3"; }
V='vulnerabilities:'

echo "── accepted ─────────────────────────────────────────────────────────────────────"
run ok.yaml "$V
$(e CVE-2026-78661 'x/net html DoS; no external-dns release with x/net 0.62.0 yet' 2026-12-31)"
accept "one exact CVE, a reason, an expiry 30 days out"
run ok2.yml "$V
$(e CVE-2026-78661 'reason a' 2026-12-01)
$(e GHSA-jfh8-c2jp-5v3q 'reason b' '"2027-03-01"')"
accept "a .yml file; a GHSA id; expiry TODAY; a quoted date 90 days out"

echo "── refused before Trivy reads it ────────────────────────────────────────────────"
run old.yaml "$V
$(e CVE-2026-78661 'r' 2026-11-30)"
refuse "an expired entry (yesterday)" "the suppression has lapsed"
run far.yaml "$V
$(e CVE-2026-78661 'r' 2027-03-02)"
refuse "an expiry 91 days out" "more than 90 days out"
run noexp.yaml "$V
  - id: CVE-2026-78661
    statement: r"
refuse "no expired_at" "must be exactly {id, statement, expired_at}"
run nostmt.yaml "$V
  - id: CVE-2026-78661
    expired_at: 2026-12-31"
refuse "no statement" "must be exactly {id, statement, expired_at}"
run blank.yaml "$V
$(e CVE-2026-78661 '"  "' 2026-12-31)"
refuse "a blank statement" "statement must say why"
run wild.yaml "$V
$(e 'CVE-2026-*' 'r' 2026-12-31)"
refuse "a wildcard id" "is not an exact"
run lower.yaml "$V
$(e cve-2026-78661 'r' 2026-12-31)"
refuse "a lower-case id" "is not an exact"
run dup.yaml "$V
$(e CVE-2026-78661 'r' 2026-12-31)
$(e CVE-2026-78661 'r2' 2026-12-30)"
refuse "the same id twice" "is listed twice"
run dupkey.yaml "$V
  - id: CVE-2026-78661
    id: CVE-2026-00001
    statement: r
    expired_at: 2026-12-31"
refuse "a duplicate key in one entry" "duplicate key"
run paths.yaml "$V
  - id: CVE-2026-78661
    statement: r
    expired_at: 2026-12-31
    paths: [\"usr/bin/external-dns\"]"
refuse "an extra entry key (paths)" "must be exactly {id, statement, expired_at}"
run misc.yaml "$V
$(e CVE-2026-78661 'r' 2026-12-31)
misconfigurations:
  - id: AVD-DS-0001"
refuse "another top-level key (misconfigurations)" "the only top-level key is vulnerabilities"
run empty.yaml "$V []"
refuse "an empty list" "must be a non-empty list"
run baddate.yaml "$V
$(e CVE-2026-78661 'r' 2026-13-01)"
refuse "a date that isn't one (YAML refuses month 13 at load)" "unreadable"
run dt.yaml "$V
$(e CVE-2026-78661 'r' '2026-12-31T00:00:00Z')"
refuse "a timestamp, not a date" "must be a date"
run plain.trivyignore "CVE-2026-78661"
refuse "the plain .trivyignore format (no expiry possible)" "must be Trivy's YAML ignore format"
mkdir -p "$tmp/sub"; printf '%s\n%s\n' "$V" "$(e CVE-2026-78661 r 2026-12-31)" > "$tmp/real.yaml"; ln -s ../real.yaml "$tmp/sub/link.yaml"
(cd "$tmp" && python3 "$chk" sub/link.yaml --today 2026-12-01) > "$tmp/out" 2>&1; rc=$?
refuse "a symlink" "not a regular file"
(cd "$tmp" && python3 "$chk" ../x.yaml --today 2026-12-01) > "$tmp/out" 2>&1; rc=$?
refuse "a path leaving the workspace" "must be a relative path inside the workspace"
run notyaml.yaml "vulnerabilities: [ {id: CVE"
refuse "YAML that doesn't parse" "unreadable"

echo "── artifact-origin: built refuses an entry whose CVE has a FIXED version in the image ──"
cat > "$tmp/prepass.json" <<'JSON'
{"Results":[{"Vulnerabilities":[
 {"VulnerabilityID":"CVE-2026-00001","PkgName":"openssl","FixedVersion":"3.0.9"},
 {"VulnerabilityID":"CVE-2026-00002","PkgName":"zlib","FixedVersion":""}]}]}
JSON
fx() { printf '%s' "$2" > "$tmp/$1"; (cd "$tmp" && python3 "$chk" "$1" --today 2026-12-01 --fixed-from prepass.json) > "$tmp/out" 2>&1; rc=$?; }
fx unfixed.yaml "$V
$(e CVE-2026-00002 'no fixed release' 2026-12-31)"
accept "built: an UNFIXED CVE may be ignored"
fx fixed.yaml "$V
$(e CVE-2026-00001 'r' 2026-12-31)"
refuse "built: a FIXED CVE is refused (roll forward)" "has a FIXED version in this image (openssl 3.0.9)"
printf 'not json' > "$tmp/bad.json"
(cd "$tmp" && python3 "$chk" unfixed.yaml --today 2026-12-01 --fixed-from bad.json) > "$tmp/out" 2>&1; rc=$?
refuse "built: an unreadable pre-pass result" "unreadable scan result"
run third.yaml "$V
$(e CVE-2026-00001 'no external-dns release ships the fix' 2026-12-31)"
accept "third_party (no --fixed-from): the same fixed CVE may be ignored, dated and reasoned"

echo "── the workspace refusal (the action's own step): an unchecked .trivyignore* ────"
step() { python3 -c 'import sys,yaml
a=yaml.safe_load(open(sys.argv[1]))
for s in a["runs"]["steps"]:
    if s.get("name")=="Refuse files Trivy would load unchecked from the workspace": print(s["run"]); break
else: sys.exit("no refusal step")' "$act"; }
REFUSE="$(step)" || { bad "the refusal step exists" "not found in $act"; REFUSE="exit 0"; }
ws() { rm -rf "$tmp/ws"; mkdir -p "$tmp/ws/.git" "$tmp/ws/sub"; for f in "$@"; do printf 'CVE-2026-00001\n' > "$tmp/ws/$f"; done
  rm -rf "$tmp/rt"; mkdir -p "$tmp/rt"
  GITHUB_WORKSPACE="$tmp/ws" RUNNER_TEMP="$tmp/rt" bash -c "$REFUSE" > "$tmp/out" 2>&1; rc=$?; }
ws; accept "a clean workspace passes"
if [ -f "$tmp/rt/scan-no-ignores" ] && [ ! -s "$tmp/rt/scan-no-ignores" ]; then ok "...and leaves the EMPTY ignore file the scan pins (a missing one is fatal to Trivy)"; else bad "the empty ignore file" "not created, or not empty"; fi
ws .trivyignore; refuse "a plain .trivyignore at the root" "a file Trivy would load by default"
ws sub/.trivyignore.yaml; refuse "a .trivyignore.yaml in a subdirectory" "sub/.trivyignore.yaml"
ws .TrivyIgnore; refuse "a .TrivyIgnore (case-insensitive, PROOF)" ".TrivyIgnore"
ws trivy.yaml; refuse "a trivy.yaml at the root (Trivy's default --config)" "trivy.yaml"
ws Trivy.YML; refuse "a Trivy.YML at the root" "Trivy.YML"
ws .trivy.yaml; refuse "a .trivy.yaml at the root" ".trivy.yaml"
ws trivy-secret.yaml; refuse "a trivy-secret.yaml at the root (Trivy's default --secret-config)" "trivy-secret.yaml"
ws sub/trivy.yaml; accept "a trivy.yaml in a SUBDIRECTORY (not loaded: Trivy reads its working directory)"
touch "$tmp/rt/scan-builtin-secret-rules.yaml"; GITHUB_WORKSPACE="$tmp/ws" RUNNER_TEMP="$tmp/rt" bash -c "$REFUSE" > /dev/null 2>&1
if [ -f "$tmp/rt/scan-no-config.yaml" ] && [ ! -e "$tmp/rt/scan-builtin-secret-rules.yaml" ]; then ok "...the pinned config exists, and the secret-config path is ABSENT (built-in rules; an empty file is a decode error)"; else bad "pinned config files" "config missing, or the secret-config path survived"; fi
ws .git/.trivyignore; accept "inside .git/ is not the workspace's"
ws trivyignore.yaml; accept "the input's own name (trivyignore.yaml, no leading dot) is fine"

if [ -n "$MUT" ]; then
  echo "── mutants: each rule catches its own regression ────────────────────────────────"
  mutant() { # <name> <perl -0 program>
    cp "$chk" "$tmp/m.py"; perl -0pi -e "$2" "$tmp/m.py"
    if cmp -s "$chk" "$tmp/m.py"; then bad "mutant $1" "NO-OP: the anchor moved"; return; fi
    if bash "$0" "$tmp/m.py" "$act" > "$tmp/mout" 2>&1; then bad "mutant SURVIVED: $1" "the suite still passes"; else ok "mutant killed: $1"; fi
  }
  mutant "T1 an expired entry is accepted"            's/if exp < today:/if False:/'
  mutant "T2 no ceiling on the expiry"                's/elif \(exp - today\)\.days > a\.max_days:/elif False:/'
  mutant "T3 a wildcard id is accepted"               's/not ID\.fullmatch\(vid\)/not re.fullmatch(r"[A-Za-z0-9*-]+", vid)/'
  mutant "T4 a blank statement is accepted"           's/or not stmt\.strip\(\):/or False:/'
  mutant "T5 extra entry keys are accepted"           's/or set\(e\) != ENTRY_KEYS:/or not ENTRY_KEYS <= set(e):/'
  mutant "T6 duplicate keys are kept, not refused"    's/raise yaml\.constructor\.ConstructorError\(None, None, f"duplicate key \{key!r\}", k\.start_mark\)/pass/'
  mutant "T7 the plain format is accepted"            's/if not re\.search\(r"\\\.ya\?ml\$", p\):/if False:/'
  mutant "T8 a symlink is followed"                   's/if os\.path\.islink\(p\) or not os\.path\.isfile\(p\):/if not os.path.isfile(p):/'
  mutant "T9 a fixed CVE is accepted for a built image" 's/            if e\["id"\] in fixed:/            if False:/'
  # the refusal step, mutated in a copy of action.yml
  cp "$act" "$tmp/a.yml"; perl -0pi -e 's/        if \[ -n "\$found" \]; then/        if false; then/' "$tmp/a.yml"
  if cmp -s "$act" "$tmp/a.yml"; then bad "mutant T10" "NO-OP"; elif bash "$0" "$chk" "$tmp/a.yml" > "$tmp/mout" 2>&1; then bad "mutant SURVIVED: T10 the workspace refusal is off" "suite passed"; else ok "mutant killed: T10 the workspace refusal is off"; fi
fi

printf '\ntrivyignore: %s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
