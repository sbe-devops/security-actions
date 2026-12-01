#!/usr/bin/env python3
"""check_ignore.py <ignore file> [--today YYYY-MM-DD] [--max-days N]: refuse anything but a narrow, dated,
reasoned Trivy YAML ignore file, BEFORE Trivy reads it.

A suppression is a decision with an owner and an end date (the fleet rule: a CVE with NO fixed release may be
suppressed by ID, with a reason and an expiry; a fixed one is rolled forward, never ignored). So the only
accepted shape is Trivy's YAML ignore format with, per entry:
    vulnerabilities:
      - id: CVE-2026-78661            # exact: CVE-YYYY-NNNN… or GHSA-xxxx-xxxx-xxxx, never a pattern
        statement: why, and what ends it   # non-empty
        expired_at: 2026-12-31        # a date, not in the past, at most --max-days (90) ahead
and NOTHING else (no other top-level key, no other entry key, no duplicate key, no duplicate id).

Trivy itself stops applying an entry once expired_at has passed, so a stale suppression fails the scan again
on its own; this check refuses an already-expired entry outright, so the file is cleaned up rather than
silently inert. Exit 1 with one ::error per problem; 0 when the file is acceptable.
"""
import argparse
import datetime
import json
import os
import re
import sys

import yaml

ID = re.compile(r"(CVE-[0-9]{4}-[0-9]{4,}|GHSA(-[23456789cfghjmpqrvwx]{4}){3})")
ENTRY_KEYS = {"id", "statement", "expired_at"}


class Strict(yaml.SafeLoader):
    """SafeLoader that refuses a duplicate mapping key (PyYAML otherwise keeps the last one)."""


def _mapping(loader, node, deep=False):
    seen = set()
    for k, _ in node.value:
        key = loader.construct_object(k, deep=deep)
        if key in seen:
            raise yaml.constructor.ConstructorError(None, None, f"duplicate key {key!r}", k.start_mark)
        seen.add(key)
    return loader.construct_mapping(node, deep)


Strict.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, _mapping)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path")
    ap.add_argument("--today")
    ap.add_argument("--max-days", type=int, default=90)
    ap.add_argument("--fixed-from", help="a Trivy JSON result of THIS image with no ignores applied: an entry whose "
                    "id has a FixedVersion there is refused (an image WE build rolls forward, never ignores a fix)")
    a = ap.parse_args()
    errors = []

    def err(msg):
        errors.append(msg)
        print(f"::error title=trivyignore::{msg}")

    p = a.path
    if os.path.isabs(p) or ".." in p.replace("\\", "/").split("/"):
        err(f"{p}: must be a relative path inside the workspace")
        return 1
    if not re.search(r"\.ya?ml$", p):
        err(f"{p}: must be Trivy's YAML ignore format (.yaml / .yml): only it carries an expiry per entry")
        return 1
    if os.path.islink(p) or not os.path.isfile(p):
        err(f"{p}: not a regular file")
        return 1
    try:
        today = datetime.date.fromisoformat(a.today) if a.today else datetime.datetime.now(datetime.timezone.utc).date()
        doc = yaml.load(open(p, encoding="utf-8"), Loader=Strict)
    except (OSError, ValueError, yaml.YAMLError) as e:
        err(f"{p}: unreadable: {e}")
        return 1

    if not isinstance(doc, dict) or set(doc) != {"vulnerabilities"}:
        err(f"{p}: the only top-level key is vulnerabilities: (got {sorted(doc) if isinstance(doc, dict) else type(doc).__name__})")
        return 1
    vulns = doc["vulnerabilities"]
    if not isinstance(vulns, list) or not vulns:
        err(f"{p}: vulnerabilities: must be a non-empty list")
        return 1
    seen = set()
    for i, e in enumerate(vulns):
        where = f"{p}: vulnerabilities[{i}]"
        if not isinstance(e, dict) or set(e) != ENTRY_KEYS:
            err(f"{where}: must be exactly {{id, statement, expired_at}} (got {sorted(e) if isinstance(e, dict) else type(e).__name__})")
            continue
        vid, stmt, exp = e["id"], e["statement"], e["expired_at"]
        if not isinstance(vid, str) or not ID.fullmatch(vid):
            err(f"{where}: id {vid!r} is not an exact CVE-YYYY-NNNN or GHSA-xxxx-xxxx-xxxx")
        elif vid in seen:
            err(f"{where}: id {vid} is listed twice")
        else:
            seen.add(vid)
        if not isinstance(stmt, str) or not stmt.strip():
            err(f"{where}: statement must say why, and what ends it")
        # YAML reads an unquoted 2026-12-31 as a date; a quoted one arrives as a string. Accept both, nothing else.
        if isinstance(exp, str):
            try:
                exp = datetime.date.fromisoformat(exp)
            except ValueError:
                exp = None
        if not isinstance(exp, datetime.date) or isinstance(exp, datetime.datetime):
            err(f"{where}: expired_at must be a date (YYYY-MM-DD)")
            continue
        if exp < today:
            err(f"{where}: {vid} expired on {exp}: the suppression has lapsed. Roll the image forward, or re-decide and re-date it")
        elif (exp - today).days > a.max_days:
            err(f"{where}: {vid} expires {exp}, more than {a.max_days} days out: a suppression is short by design")
    if a.fixed_from and not errors:
        try:
            res = json.load(open(a.fixed_from, encoding="utf-8"))
        except (OSError, ValueError) as e:
            err(f"{a.fixed_from}: unreadable scan result: {e}")
            return 1
        fixed = {}
        for r in res.get("Results") or []:
            for v in r.get("Vulnerabilities") or []:
                if v.get("FixedVersion"):
                    fixed.setdefault(v.get("VulnerabilityID"), f"{v.get('PkgName')} {v.get('FixedVersion')}")
        for i, e in enumerate(vulns):
            if e["id"] in fixed:
                err(f"{p}: vulnerabilities[{i}]: {e['id']} has a FIXED version in this image ({fixed[e['id']]}): an image we "
                    f"build rolls forward to it, it never ignores a fixed CVE (artifact-origin: built)")
    if errors:
        return 1
    print(f"trivyignore: {len(vulns)} suppression(s), each exact, reasoned and dated (latest expiry "
          f"{max(datetime.date.fromisoformat(str(v['expired_at'])) for v in vulns)})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
