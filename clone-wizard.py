#!/usr/bin/env python3
"""Clone Wizard 1.1: portable Python 3 implementation (standard library only).

Compatible with Linux, macOS and Windows. For frozen executables, resources
are resolved relative to the executable, not PyInstaller's temporary directory.
"""
from __future__ import annotations

import argparse
import base64
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

WIZARD_VERSION = "1.1.1"
MASTER_VERSION = "1.3.0"
MASTER_BINARY = "clone-master-win.exe" if os.name == "nt" else "clone-master-linux"
PROJECTS = ("GRUDZDGOS", "MAINSTR", "GENXPON")
OPCOS = ("MEO", "SFR", "TELEVES", "GENERIC", "AUS", "ADO", "CBB", "HOT", "OMT", "MSS")
ISSUE_TYPES = ("Bug", "Story", "InternalReq", "Sub-Task", "All")
ISSUE_STATUSES = ("Resolved", "Review", "Other", "All")


def fail(message: str) -> None:
    raise WizardError(message)


class WizardError(Exception):
    pass


def base_directory() -> Path:
    # Works both as .py and as a PyInstaller/Nuitka frozen executable.
    return Path(sys.executable if getattr(sys, "frozen", False) else __file__).resolve().parent


def versions() -> None:
    print(f"Clone Wizard version : {WIZARD_VERSION}\nClone Master version : {MASTER_VERSION}")


def arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Generate Jira clone targets and optionally run Clone Master.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog="Single: --issue and optional --filter-*; bulk: --bulk-issue-type and --bulk-issue-status.\n"
               "Bulk requires one destination version. All issue types excludes Sub-Task.\n"
               "Credentials: clones-project-v1.3.0/.env (JIRA_BASE, JIRA_USER, JIRA_TOKEN).",
    )
    parser.add_argument("--version", action="store_true", help="Print Wizard and Clone Master versions (standalone)")
    parser.add_argument("--show-targets", action="store_true", help="Display available targets (standalone)")
    parser.add_argument("--orig-issue-version", default="")
    parser.add_argument("--target-version", default="")
    parser.add_argument("--orig-target", default="")
    parser.add_argument("--issue", default="")
    parser.add_argument("--filter-opco", default="")
    parser.add_argument("--filter-project", default="")
    parser.add_argument("--filter-model", default="")
    parser.add_argument("--bulk", action="store_true")
    parser.add_argument("--bulk-issue-type", choices=ISSUE_TYPES)
    parser.add_argument("--bulk-issue-status", choices=ISSUE_STATUSES)
    parser.add_argument("--copy-status", action="store_true")
    parser.add_argument("--copy-comments", action="store_true")
    parser.add_argument("--dry-run", action="store_true")
    if not argv:
        parser.print_help()
        fail("Missing required parameters")
    # Match the shell's exclusive informational commands.
    if "--version" in argv and len(argv) != 1:
        fail("--version must be used exclusively")
    if ("--help" in argv or "-h" in argv) and len(argv) != 1:
        fail("--help must be used exclusively")
    if "--show-targets" in argv and len(argv) != 1:
        fail("--show-targets must be used exclusively")
    # argparse does not reject repeated options by default.
    for flag in ("--bulk", "--copy-status", "--copy-comments", "--dry-run", "--show-targets"):
        if argv.count(flag) > 1:
            fail(f"Duplicate {flag}")
    return parser.parse_args(argv)


def read_master(path: Path) -> dict:
    if not path.is_file():
        fail(f"JSON file not found: {path}")
    try:
        data = json.loads(path.read_text(encoding="utf-8-sig"))
    except (ValueError, OSError) as exc:
        fail(f"Invalid master_targets.json: {exc}")
    if not isinstance(data, dict) or not isinstance(data.get("versions"), list):
        fail("Invalid master_targets.json: versions must be an array")
    return data


def version_key(value: str) -> tuple[int, ...]:
    # jq's sort_by(split(".") | map(tonumber? // 0)) behavior.
    return tuple(int(part) if re.fullmatch(r"[+-]?\d+", part) else 0 for part in str(value).split("."))


def show_targets(data: dict) -> None:
    rows = []
    for version in data["versions"]:
        for target in version.get("active_targets", []):
            rows.append((str(version.get("project", "")), str(version.get("name", "")),
                         str(target.get("platform", "")), str(target.get("opco", "")),
                         str(target.get("modelName", "")), str(target.get("modelNameExtra1") or "")))
    rows.sort(key=lambda r: (r[0], version_key(r[1]), r[3], r[4]))
    headers = ("PROJECT", "VERSION", "PLATFORM", "OPCO", "MODEL", "MODEL_EXTRA1")
    widths = [max(len(h), *(len(row[i]) for row in rows)) for i, h in enumerate(headers)]
    width = max(80, sum(widths) + 5)
    def bar(char: str) -> None:
        print(char * width)
    def row(values: tuple[str, ...]) -> None:
        print(" ".join(value.ljust(w) for value, w in zip(values, widths)))
    print()
    bar("="); print(" Master Targets Information"); bar("=")
    print(f"\nVersion      : {data.get('master_file_version', 'null')}\n"
          f"Last Updated : {data.get('master_file_updated', 'null')}\n")
    bar("="); print(" Available Targets"); bar("="); print()
    row(headers); bar("=")
    previous = None
    for item in rows:
        if previous:
            if item[0] != previous[0]: bar("=")
            elif item[1] != previous[1]: bar("-")
        row(item)
        previous = item
    bar("=")


def validate(args: argparse.Namespace, data: dict) -> tuple[list[str], str, str, str, str]:
    if not all((args.orig_issue_version, args.target_version, args.orig_target)):
        fail("Missing required parameters")
    if args.target_version.startswith(",") or args.target_version.endswith(",") or ",," in args.target_version:
        fail("Invalid --target-version format")
    dest_versions = args.target_version.split(",")
    if len(set(dest_versions)) != len(dest_versions):
        fail("Duplicate target versions")
    if not re.fullmatch(r"[^,]+,[^,]+,[^,]+", args.orig_target):
        fail("Expected --orig-target PLATFORM,OPCO,MODEL")
    platform, opco, model = args.orig_target.split(",")
    if args.bulk:
        if any((args.issue, args.filter_opco, args.filter_project, args.filter_model)):
            fail("--issue and --filter-* are not allowed in bulk mode")
        if not args.bulk_issue_type or not args.bulk_issue_status:
            fail("Bulk mode requires --bulk-issue-type and --bulk-issue-status")
        if len(dest_versions) != 1:
            fail("Bulk mode accepts exactly one --target-version")
    else:
        if args.bulk_issue_type or args.bulk_issue_status:
            fail("--bulk-issue-type and --bulk-issue-status require --bulk")
        if not re.fullmatch(r"(?:GRUDZDGOS|MAINSTR|GENXPON)-[1-9][0-9]*", args.issue):
            fail(f"Invalid issue: {args.issue}")
        if args.filter_opco and args.filter_opco not in OPCOS:
            fail(f"Invalid --filter-opco: {args.filter_opco}")
        if args.filter_project and args.filter_project not in PROJECTS:
            fail(f"Invalid --filter-project: {args.filter_project}")
    match_version = dest_versions[0] if args.bulk else args.orig_issue_version
    matching = [str(v.get("project", "")) for v in data["versions"] if v.get("name") == match_version
                for t in v.get("active_targets", []) if
                t.get("platform") == platform and t.get("opco") == opco and t.get("modelName") == model]
    if not matching:
        if args.bulk:
            fail(f"Original target '{args.orig_target}' not found under target version '{args.target_version}'")
        fail(f"Original target '{args.orig_target}' not found under version '{args.orig_issue_version}'")
    projects = set(matching)
    if args.bulk and len(projects) != 1:
        fail(f"Original target '{args.orig_target}' matches multiple projects under target version '{args.target_version}'")
    for dest in dest_versions:
        if not any(v.get("name") == dest for v in data["versions"]):
            fail(f"Version '{dest}' not found")
    return dest_versions, platform, opco, model, next(iter(projects)) if args.bulk else ""


def load_env(path: Path) -> dict[str, str]:
    if not path.is_file():
        fail(f".env file not found: {path}")
    values = {}
    # Read dotenv without shell execution; support common KEY=VALUE and quotes.
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        key, sep, value = line.partition("=")
        if not sep:
            continue
        key = key.strip()
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            continue
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in ("'", '"'):
            value = value[1:-1]
        elif " #" in value:
            value = value.split(" #", 1)[0].rstrip()
        values[key] = value.strip()
    values = {key: values.get(key, os.environ.get(key, "")).strip() for key in ("JIRA_BASE", "JIRA_USER", "JIRA_TOKEN")}
    values["JIRA_BASE"] = values["JIRA_BASE"].rstrip("/")
    if not values["JIRA_BASE"].startswith(("https://", "http://")):
        fail("Invalid JIRA_BASE: expected http(s) URL")
    if not values["JIRA_USER"] or not values["JIRA_TOKEN"]:
        fail("Missing JIRA_USER or JIRA_TOKEN in .env")
    return values


def jira_get(env: dict[str, str], endpoint: str, params: dict[str, str]) -> dict:
    query = urllib.parse.urlencode(params)
    url = f"{env['JIRA_BASE']}{endpoint}?{query}"
    auth = base64.b64encode(f"{env['JIRA_USER']}:{env['JIRA_TOKEN']}".encode()).decode("ascii")
    request = urllib.request.Request(url, headers={"Authorization": f"Basic {auth}", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            result = json.load(response)
    except (urllib.error.HTTPError, urllib.error.URLError, TimeoutError, ValueError) as exc:
        fail(f"Jira request failed: {getattr(exc, 'code', str(exc))}")
    if not isinstance(result, dict):
        fail("Unexpected Jira response")
    return result


def jql_quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def browser_url(base: str, jql: str) -> str:
    return f"{base.rstrip('/')}/issues/?jql={urllib.parse.quote(jql, safe='')}"


def bulk_jql(args: argparse.Namespace, project: str, platform: str, opco: str, model: str,
             version: str | None = None) -> str:
    jql = f"project = {jql_quote(project)} AND fixVersion = {jql_quote(version or args.orig_issue_version)}"
    if args.bulk_issue_type == "All":
        jql += ' AND issuetype IN ("Bug", "Story", "Internal Requirement")'
    else:
        issue_type = "Internal Requirement" if args.bulk_issue_type == "InternalReq" else args.bulk_issue_type
        jql += f" AND issuetype = {jql_quote(issue_type)}"
    jql += " AND status NOT IN (Closed, Rejected)"
    if args.bulk_issue_status == "Resolved": jql += ' AND status = "Resolved"'
    elif args.bulk_issue_status == "Review": jql += ' AND status = "Under Review"'
    elif args.bulk_issue_status == "Other": jql += ' AND status NOT IN (Resolved, "Under Review")'
    for label in (platform, opco, model):
        jql += f" AND labels = {jql_quote(label)}"
    return jql + " ORDER BY key ASC"


def get_bulk_issues(env: dict[str, str], jql: str) -> list[dict]:
    issues = []
    token = ""
    seen_tokens = set()
    while True:
        params = {"jql": jql, "fields": "summary,issuetype,subtasks", "maxResults": "100"}
        if token:
            params["nextPageToken"] = token
        response = jira_get(env, "/rest/api/3/search/jql", params)
        batch = response.get("issues")
        if not isinstance(batch, list):
            fail(f"Unexpected Jira response: {response.get('errorMessages', response.get('message', 'missing issues'))}")
        issues.extend(batch)
        token = response.get("nextPageToken") or ""
        if not token:
            break
        if token in seen_tokens:
            fail("Jira pagination returned a repeated nextPageToken")
        seen_tokens.add(token)
    return issues


def issue_fields(issue: dict) -> tuple[str, str, str, list]:
    fields = issue.get("fields") or {}
    return (str(issue.get("key", "")), str(fields.get("summary") or ""),
            str((fields.get("issuetype") or {}).get("name") or "Unknown"), fields.get("subtasks") or [])


def print_issue(issue: dict) -> int:
    key, summary, kind, subtasks = issue_fields(issue)
    print(f"{key} {summary} | Type: {kind}" + (f" | Sub-Tasks: {len(subtasks)}" if subtasks else ""))
    for subtask in subtasks:
        print(f"    - {subtask.get('key', '')} {(subtask.get('fields') or {}).get('summary') or ''}")
    return len(subtasks)


def generate_targets(data: dict, args: argparse.Namespace, destinations: list[str],
                     platform: str, opco: str, model: str, project: str) -> list[dict]:
    targets = []
    filter_opco = args.filter_opco or (opco if args.bulk else "")
    filter_model = args.filter_model or (model if args.bulk else "")
    for destination in destinations:
        for version in data["versions"]:
            if version.get("name") != destination:
                continue
            if args.filter_project and version.get("project") != args.filter_project:
                continue
            if project and version.get("project") != project:
                continue
            for target in version.get("active_targets", []):
                if filter_opco and target.get("opco") != filter_opco:
                    continue
                if filter_model and target.get("modelName") != filter_model:
                    continue
                if (destination == args.orig_issue_version and target.get("platform") == platform
                        and target.get("opco") == opco and target.get("modelName") == model):
                    continue
                labels = [target.get(name) for name in ("platform", "opco", "modelName", "modelNameExtra1")]
                targets.append({"project": version.get("project"), "fixVersions": [destination],
                                "affectsVersions": [destination],
                                "labels": [label for label in labels if label is not None and label != ""],
                                "linkType": "Cloners"})
    return targets


def run_clone(issue: str, targets: list[dict], args: argparse.Namespace,
              output: Path, master_dir: Path) -> int:
    if not targets:
        print(f"INFO: No clone targets for {issue}")
        return 0
    output.write_text(json.dumps(targets, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"Preparing {len(targets)} clone targets for {issue}")
    for target in targets:
        print(f"  {target['project']} {target['fixVersions'][0]}: {','.join(map(str, target['labels']))}")
    if args.dry_run:
        print(f"Created {output}")
        print("Dry-run: Clone Master skipped.")
        return 0
    binary = master_dir / MASTER_BINARY
    if not master_dir.is_dir():
        fail(f"Clone Master directory missing: {master_dir}")
    if not binary.is_file():
        fail(f"Clone Master binary missing: {binary}")
    if os.name != "nt" and not os.access(binary, os.X_OK):
        fail(f"Clone Master binary is not executable: {binary}")
    shutil.move(str(output), str(master_dir / "targets.json"))
    command = [str(binary), issue]
    if args.copy_status: command.append("--copy-status")
    if args.copy_comments: command.append("--copy-comments")
    try:
        subprocess.run(command, cwd=master_dir, check=True)
    except (OSError, subprocess.CalledProcessError) as exc:
        fail(f"Clone Master failed for {issue}: {exc}")
    print(f"Clone Master Done: {issue}")
    return len(targets)


def main(argv: list[str] | None = None) -> int:
    args = arguments(sys.argv[1:] if argv is None else argv)
    if args.version:
        versions()
        return 0
    versions()
    root = base_directory()
    data = read_master(root / "master_targets.json")
    if args.show_targets:
        show_targets(data)
        return 0
    destinations, platform, opco, model, project = validate(args, data)
    master_dir = root / f"clones-project-v{MASTER_VERSION}"
    env = load_env(master_dir / ".env")
    issues = []
    if args.bulk:
        jql = bulk_jql(args, project, platform, opco, model)
        print(f"Jira JQL: {jql}")
        print(f"Jira browser URL: {browser_url(env['JIRA_BASE'], jql)}")
        issues = get_bulk_issues(env, jql)
        print("\n" + "=" * 72 + "\n Bulk Clone Summary\n" + "=" * 72)
        print(f"Original version : {args.orig_issue_version}\nTarget version   : {args.target_version}\n"
              f"Project          : {project}\nOriginal target  : {args.orig_target}")
        print("-" * 72 + "\nIssues to clone (key, summary, type and subtasks):")
        subtask_count = sum(print_issue(issue) for issue in issues)
        print(f"Total issues: {len(issues)}\nTotal sub-tasks: {subtask_count}")
        if args.dry_run:
            print("Dry-run: no clone operations performed.")
            return 0
        if not issues:
            print("No issues found.")
            return 0
    else:
        issue = jira_get(env, f"/rest/api/3/issue/{urllib.parse.quote(args.issue, safe='')}",
                         {"fields": "summary,issuetype,subtasks"})
        key, summary, kind, subtasks = issue_fields(issue)
        if not summary:
            fail(f"Invalid Jira issue response for {args.issue}: missing summary")
        if kind == "Unknown":
            fail(f"Invalid Jira issue response for {args.issue}: missing issue type")
        issue["key"] = args.issue
        issues = [issue]
    total = 0
    for issue in issues:
        key, _, _, _ = issue_fields(issue)
        if args.bulk:
            print(f"Processing issue: {key}")
        else:
            print("Processing issue: ", end="")
            print_issue(issue)
        targets = generate_targets(data, args, destinations, platform, opco, model, project)
        total += run_clone(key, targets, args, root / "targets.json", master_dir)
    if not args.dry_run:
        if args.bulk:
            result_jql = bulk_jql(args, project, platform, opco, model, destinations[0])
            print(f"Cloned issues browser URL: {browser_url(env['JIRA_BASE'], result_jql)}")
        elif total:
            summary = issue_fields(issues[0])[1]
            # JSON-escaped string is valid JQL quoted text, including printable ASCII.
            result_jql = f"summary ~ {json.dumps(summary, ensure_ascii=False)} ORDER BY key DESC"
            print(f"Cloned issues browser URL: {browser_url(env['JIRA_BASE'], result_jql)}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except WizardError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
    except (OSError, ValueError, TypeError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
