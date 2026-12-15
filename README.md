# security-actions

Reusable GitHub composite actions for container image security in CI/CD pipelines. These actions cover vulnerability scanning, SBOM generation, keyless signing, and SBOM attestation. They are designed to be called from release workflows — primarily `sbe-devops/container-workflows` — and are public so any repository can reference them directly.

---

## Pipeline Overview

```
Build
  |
  v
Scan (pre-push)        — fail fast on HIGH/CRITICAL CVEs
  |
  v
SBOM (pre-push)        — generate bill of materials from local image
  |
  v
Push                   — push image to registry, capture digest
  |
  v
Sign (post-push)       — keyless sign the pushed digest via Sigstore
  |
  v
Attest (post-push)     — attach SBOM as a Cosign attestation to the digest
```

Scan and SBOM run against the local image before it is pushed. Sign and Attest require the immutable digest returned by the registry after push.

---

## Actions

| Action | Path | What it does | When it runs |
|--------|------|--------------|--------------|
| `scan` | `.github/actions/scan` | Trivy CVE scan; uploads SARIF to GitHub Security tab | Pre-push |
| `sbom` | `.github/actions/sbom` | Syft SBOM generation (CycloneDX, SPDX, or Syft JSON) | Pre-push |
| `sign` | `.github/actions/sign` | Cosign keyless image signing via Sigstore/Fulcio | Post-push |
| `attest` | `.github/actions/attest` | Cosign SBOM attestation attached to image digest | Post-push |
| `workflow-lint` | `.github/actions/workflow-lint` | Gate: no `${{ }}` pasted into anything that runs (zizmor + actionlint + sinks they miss) | Every PR (required check) |
| `skip-marker-check` | `.github/actions/skip-marker-check` | Gate: no CI-skip marker in a PR's title, body or commits (it would land in main's squash commit) | Every PR (required check) |
| `pins` | `.github/actions/pins` | Gate: every `uses` pinned so it can't move (third-party by commit SHA + `# vX.Y.Z`, SBE by exact tag), checked against upstream | Every PR (required check), plus a weekly run |

---

## Usage

Pin all references to a tag. Never use `@main`.

### scan

```yaml
- name: Scan image for CVEs
  uses: sbe-devops/security-actions/.github/actions/scan@v0.3.0
  with:
    image-ref: ${{ env.IMAGE_NAME }}:${{ env.IMAGE_TAG }}
    severity: HIGH,CRITICAL        # default
    exit-code: "1"                 # default — set "0" to report-only
    ignore-unfixed: "true"         # default
    sarif-file: trivy-results.sarif  # default
```

Requires `security-events: write` to upload SARIF.

`trivy-version` (default `0.70.0`) must be `X.Y.Z` with no leading `v`. Anything else is refused before Trivy is installed.

**`trivyignore` (optional): suppress a CVE that has NO fixed release, by ID, with a reason and an end date.**
A fixed CVE is rolled forward (a new image or chart), never ignored. Pass a path to a **Trivy YAML** ignore
file; anything but this exact shape is refused before Trivy runs:

```yaml
vulnerabilities:
  - id: CVE-2026-78661            # exact CVE-YYYY-NNNN or GHSA-xxxx-xxxx-xxxx; never a pattern
    statement: x/net html DoS; fixed in x/net 0.62.0, no external-dns release with it yet (v0.24.0)
    expired_at: 2026-12-31        # a date, not past, at most 90 days out
```

**`artifact-origin`** (set by the library workflow, never the PR): `built` (default) refuses an entry whose CVE has a **fixed version in the image** (a pre-pass scan reads it): an image we build rolls forward. `third_party` (image-mirror) may name one, when no upstream **release** ships the fix yet, and says so in `statement`. **Nothing in the workspace configures the scan.** Trivy loads three files from its working directory by default: `.trivyignore`, `trivy.yaml` (any flag: scanners, skip-dirs, ignore-policy…) and `trivy-secret.yaml`. The action refuses any `.trivyignore*` anywhere and any `trivy.y(a)ml` / `.trivy.y(a)ml` / `trivy-secret.y(a)ml` at the root, case-insensitively. It also pins `TRIVY_IGNOREFILE`, `TRIVY_CONFIG` and `TRIVY_SECRET_CONFIG` to empty files, `TRIVY_SCANNERS` to `vuln,secret`, and `TRIVY_IGNORE_POLICY` / `TRIVY_SKIP_DIRS` / `TRIVY_SKIP_FILES` to empty, overriding a calling job's env too.

No other keys, no duplicates. **Trivy stops applying an entry once `expired_at` has passed**, so a lapsed
suppression fails the scan again by itself, and this action also refuses an already-expired entry outright,
so the file gets cleaned up instead of silently doing nothing.
### sbom

```yaml
- name: Generate SBOM
  id: sbom
  uses: sbe-devops/security-actions/.github/actions/sbom@v0.3.0
  with:
    image-ref: ${{ env.IMAGE_NAME }}:${{ env.IMAGE_TAG }}
    format: cyclonedx-json   # default — also: spdx-json, syft-json
    output-file: sbom.json   # default
```

Output `sbom-file` contains the path to the generated SBOM and can be passed to `attest`.

### sign

```yaml
- name: Sign image
  uses: sbe-devops/security-actions/.github/actions/sign@v0.3.0
  with:
    image-ref: ${{ env.IMAGE_URI }}@${{ steps.push.outputs.digest }}
```

`image-ref` must include the digest (`@sha256:...`). Requires `id-token: write`.

### attest

```yaml
- name: Attest SBOM
  uses: sbe-devops/security-actions/.github/actions/attest@v0.3.0
  with:
    image-ref: ${{ env.IMAGE_URI }}@${{ steps.push.outputs.digest }}
    sbom-file: ${{ steps.sbom.outputs.sbom-file }}
    sbom-type: cyclonedx   # default — also: spdxjson
```

`image-ref` must include the digest. Requires `id-token: write`.

`sbom-file` must be a regular file under `RUNNER_TEMP` or `GITHUB_WORKSPACE`, after symlinks and `..` are resolved. The SBOM becomes a public attestation, so a file the job didn't make (`~/.docker/config.json`, say) is refused.

The file must also be an SBOM of the declared type: a JSON object with `"bomFormat": "CycloneDX"` (`cyclonedx`) or an `"spdxVersion": "SPDX-…"` (`spdxjson`). That refuses a credential file inside the job's own dirs (`.git/config`, a cloud auth action's JSON key). `spdx` (tag-value) isn't accepted: cosign publishes that predicate as raw text without parsing it. The `sbom` action never produces it.

---

### skip-marker-check

**The gate: a PR can't land a CI-skip marker on the default branch.** A squash merge's commit
message is the PR title plus " (#N)", then the PR body or the PR's commit messages (the repo's
squash setting). GitHub runs **no** push or pull_request workflow on a head commit that carries
one of its skip markers: the bracketed skip-ci, ci-skip, no-ci, skip-actions and actions-skip
markers anywhere, or a `skip-checks: true` trailer. On 2026-11-29 tf-workflows' squash
`3783cc4` (#17) ran no CI and no Release Drafter because its title quoted the marker it was
about. On an infra repo, that silently skips an apply.

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, edited]   # edited: a retitled PR is re-checked
jobs:
  skip-marker-check:
    runs-on: ubuntu-24.04-arm
    timeout-minutes: 5
    permissions:
      contents: read
      pull-requests: read        # to list the PR's commits
    steps:
      - uses: sbe-devops/security-actions/.github/actions/skip-marker-check@vX.Y.Z
```

- **Checked:** the title, the body and every commit message in the PR (the commits endpoint
  returns at most 250). Matching is case-insensitive and anywhere on a line, which is wider than
  GitHub's on purpose: a false alarm costs a title edit.
- **Write it as "CI-skip marker"** in text that talks about the marker.
- **Inputs:** `allow` (exactly `"true"` lets markers through, for a repo that means to skip CI
  on main; anything else checks), `commits` (exactly `"false"` skips commit messages, for a repo
  that squashes with title and body only), `token` (default `github.token`).
- **Refused:** any event but `pull_request`/`pull_request_target`, and an empty title.
- **Not covered:** a merge-commit or rebase merge that GitHub writes from text this check never
  saw, and a title edited in the merge dialog at merge time.

### pins

Fails when any `uses` in the repo can move (CE-2026-12-14-03, the tj-actions/changed-files tag hijack: a tag can be moved to other code, a commit can't).
- **What it reads:** every workflow (`.github/**/*.y?ml`) and every composite `action.y?ml`, as YAML, the way GitHub does. Every mapping is walked for a `uses` key: steps, reusable-workflow jobs, composite steps, in any YAML spelling.
- **Allowed:**
  - a third-party action pinned to a **full commit SHA with a `# vX.Y.Z` comment**;
  - an `sbe-devops/*` action on an **exact `vX.Y.Z` tag** (immutable by org ruleset);
  - a local `./…` ref, except in a reusable workflow.
- **Refused:**
  - a floating tag, a branch, a short SHA, or a SHA without its comment;
  - `docker://`;
  - a local ref with a `..` segment;
  - **`./` in a reusable (`workflow_call`) workflow**, which resolves in the caller's checkout;
  - **a duplicate key** (YAML would otherwise keep only the last);
  - a file that doesn't parse;
  - a tree with no `uses` at all.
- **`resolve`** (on by default): each third-party pin's comment tag is read upstream with `git ls-remote` (annotated tags peeled) and must equal the pinned SHA.

```yaml
jobs:
  pins:
    runs-on: ubuntu-24.04-arm
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@<sha> # vX.Y.Z
        with:
          persist-credentials: false
      - uses: sbe-devops/security-actions/.github/actions/pins@vX.Y.Z
```

**On a schedule** (a tag moved upstream between PRs): add `issue-on-failure: "true"` and `permissions: { contents: read, issues: write }`. A red **scheduled** run then opens one tracking issue, or comments on the open one, so it reaches a reader rather than only the workflow's notification email. The issue is written with the job's own `GITHUB_TOKEN`, so the `permissions:` block is the whole of what that step can do; the action takes no token input. It never opens an issue on any other event (a pull request, a fork's included). Both Python calls run isolated (`-I`), so a `yaml.py` planted in the checked-out repo, or reached through `PYTHONPATH`, is never imported. ⚠️ GitHub disables a scheduled workflow in a public repo after 60 days without repository activity, and the disabling itself notifies no one, so a schedule there needs its own liveness plan.

### workflow-lint

**The gate: no `${{ }}` expression is pasted into anything that runs** (`run:`, `script:`,
`shell:`, `container`/`services` `options`, `docker://` args), whoever controls the value. Only
`env:` passes; read the value as `"$VAR"` / `process.env.X`. This is an allowlist shape that
fails closed, the ORCA ruling of 2026-11-14.

```yaml
jobs:
  lint:
    runs-on: ubuntu-24.04-arm
    timeout-minutes: 15
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@<sha> # v5.0.0
        with:
          persist-credentials: false
      - uses: sbe-devops/security-actions/.github/actions/workflow-lint@vX.Y.Z
```

**Three engines, one verdict:**
- **zizmor 1.32.0, `template-injection`** (`--persona=pedantic --min-severity=informational
  --no-config`): every severity fails, runner-set contexts included. It's installed from PyPI
  with every wheel pinned by sha256 (`zizmor.lock`, the vendor's lock re-checked against PyPI).
- **actionlint 1.7.12, `[expression]` findings** (`go install`, checked against Go's checksum
  database), run with an empty config of ours. This catches a context where GitHub allows none,
  such as `${{ }}` in a custom `shell:`.
- **`lint.py`** covers the two sinks neither tool checks (`container`/`services` `options` and
  `docker://` `args`/`entrypoint`), and refuses any file that doesn't parse as YAML. zizmor skips
  such a file with only a warning.

**Exceptions:** only a per-line `# zizmor: ignore[template-injection] -- reason: <why>`. Each
one is printed as a reviewed exception, and PROOF reviews it in the PR that adds it. **A bare
ignore fails. A repo `zizmor.yml` naming `template-injection`, or an `actionlint.yaml` with
`ignore`, fails**, and neither config is read anyway.

**One actionlint message is dropped:** a literal into a reusable workflow's **string** input
(`dry_run: "true"`), which actionlint 1.7.12 types as bool ignoring the quotes. That's a type
check on a literal, not an expression in a sink. Into any other input type (`count: "abc"` into a
`number`), it still fails.

**Tests:** `tests/workflow-lint.sh` runs 28 fixtures, each as its own git root (the tools find
configs at the git root). `tests/mutate-workflow-lint.sh` runs 17 mutants, one per part of the
gate.

**Making it required:** put the job in the repo's aggregate `gate` job (one that needs every
other job and checks it does), and require `gate` alone. Pin the check to GitHub Actions
(`integration_id` 15368), so no other app can post a passing `gate`:
```
gh api --method POST repos/sbe-devops/<repo>/rulesets --input - <<'JSON'
{"name":"main-pr-required","target":"branch","enforcement":"active",
 "conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},
 "bypass_actors":[],
 "rules":[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,"do_not_enforce_on_create":false,
   "required_status_checks":[{"context":"gate","integration_id":15368}]}}]}
JSON
```
If the repo already has a ruleset, update that one instead (`--method PUT …/rulesets/<id>`).

## Permissions

Set these in the calling job's `permissions` block:

| Action | Required permission |
|--------|---------------------|
| `scan` | `security-events: write` |
| `sbom` | _(none beyond default)_ |
| `sign` | `id-token: write` |
| `attest` | `id-token: write` |
| `pins` | _(none beyond default)_; `issues: write` with `issue-on-failure: "true"` |

`sign` and `attest` use keyless signing via Sigstore/Fulcio. The OIDC token issued by GitHub Actions (`id-token: write`) is exchanged for a short-lived Fulcio certificate; no private key material is stored anywhere. The signing event is recorded in the Sigstore Rekor transparency log.

---

## Versioning

This repository follows [semver](https://semver.org/): `vMAJOR.MINOR.PATCH`. Consumers pin to a release tag — never reference `@main` directly.

```yaml
- uses: sbe-devops/security-actions/.github/actions/scan@v0.3.0
```

To upgrade: update the tag in the `uses:` line and review the release notes for breaking changes.

Releases at [sbe-devops/security-actions/releases](https://github.com/sbe-devops/security-actions/releases). Cutting procedure and **fail-forward** rule are documented in [SBE GitHub Actions standards](https://github.com/sbe-devops/standards/blob/main/github-actions.md#versioning).

---

## References

| Resource | Link |
|----------|------|
| Trivy documentation | https://aquasecurity.github.io/trivy/ |
| Syft / anchore-sbom-action | https://github.com/anchore/sbom-action |
| Cosign / Sigstore | https://docs.sigstore.dev/cosign/overview/ |
| Sigstore Fulcio (CA) | https://github.com/sigstore/fulcio |
| Sigstore Rekor (transparency log) | https://github.com/sigstore/rekor |
| CycloneDX specification | https://cyclonedx.org/specification/overview/ |
| SPDX specification | https://spdx.github.io/spdx-spec/ |
| SARIF specification | https://docs.oasis-open.org/sarif/sarif/v2.1.0/sarif-v2.1.0.html |
| OCI image specification | https://specs.opencontainers.org/image-spec/ |
