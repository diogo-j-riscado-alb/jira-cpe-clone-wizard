# Clone Wizard

**Version 1.1.1** | **Clone Master 1.3.0**

A Bash command-line utility that generates Jira clone destinations from `master_targets.json` and optionally invokes [Clone Master](https://github.com/daria-m-goncalves-alb/jira-clone-master).

## Overview

Clone Wizard automates cloning Jira issues across **projects, software versions, OPCOs, and device models**. It supports two workflows:

- **Single issue:** Select one source Jira issue, generate destination targets, and optionally clone it.
- **Bulk:** Search Jira for matching issues, preview results and subtasks, then optionally clone each issue to one destination version.

The tool validates inputs, reads `master_targets.json`, creates `targets.json` for cloning, and invokes the Clone Master executable. Bulk mode additionally queries Jira using JQL and paginated API requests.

## Features

- Single-issue and bulk cloning modes.
- Multiple destination versions in single-issue mode; one destination version in bulk mode.
- Destination filters by OPCO, project, and model in single-issue mode.
- Bulk Jira filtering by project, source fix version, issue type, status, and platform/OPCO/model labels.
- Jira Cloud search pagination using `nextPageToken`.
- Source issue validation and target validation against `master_targets.json`.
- Dry-run mode: generate targets without cloning (single), or preview issues and counts without generating targets (bulk).
- Subtask listing and bulk subtask totals.
- Optional source status and comment copying through Clone Master.
- Formatted target listing sorted by project and version.
- Jira browser links for bulk searches and post-clone views.
- Automatic inclusion of `modelNameExtra1` in labels when available.
- Built-in `--version` and `--help` commands.

## What's new in v1.1.1

| Area | v1.0 | v1.1.1 |
| --- | --- | --- |
| Processing | Single issue | Single and bulk modes |
| Options | Underscore names (e.g. `--orig_issue_version`) | Hyphen names (e.g. `--orig-issue-version`) |
| Jira search | No Wizard-side bulk search | JQL filtering and pagination |
| Subtasks | Not displayed by Wizard | Parent/child display and counts |
| Clone behavior | Basic cloning | Optional `--copy-status` and `--copy-comments` |
| Dry-run | Generate targets only | Different single and bulk previews |
| Target listing | `--show_targets` | `--show-targets` with formatted grouping |
| Version output | Not documented | `--version` prints both component versions |
| Browser links | Not documented | Source search and post-clone Jira URLs |
| Clone Master | v1.2.1 | v1.3.0 |
| Credentials | Not documented | `.env` uses `JIRA_BASE`, `JIRA_USER`, `JIRA_TOKEN` |

**Breaking CLI change:** Replace underscores with hyphens in existing command-line options and automation. Version 1.1.1 requires **Bash**, not a generic POSIX shell.

## Requirements

- Bash, `jq`, and `curl`.
- `master_targets.json` in the same directory as the Wizard script, with a `versions` array.
- Clone Master v1.3.0, including its executable and `.env` file for Jira credentials.

```text
project-directory/
├── clone-wizard.sh
├── master_targets.json
└── clones-project-v1.3.0/
    ├── clone-master-linux
    └── .env
```

Example `.env` (do not commit real credentials):

```dotenv
JIRA_BASE=https://your-organization.atlassian.net
JIRA_USER=your-email@example.com
JIRA_TOKEN=your-api-token
```

The supplied script is named `new-clone-wizard.sh`; examples below use `clone-wizard.sh` as the GitHub project entry point. Rename the script or adjust the commands accordingly.

## Usage

### Show version, help, and available targets

```bash
./clone-wizard.sh --version
./clone-wizard.sh --help
./clone-wizard.sh --show-targets
```

These commands must be used separately from other options.

### Single-issue mode

```bash
./clone-wizard.sh \
  --orig-issue-version 6.2.0 \
  --target-version 6.2.1,6.2.2 \
  --orig-target GEN19,MEO,XSR240LNR \
  --issue GENXPON-1234 \
  --filter-opco MEO \
  --dry-run
```

Remove `--dry-run` to clone. Optional destination filters are `--filter-opco`, `--filter-project`, and `--filter-model`. The original target must exist under the **source** version in the master JSON. The exact original target is excluded when selecting destinations in the same version.

To request source status and visible comment copying during real cloning, add:

```bash
--copy-status --copy-comments
```

### Bulk mode

```bash
./clone-wizard.sh \
  --bulk \
  --orig-issue-version 6.2.0 \
  --target-version 6.2.1 \
  --orig-target GEN19,MEO,XSR240LNR \
  --bulk-issue-type All \
  --bulk-issue-status Review \
  --dry-run
```

Bulk mode resolves the project using the **destination** version and original target in the master JSON, searches Jira by source version and labels, and displays issue keys, summaries, types, subtasks and totals. Without `--dry-run`, it generates targets and invokes Clone Master for each matching issue. Bulk mode requires exactly one destination version; the original target need not exist under the source version in the master JSON but must exist under the destination version and resolve to exactly one project. `--issue` and single-issue destination filters are not allowed in bulk mode.

**Bulk issue types:**

| Value | Jira type(s) |
| --- | --- |
| `Bug` | Bug |
| `Story` | Story |
| `InternalReq` | Internal Requirement |
| `Sub-Task` | Sub-Task |
| `All` | Bug, Story, Internal Requirement (**excludes Sub-Task**) |

**Bulk statuses:**

| Value | Selection |
| --- | --- |
| `Resolved` | Resolved |
| `Review` | Under Review |
| `Other` | Excludes Resolved and Under Review |
| `All` | All statuses except Closed and Rejected |

Closed and Rejected are **always excluded**. Clone Master handles child subtasks when cloning parent issues.

## Parameters

| Option | Single | Bulk | Purpose |
| --- | --- | --- | --- |
| `--orig-issue-version VERSION` | Required | Required | Source Jira fix version |
| `--target-version VERSION[,VERSION...]` | Required | Required | Destination version(s); bulk allows one |
| `--orig-target PLATFORM,OPCO,MODEL` | Required | Required | Original target identity |
| `--issue PROJECT-NUMBER` | Required | Not allowed | Source Jira issue |
| `--filter-opco OPCO` | Optional | Not allowed | Destination OPCO filter |
| `--filter-project PROJECT` | Optional | Not allowed | Destination project filter |
| `--filter-model MODEL` | Optional | Not allowed | Destination model filter |
| `--bulk` | No | Required | Enable bulk mode |
| `--bulk-issue-type TYPE` | No | Required | Jira issue type filter |
| `--bulk-issue-status STATUS` | No | Required | Jira status filter |
| `--copy-status` | Optional | Optional | Copy source status |
| `--copy-comments` | Optional | Optional | Copy visible comments |
| `--dry-run` | Optional | Optional | Preview without cloning |
| `--show-targets` | Standalone | Standalone | Display available targets |
| `--version` | Standalone | Standalone | Print component versions |
| `--help`, `-h` | Standalone | Standalone | Display help |

Supported Jira project prefixes and project filters: `GRUDZDGOS`, `MAINSTR`, `GENXPON`.

Supported OPCOs: `MEO`, `SFR`, `TELEVES`, `GENERIC`, `AUS`, `ADO`, `CBB`, `HOT`, `OMT`, `MSS`.

Destination versions must not be duplicated or contain empty comma-separated entries.

## Output file

The Wizard generates a JSON **array** of destination targets, for example:

```json
[
  {
    "project": "GENXPON",
    "fixVersions": ["6.2.1"],
    "affectsVersions": ["6.2.1"],
    "labels": ["GEN19", "MEO", "XSR240LNR"],
    "linkType": "Cloners"
  }
]
```

`modelNameExtra1` is included in `labels` when present and nonempty. Single-issue dry runs leave `targets.json` beside the Wizard script. Real cloning moves it to the Clone Master directory before execution. Bulk dry runs do not generate targets.

## Jira browser links

- **Bulk:** Prints the source JQL and its browser URL; after cloning, prints a search URL using the destination fix version.
- **Single:** After cloning, prints a summary-based search URL without restricting fix versions or excluding the original issue.

Search results are not guaranteed to correspond exactly to successfully cloned issue keys.

## Exit codes and troubleshooting

- `0`: Successful execution, including help/version and dry-run operations.
- `1`: Wizard validation or processing error.
- Clone Master failures are reported as Wizard errors; its original exit code is not guaranteed to propagate.

Check that `jq` and `curl` are available, destination versions and targets exist in the correct master JSON entries, Jira credentials are valid, and `clones-project-v1.3.0/clone-master-linux` is executable. For bulk searches, confirm Jira issue type/status names and label values.

## Version history

### 1.1.1

Added bulk search and cloning, subtask reporting, JQL browser links, optional status/comment copying, formatted target listing, version reporting, expanded help, and Clone Master v1.3.0 integration. Standardized CLI option names to hyphens.

### 1.0

Provided single-issue target generation, destination version and OPCO/project/model filtering, dry-run support, target listing, and Clone Master invocation.

## Related project

[Clone Master](https://github.com/daria-m-goncalves-alb/jira-clone-master)
