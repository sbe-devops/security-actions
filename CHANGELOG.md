# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

### Fixed

- **Tests: the three mutation harnesses no longer pass on nothing** (PROOF on #19). `mutate-workflow-lint.sh`, `mutate-pins.sh` and `mutate-skip-marker-check.sh` had no control run, so a gate that failed for any other reason (a missing zizmor, a broken `python3`) "killed" every mutant, and the harness exited 0. Each now runs its unmutated gate first and exits 2 if that fails. Measured both ways: with the tool broken, the old harnesses report 17/17, 18/18 and 7/7 killed with rc 0; the new ones exit 2 at the control. Healthy, they still pass.

## [0.9.0] - 2026-12-16

### Removed

- **`pins`: the `token` input** (INFRA on #17). It was the only way to hand the issue step a broader token than `issues: write`. The step now uses the job's own `GITHUB_TOKEN`, scoped by the caller's `permissions:` block. A caller that still passes `token:` gets GitHub's "unexpected input" warning, and the value is ignored. Test I2, mutant A4.

## [0.8.0] - 2026-12-15

### Added

- **`pins`: every `uses` pinned so it can't move** (CE-2026-12-14-03, the tj-actions/changed-files tag hijack). This is the check reviewed in container-workflows#27 (PROOF + INFRA ✅ @ `81b6da7`), made one shared implementation (ADR-0042), plus the follow-up fixes:
  - a **duplicate key** is refused (PyYAML kept the last);
  - **`./` in a reusable (`workflow_call`) workflow** is refused (it resolves in the caller's checkout);
  - a local ref with a **`..` segment** is refused;
  - an opt-in `issue-on-failure` routes a red **scheduled** run to a tracking issue (never any other event);
  - both Python calls run isolated (`-I`), so a `yaml.py` planted in the checked-out repo is never imported (PROOF, measured).
  - Tests: `tests/pins.sh` (27 cases), `tests/mutate-pins.sh` (18 mutants). The `pins` CI job runs the action on this repo itself.

### Security

- **`attest`: the SBOM file must be exactly ONE JSON value** (INFRA's second review of #10, 12-07). `jq -e` judges only the last value in a file, so a credential object followed by a CycloneDX object passed the "is an SBOM" check and would have been published whole. The check now slurps (`jq -s`) and requires `length == 1`. An empty file is refused too.
  - **Tests:** a two-value file (a credential, then an object carrying both formats' markers) and an empty file are refused for both types. A mutant that reverts to judging only the last value lets the two-value file pass as both types.

- **`attest` no longer accepts `sbom-type: spdx`, and the SBOM file must be an SBOM** (PROOF on #10, 12-07). cosign wraps an `spdx` (tag-value) predicate as raw text with no parse, so any text file under `RUNNER_TEMP` or `GITHUB_WORKSPACE` (`.git/config`, a step's exported env) could be published to the registry and Rekor's public log. No SBE caller sets `sbom-type`; the `sbom` action never makes tag-value.
  - **Allowed types:** `cyclonedx` (default) and `spdxjson`. **Breaking only for a caller passing `spdx`**, and none does.
  - **Content check:** the file must be a JSON object with `bomFormat: CycloneDX` or `spdxVersion: SPDX-…` matching the type. This also refuses a JSON credential inside the job's dirs (a cloud auth action's key file), which the JSON-parsing types would otherwise publish.
  - **Attest uses the checked path:** "Check inputs" hands its resolved path to "Attest SBOM" through a step output, so the file attested is the one checked, not the input re-resolved after cosign-installer runs.
  - **Tests:** `tests/input-injection.sh` refuses 4 credential canaries for both types and each wrong-format file, plus two mutants (content check removed: all 4 pass; `spdx` re-allowed: the type check passes it).

### Changed

- **Node.js 24 inventory (ORCA 12-07): every action this repo runs or ships is already on node24** (checkout v5.0.0/v7.0.1, setup-go v7.0.0, anchore/sbom-action v0, read from each `action.yml` at its pin; trivy-action and cosign-installer are composite, and trivy-action's nested actions are node24 too). The one node20 pin was the `fail-github-script` workflow-lint fixture (github-script v7.0.1), which is linted, never run. It's now v9.0.0, and the fixture still fails on `template-injection` (28/28 fixtures pass).

### Added

- **`scan`: a `trivyignore` input, which suppresses a CVE with no fixed release by ID, with a reason and an expiry** (a fleet capability, ORCA 2026-12-01; first used for external-dns's CVE-2026-78661).
  - **The format:** only Trivy's YAML ignore format, each entry exactly `{id, statement, expired_at}`.
  - **The id:** an exact CVE or GHSA, never a pattern.
  - **The expiry:** a date, not in the past, at most 90 days out.
  - **Refused before Trivy runs** (`check_ignore.py`): any other key, a duplicate key or id, a blank statement, the plain `.trivyignore` format, a symlink, a path leaving the workspace.
  - **Trivy stops applying** an entry once it's expired (trivy-action passes the one YAML file as `TRIVY_IGNOREFILE`, never concatenated).
  - **`artifact-origin: built|third_party`** (default `built`, set by the library workflow): for a built image, a pre-pass scan refuses any entry whose CVE has a fixed version in it (roll forward). A third-party mirror may ignore one whose fix no upstream release ships.
- **Security, a pre-existing hole: Trivy applied an unchecked workspace `./.trivyignore` by default** (trivy-action sets `TRIVY_IGNOREFILE` only when given a file), so a PR adding one silenced the required scan, secrets included (PROOF on #13). `scan` now refuses any `.trivyignore*` in the workspace, and pins `TRIVY_IGNOREFILE` to an empty file when there's no input (a missing one is fatal to Trivy).
  - **The same class, `trivy.yaml` and `trivy-secret.yaml`** (Trivy's default `--config` / `--secret-config`, read from the workspace): a PR-added `trivy.yaml` with `scanners: [secret]` emptied the scan (PROOF and ORCA on #13). Both are refused at the root, the lock-1 match is now case-insensitive, and `TRIVY_CONFIG`, `TRIVY_SECRET_CONFIG`, `TRIVY_SCANNERS`, `TRIVY_IGNORE_POLICY`, `TRIVY_SKIP_DIRS` and `TRIVY_SKIP_FILES` are pinned on both Trivy steps. Live tests cover a planted `trivy.yaml` and a calling job's hostile `TRIVY_*` env; both must still fail the vulnerable fixture.
  - **Tests:** `tests/trivyignore.sh` (37 cases + 10 mutants). `scan-ignore` runs live on the vulnerable fixture: every id ignored passes as `third_party`; all-but-one fails; the same file as `built` is refused; a planted plain `.trivyignore` with no input is refused.
- **`skip-marker-check`: a PR can't land a CI-skip marker on the default branch** (ORCA,
  2026-11-29, after VERIFY found tf-workflows' squash `3783cc4` ran no workflow).
  - **What it checks:** the PR title, body and commit messages, all of which a squash merge
    can copy into main's commit, for GitHub's five bracketed markers (case-insensitive) and a
    `skip-checks: true` trailer.
  - **Opt-outs:** `allow: "true"` (exactly) and `commits: "false"` (exactly).
  - **Refused:** a non-PR event, and an empty title.
  - **Tests:** 31 cases (`tests/skip-marker-check.sh`, including the action's own step against a
    stub gh) and 7 mutants, plus this repo's CI checking its own PRs with it.
- **`workflow-lint`: the gate that no `${{ }}` expression is pasted into anything that runs,**
  whoever controls it (ORCA ruling 2026-11-14, after GITOPS's zizmor/actionlint evaluation,
  corp `dc42e3a`).
  - **How:** zizmor 1.32.0 `template-injection` at every severity (pedantic persona, hash-pinned
    install, `--no-config`), actionlint 1.7.12 `[expression]` (its own empty config), and a check
    for `container`/`services` `options`, `docker://` args and unparseable files.
  - **Exceptions:** per-line `-- reason:` ignores only. Blanket configs are refused.
  - **Tests:** 26 fixtures and 14 mutants. This repo's own CI now runs it, which retires
    `tests/no-expr-in-run.py`.

### Security

- **`attest` attached any readable file as a public attestation.** `sbom-file` must now resolve, after symlinks and `..`, to a path under `RUNNER_TEMP` or `GITHUB_WORKSPACE`. A file the job didn't make, such as the `~/.docker/config.json` that hosted runners ship with a login in it, no longer reaches Sigstore's transparency log.
- **`scan` refuses a `trivy-version` that isn't `X.Y.Z`**, before trivy-action downloads anything.
- **`sigstore/cosign-installer` and `anchore/sbom-action` are pinned by commit SHA**, at what `@v3` and `@v0` resolved to on 2026-11-20: v3.9.1 and v0.24.0. Neither version changes.
- **Tests:** `tests/input-injection.sh` covers both new checks, each with a mutant that removes it and must then accept every bad case.

- **`sign` and `attest` pasted their inputs into `run:`** (`${{ inputs.image-ref }}`, `sbom-file`, `sbom-type`).
  - **The effect:** a caller's value became script source, in the caller's push job, beside its OIDC token and registry credentials. Found by GITOPS's sweep after PROOF's container-workflows finding (corp `1a99223`).
  - **Now:**
    - every input reaches its script through `env:`, quoted;
    - a first **Check inputs** step, before cosign is installed, refuses an `image-ref` that isn't `<registry>/<repository>@sha256:<64 hex>`, an `sbom-type` outside `cyclonedx|spdx|spdxjson`, and an `sbom-file` that's empty, option-like, missing or a symlink.
  - **⚠️ Behaviour change:** `image-ref` must be a **digest** reference. A tag is refused. docker-release already passes `<repo>@<digest>`.
  - **Tests:**
    - `tests/no-expr-in-run.py` (workflows and composite actions; 7 at v0.4.0, 0 now);
    - `tests/input-injection.sh` (payloads refused and none run, controls pass, and v0.4.0's step runs one).

---

## [v0.3.0] - 2026-05-07

### Changed

- `scan` action: replaced `aquasecurity/trivy-action` with a direct Trivy binary install,
  eliminating GitHub Actions API telemetry calls made by the third-party action wrapper.

---

## [v0.2.0] - 2026-05-07

### Changed

- `scan` action: simplified to table output only; removed SARIF upload step and the
  `security-events: write` dependency that came with it.

---

## [v0.1.0] - 2026-05-07

### Added

- Initial release: `scan`, `sbom`, `sign`, and `attest` composite actions.
  - `scan` — Trivy CVE scan with configurable severity and exit-code.
  - `sbom` — Syft SBOM generation in CycloneDX, SPDX, or Syft JSON format.
  - `sign` — Cosign keyless image signing via Sigstore/Fulcio.
  - `attest` — Cosign SBOM attestation attached to the image digest.
