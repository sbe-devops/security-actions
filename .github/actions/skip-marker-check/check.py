#!/usr/bin/env python3
"""skip-marker-check: fail when a PR would land a CI-skip marker on the default branch.

WHY. A squash merge's commit message is the PR TITLE (plus " (#N)") and, depending on the
repo's setting, the PR BODY or the PR's COMMIT MESSAGES. GitHub skips every push- and
pull_request-triggered workflow for a head commit whose message carries one of its skip
markers. On 2026-11-29 tf-workflows' squash 3783cc4 (#17) ran no CI and no Release
Drafter on main, because the PR title quoted the marker it was about. On an infra repo the
same thing silently skips an apply.

INPUT (all text is data, read from files; never interpolated into a shell):
  --title FILE     the PR title
  --body FILE      the PR body (may be empty)
  --commits FILE   optional: the PR's commit messages as a JSON array of strings

OUTPUT: one ::error per hit, naming where it is (title / body / commit <sha>) and the line.
Exit 1 on any hit, 0 on none, 2 on bad input.

MATCHING is deliberately wider than GitHub's (case-insensitive, any surrounding text): a
loud false alarm costs a title edit; a miss costs a skipped apply.
"""
import argparse
import json
import re
import sys

# GitHub: "[skip ci]", "[ci skip]", "[no ci]", "[skip actions]", "[actions skip]" anywhere
# in the message, or a "skip-checks:true" / "skip-checks: true" trailer line.
# https://docs.github.com/en/actions/managing-workflow-runs-and-deployments/managing-workflow-runs/skipping-workflow-runs
BRACKET = re.compile(r"\[(skip ci|ci skip|no ci|skip actions|actions skip)\]", re.IGNORECASE)
TRAILER = re.compile(r"^\s*skip-checks:\s*true\b", re.IGNORECASE | re.MULTILINE)


def hits(text):
    """Yield (line_no, line, marker) for every marker in text."""
    for n, line in enumerate(text.splitlines(), 1):
        for m in BRACKET.finditer(line):
            yield n, line, m.group(0)
        if TRAILER.match(line):
            yield n, line, "skip-checks: true"


def esc(s):
    # A workflow command's message must not carry raw newlines or a % sequence it would decode.
    return s.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--title", required=True)
    ap.add_argument("--body", required=True)
    ap.add_argument("--commits")
    a = ap.parse_args()

    try:
        with open(a.title, encoding="utf-8") as f:
            title = f.read()
        with open(a.body, encoding="utf-8") as f:
            body = f.read()
        commits = []
        if a.commits:
            with open(a.commits, encoding="utf-8") as f:
                commits = json.load(f)
            if not isinstance(commits, list) or not all(
                isinstance(c, dict) and isinstance(c.get("sha"), str) and isinstance(c.get("message"), str)
                for c in commits
            ):
                raise ValueError("--commits must be a JSON array of {sha, message}")
    except (OSError, ValueError) as e:
        print(f"::error title=skip-marker-check::bad input: {esc(str(e))}")
        return 2

    if not title.strip():
        # An empty title means the event carried none: refuse rather than pass on nothing.
        print("::error title=skip-marker-check::the PR title is empty; is this a pull_request event?")
        return 2

    sources = [("the PR title", title), ("the PR body", body)]
    sources += [(f"commit {c['sha'][:12]}", c["message"]) for c in commits]

    found = 0
    for where, text in sources:
        for n, line, marker in hits(text):
            found += 1
            print(f"::error title=CI-skip marker in {where}::line {n} carries '{esc(marker)}': {esc(line.strip()[:200])}")

    checked = f"title, body and {len(commits)} commit message(s)" if a.commits else "title and body"
    if found:
        print(
            f"::error title=skip-marker-check::{found} CI-skip marker(s). A squash merge copies the title, and "
            "the body or the commit messages, into main's commit, and GitHub then skips every workflow on it. "
            "Reword it (e.g. 'CI-skip marker'), or set allow: true if skipping CI on main is intended."
        )
        return 1
    print(f"skip-marker-check: no CI-skip marker in the {checked}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
