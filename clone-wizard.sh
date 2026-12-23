#!/usr/bin/env bash
set -euo pipefail

# Clone Wizard: prepare destination targets and invoke Clone Master.
# Modes: single issue, Jira bulk search, or standalone target listing.
# Keep Jira queries and target selection consistent across modes.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JSON_FILE="$SCRIPT_DIR/master_targets.json"
OUTPUT_FILE="$SCRIPT_DIR/targets.json"
CLONE_WIZARD_VERSION="1.1.1"
CLONE_MASTER_VERSION="1.3.0"
CLONE_MASTER_DIR="$SCRIPT_DIR/clones-project-v${CLONE_MASTER_VERSION}"
CLONE_MASTER_BIN="clone-master-linux"
print_versions() {
 printf 'Clone Wizard version : %s\nClone Master version : %s\n' "$CLONE_WIZARD_VERSION" "$CLONE_MASTER_VERSION"
}
usage() {
cat <<'HELP'
CLONE WIZARD
============

USAGE
  Single issue:
    clone-wizard.sh --orig-issue-version VERSION \
      --target-version VERSION[,VERSION...] \
      --orig-target PLATFORM,OPCO,MODEL --issue PROJECT-NUMBER \
      [--filter-opco OPCO] [--filter-project PROJECT] \
      [--filter-model MODEL] [--copy-status] [--copy-comments] [--dry-run]

  Bulk:
    clone-wizard.sh --bulk --orig-issue-version VERSION \
      --target-version VERSION --orig-target PLATFORM,OPCO,MODEL \
      --bulk-issue-type TYPE --bulk-issue-status STATUS \
      [--copy-status] [--copy-comments] [--dry-run]

  Standalone commands:
    clone-wizard.sh --show-targets
    clone-wizard.sh --version
    clone-wizard.sh --help

REQUIRED OPTIONS (Single and Bulk)
  --orig-issue-version VERSION
      Source Jira issue version. Single requires the original target to
      exist in this version; Bulk does not require it in master JSON.

  --target-version VERSION[,VERSION...]
      Destination version(s) from master_targets.json.
      Single: comma-separated, no duplicates. Bulk: exactly one version.

  --orig-target PLATFORM,OPCO,MODEL
      Original platform, OPCO and modelName.
      Single: must exist under the source version.
      Bulk: must exist under the destination version; all three values
      are required Jira labels.

SINGLE-ISSUE OPTIONS
  --issue PROJECT-NUMBER      Required Jira key (e.g. GENXPON-123).
                              Projects: GRUDZDGOS, MAINSTR, GENXPON.
  --filter-opco OPCO          Optional destination OPCO filter:
                              MEO, SFR, TELEVES, GENERIC, AUS, ADO,
                              CBB, HOT, OMT, MSS.
  --filter-project PROJECT    Optional destination project filter:
                              GRUDZDGOS, MAINSTR, GENXPON.
  --filter-model MODEL        Optional destination modelName filter.

BULK OPTIONS
  --bulk                      Enable bulk mode (no value).
  --bulk-issue-type TYPE      Required: Bug, Story, InternalReq, Sub-Task, All.
                              All includes Bug, Story and InternalReq only.
                              InternalReq maps to Jira type "Internal Requirement".
                              Sub-Task is selectable separately; Clone Master
                              handles child subtasks.
  --bulk-issue-status STATUS  Required: Resolved, Review, Other, All.
                              Resolved: status = Resolved.
                              Review: status = Under Review.
                              Other: excludes Resolved and Under Review.
                              All: every status except Closed/Rejected.
                              Closed and Rejected are always excluded.

OPTIONAL FLAGS (Single and Bulk)
  --copy-status               Match each clone to its source status,
                              including subtasks. Ignored with --dry-run.
  --copy-comments             Copy visible comments from the source issue
                              and its subtasks. Ignored with --dry-run.
  --dry-run                   Single: generate targets.json, do not clone.
                              Bulk: list Jira keys, summaries and count;
                              do not generate targets or clone.

STANDALONE COMMANDS (exclusive)
  --show-targets              Display formatted master targets.
  --version                   Print Clone Wizard and Clone Master versions;
                              no JSON or Jira needed.
  --help, -h                  Display this help.

BULK NOTES
  Jira project is inferred from destination version and original target
  in master_targets.json.

CREDENTIALS
  Read from the Clone Master directory (.env):
    JIRA_BASE, JIRA_USER, JIRA_TOKEN
HELP
}

fail() { echo "ERROR: $*" >&2; exit 1; }
ORIG_ISSUE_VERSION='' TARGET_VERSIONS='' TARGET='' ISSUE=''
FILTER_OPCO='' FILTER_PROJECT='' FILTER_MODEL=''
BULK_ISSUE_TYPE='' BULK_ISSUE_STATUS=''
DRY_RUN=0 BULK=0 SHOW_TARGETS=0 COPY_STATUS=0 COPY_COMMENTS=0
SEEN_FILTER_OPCO=0 SEEN_FILTER_PROJECT=0 SEEN_FILTER_MODEL=0
SEEN_ISSUE=0 SEEN_BULK_TYPE=0 SEEN_BULK_STATUS=0
# Load credentials from the Clone Master environment file.
load_jira_env() {
  local env_file="$CLONE_MASTER_DIR/.env"
  [[ -f "$env_file" ]] || fail ".env file not found: $env_file"
  set -a
  # shellcheck disable=SC1090
  source "$env_file"
  set +a
}

# Parse arguments.
parse_arguments() {
  # Informational commands must be used on their own.
  if (($# == 1)); then
   case "$1" in
   --version) print_versions; exit 0;;
   --help|-h) usage; exit 0;;
   esac
  fi
  for arg in "$@"; do
   case "$arg" in
   --version|--help|-h) fail "$arg must be used exclusively";;
   esac
  done
  while (($#)); do
   case "$1" in
   --orig-issue-version|--target-version|--orig-target|--issue|--filter-opco|--filter-project|--filter-model|--bulk-issue-type|--bulk-issue-status)
    opt="$1"; (($# >= 2)) || fail "Missing value for $opt"
    [[ -n "$2" && "$2" != --* ]] || fail "Missing value for $opt"
    case "$opt" in
    --orig-issue-version) ORIG_ISSUE_VERSION="$2";;
    --target-version) TARGET_VERSIONS="$2";;
    --orig-target) TARGET="$2";;
    --issue) ISSUE="$2"; SEEN_ISSUE=1;;
    --filter-opco) FILTER_OPCO="$2"; SEEN_FILTER_OPCO=1;;
    --filter-project) FILTER_PROJECT="$2"; SEEN_FILTER_PROJECT=1;;
    --filter-model) FILTER_MODEL="$2"; SEEN_FILTER_MODEL=1;;
    --bulk-issue-type) BULK_ISSUE_TYPE="$2"; SEEN_BULK_TYPE=1;;
    --bulk-issue-status) BULK_ISSUE_STATUS="$2"; SEEN_BULK_STATUS=1;;
    esac
    shift 2;;
   --bulk) ((BULK == 0)) || fail 'Duplicate --bulk'; BULK=1; shift;;
   --copy-status) ((COPY_STATUS == 0)) || fail 'Duplicate --copy-status'; COPY_STATUS=1; shift;;
   --copy-comments) ((COPY_COMMENTS == 0)) || fail 'Duplicate --copy-comments'; COPY_COMMENTS=1; shift;;
   --dry-run) ((DRY_RUN == 0)) || fail 'Duplicate --dry-run'; DRY_RUN=1; shift;;
   --show-targets) ((SHOW_TARGETS == 0)) || fail 'Duplicate --show-targets'; SHOW_TARGETS=1; shift;;
   *) fail "Unknown option: $1";;
   esac
  done
}

# Validate master file.
validate_master_file() {
  command -v jq >/dev/null 2>&1 || fail 'jq is not installed'
  [[ -f "$JSON_FILE" ]] || fail "JSON file not found: $JSON_FILE"
  jq -e '.versions | type == "array"' "$JSON_FILE" >/dev/null || fail 'Invalid master_targets.json'
}

# Show targets if requested.
show_targets_if_requested() {
  if ((SHOW_TARGETS)); then
   [[ -z "$ORIG_ISSUE_VERSION$TARGET_VERSIONS$TARGET$ISSUE$FILTER_OPCO$FILTER_PROJECT$FILTER_MODEL$BULK_ISSUE_TYPE$BULK_ISSUE_STATUS" ]] && (( !BULK && !DRY_RUN && !COPY_STATUS && !COPY_COMMENTS && !SEEN_ISSUE && !SEEN_FILTER_OPCO && !SEEN_FILTER_PROJECT && !SEEN_FILTER_MODEL && !SEEN_BULK_TYPE && !SEEN_BULK_STATUS )) || fail '--show-targets must be used exclusively'
   jq -r '
    [.versions[] | .project as $p | .name as $v
     | .active_targets[]
     | {project:$p, version:$v, platform:.platform, opco:.opco,
        model:.modelName, extra:(.modelNameExtra1 // "") }]
    | sort_by(.project, (.version | split(".") | map(tonumber? // 0)), .opco, .model)
    | .[] | [.project,.version,.platform,.opco,.model,.extra] | @tsv
   ' "$JSON_FILE" |
   awk -F '\t' -v master_version="$(jq -r '.master_file_version' "$JSON_FILE")" -v updated="$(jq -r '.master_file_updated' "$JSON_FILE")" '
   function bar(ch,   i,out) { out=""; for(i=0;i<width;i++) out=out ch; return out }
   function row(a,b,c,d,e,f) { printf "%-*s %-*s %-*s %-*s %-*s %-*s\n", w[1],a,w[2],b,w[3],c,w[4],d,w[5],e,w[6],f }
   BEGIN {
    split("PROJECT VERSION PLATFORM OPCO MODEL MODEL_EXTRA1", header, " ")
    for(i=1;i<=6;i++) w[i]=length(header[i])
   }
   {
    for(i=1;i<=6;i++) if(length($i)>w[i]) w[i]=length($i)
    rows[NR]=$0
   }
   END {
    width=0
    for(i=1;i<=6;i++) width+=w[i]
    width+=5
    if (width < 80) width=80
    print ""
    print bar("=")
    print " Master Targets Information"
    print bar("=")
    printf "\nVersion      : %s\nLast Updated : %s\n\n", master_version,updated
    print bar("=")
    print " Available Targets"
    print bar("=")
    print ""
    row(header[1],header[2],header[3],header[4],header[5],header[6])
    print bar("=")
    for(n=1;n<=NR;n++) {
     split(rows[n],v,"\t")
     if(n>1 && v[1]!=prev_project) {
      print bar("=")
     }
     else if(n>1 && v[2]!=prev_version) print bar("-")
     row(v[1],v[2],v[3],v[4],v[5],v[6])
     prev_project=v[1]; prev_version=v[2]
    }
    print bar("=")
   }
   '

   exit 0
  fi
}

# Validate options and targets.
validate_options_and_targets() {
  [[ -n "$ORIG_ISSUE_VERSION" && -n "$TARGET_VERSIONS" && -n "$TARGET" ]] || { usage; fail 'Missing required parameters'; }
  if ((BULK)); then
   (( !SEEN_ISSUE && !SEEN_FILTER_OPCO && !SEEN_FILTER_PROJECT && !SEEN_FILTER_MODEL )) || fail '--issue and --filter_* are not allowed in bulk mode'
   ((SEEN_BULK_TYPE && SEEN_BULK_STATUS)) || fail 'Bulk mode requires --bulk-issue-type and --bulk-issue-status'
   [[ "$TARGET_VERSIONS" != *,* ]] || fail 'Bulk mode accepts exactly one --target-version'
   case "$BULK_ISSUE_TYPE" in Bug|Story|InternalReq|Sub-Task|All) ;; *) fail "Invalid --bulk-issue-type: $BULK_ISSUE_TYPE";; esac
   case "$BULK_ISSUE_STATUS" in Resolved|Review|Other|All) ;; *) fail "Invalid --bulk-issue-status: $BULK_ISSUE_STATUS";; esac
  else
   (( !SEEN_BULK_TYPE && !SEEN_BULK_STATUS )) || fail '--bulk-issue-type and --bulk-issue-status require --bulk'
   [[ -n "$ISSUE" ]] || fail '--issue is required outside bulk mode'
   [[ "$ISSUE" =~ ^(GRUDZDGOS|MAINSTR|GENXPON)-[1-9][0-9]*$ ]] || fail "Invalid issue: $ISSUE"
   case "$FILTER_OPCO" in ''|MEO|SFR|TELEVES|GENERIC|AUS|ADO|CBB|HOT|OMT|MSS) ;; *) fail "Invalid --filter-opco: $FILTER_OPCO";; esac
   case "$FILTER_PROJECT" in ''|GRUDZDGOS|MAINSTR|GENXPON) ;; *) fail "Invalid --filter-project: $FILTER_PROJECT";; esac
  fi
  [[ "$TARGET_VERSIONS" != ,* && "$TARGET_VERSIONS" != *, && "$TARGET_VERSIONS" != *,,* ]] || fail 'Invalid --target-version format'
  IFS=',' read -r -a VERSIONS <<< "$TARGET_VERSIONS"
  ((${#VERSIONS[@]} > 0)) || fail 'No target versions'
  [[ "$(printf '%s\n' "${VERSIONS[@]}" | sort -u | wc -l)" -eq "${#VERSIONS[@]}" ]] || fail 'Duplicate target versions'
  [[ "$TARGET" =~ ^[^,]+,[^,]+,[^,]+$ ]] || fail 'Expected --orig-target PLATFORM,OPCO,MODEL'
  IFS=',' read -r PLATFORM OPCO MODEL <<< "$TARGET"
  if ((BULK)); then
   # In bulk mode the original version/target may exist only in Jira.
   # Resolve the project using the destination version and target labels.
   PROJECT_CANDIDATES=$(jq -c --arg v "$TARGET_VERSIONS" --arg p "$PLATFORM" --arg o "$OPCO" --arg m "$MODEL" '
    [.versions[] | select(.name==$v) | . as $ver
     | .active_targets[] | select(.platform==$p and .opco==$o and .modelName==$m)
     | $ver.project] | unique' "$JSON_FILE")
   PROJECT_COUNT=$(jq 'length' <<< "$PROJECT_CANDIDATES")
   ((PROJECT_COUNT > 0)) || fail "Original target '$TARGET' not found under target version '$TARGET_VERSIONS'"
   ((PROJECT_COUNT == 1)) || fail "Original target '$TARGET' matches multiple projects under target version '$TARGET_VERSIONS'"
   PROJECT=$(jq -r '.[0]' <<< "$PROJECT_CANDIDATES")
  else
   ORIGIN_MATCHES=$(jq -c --arg v "$ORIG_ISSUE_VERSION" --arg p "$PLATFORM" --arg o "$OPCO" --arg m "$MODEL" '[.versions[] | select(.name==$v) | . as $ver | .active_targets[] | select(.platform==$p and .opco==$o and .modelName==$m) | {project:$ver.project}]' "$JSON_FILE")
   ORIGIN_COUNT=$(jq 'length' <<< "$ORIGIN_MATCHES")
   ((ORIGIN_COUNT > 0)) || fail "Original target '$TARGET' not found under version '$ORIG_ISSUE_VERSION'"
   PROJECT=''
  fi
  for VERSION in "${VERSIONS[@]}"; do
   jq -e --arg v "$VERSION" '.versions[] | select(.name==$v)' "$JSON_FILE" >/dev/null || fail "Version '$VERSION' not found"
  done
}

# Load source issues.
load_source_issues() {
  # Bulk mode retrieves issue keys and summaries and then reuses the same clone pipeline.
  if ((BULK)); then
   for cmd in curl; do command -v "$cmd" >/dev/null 2>&1 || fail "Required command not found: $cmd"; done
     load_jira_env
   clean_var() { printf '%s' "$1" | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }
   JIRA_BASE=$(clean_var "${JIRA_BASE:-}")
   JIRA_USER=$(clean_var "${JIRA_USER:-}")
   JIRA_TOKEN=$(clean_var "${JIRA_TOKEN:-}")
   [[ -n "$JIRA_BASE" && -n "$JIRA_USER" && -n "$JIRA_TOKEN" ]] || fail 'Missing JIRA_BASE, JIRA_USER or JIRA_TOKEN in .env'
   # Quote values for JQL and escape backslashes and double quotes.
   jql_quote() { local x="${1//\\/\\\\}"; x="${x//\"/\\\"}"; printf '"%s"' "$x"; }
   JQL="project = $(jql_quote "$PROJECT") AND fixVersion = $(jql_quote "$ORIG_ISSUE_VERSION")"
   if [[ "$BULK_ISSUE_TYPE" == All ]]; then
    JQL+=' AND issuetype IN ("Bug", "Story", "Internal Requirement")'
   else
    JIRA_ISSUE_TYPE="$BULK_ISSUE_TYPE"
    [[ "$JIRA_ISSUE_TYPE" != InternalReq ]] || JIRA_ISSUE_TYPE="Internal Requirement"
    JQL+=" AND issuetype = $(jql_quote "$JIRA_ISSUE_TYPE")"
   fi
   JQL+=' AND status NOT IN (Closed, Rejected)'
   case "$BULK_ISSUE_STATUS" in
   Resolved) JQL+=' AND status = "Resolved"';;
   Review) JQL+=' AND status = "Under Review"';;
   Other) JQL+=' AND status NOT IN (Resolved, "Under Review")';;
   All) ;; # Only the global Closed/Rejected exclusion applies.
   esac
   JQL+=" AND labels = $(jql_quote "$PLATFORM") AND labels = $(jql_quote "$OPCO") AND labels = $(jql_quote "$MODEL") ORDER BY key ASC"
   echo "Jira JQL: $JQL"
   browser_url() { local encoded; encoded=$(jq -rn --arg jql "$1" '$jql | @uri'); printf '%s/issues/?jql=%s' "${JIRA_BASE%/}" "$encoded"; }
   echo "Jira browser URL: $(browser_url "$JQL")"
   # Retain the source filter for the post-clone view.
   BULK_CLONE_JQL="${JQL/$(printf 'fixVersion = %s' "$(jql_quote "$ORIG_ISSUE_VERSION")")/$(printf 'fixVersion = %s' "$(jql_quote "$TARGET_VERSIONS")")}"
   # Jira Cloud enhanced JQL search uses nextPageToken pagination.
   ISSUES_JSON='[]'
   NEXT_TOKEN=''
   while :; do
    ARGS=(--fail --silent --show-error --get --user "$JIRA_USER:$JIRA_TOKEN" --data-urlencode "jql=$JQL" --data-urlencode 'fields=summary,issuetype,subtasks' --data-urlencode 'maxResults=100')
    [[ -z "$NEXT_TOKEN" ]] || ARGS+=(--data-urlencode "nextPageToken=$NEXT_TOKEN")
    RESPONSE=$(curl "${ARGS[@]}" "${JIRA_BASE%/}/rest/api/3/search/jql") || fail 'Jira request failed'
    jq -e '(.issues | type)=="array"' <<< "$RESPONSE" >/dev/null || fail "Unexpected Jira response: $(jq -r '.errorMessages // .message // "missing issues"' <<< "$RESPONSE")"
    ISSUES_JSON=$(jq -cn --argjson a "$ISSUES_JSON" --argjson b "$(jq '[.issues[] | {key, summary:(.fields.summary // ""), issueType:(.fields.issuetype.name // "Unknown"), subtasks:(.fields.subtasks // [])}]' <<< "$RESPONSE")" '$a+$b')
    NEXT_TOKEN=$(jq -r '.nextPageToken // empty' <<< "$RESPONSE")
    [[ -n "$NEXT_TOKEN" ]] || break
   done
   ISSUE_COUNT=$(jq 'length' <<< "$ISSUES_JSON")
   printf '\n========================================================================\n Bulk Clone Summary\n========================================================================\n'
   printf 'Original version : %s\nTarget version   : %s\nProject          : %s\nOriginal target  : %s\n' "$ORIG_ISSUE_VERSION" "$TARGET_VERSIONS" "$PROJECT" "$TARGET"
   printf '%s\n' '------------------------------------------------------------------------' 'Issues to clone (key, summary, type and subtasks):'
   jq -r '.[] | ((.subtasks | length) as $n | "\(.key) \(.summary) | Type: \(.issueType)" + (if $n > 0 then " | Sub-Tasks: \($n)" else "" end)), (.subtasks[]? | "    - \(.key) \(.fields.summary // "")")' <<< "$ISSUES_JSON"
   echo "Total issues: $ISSUE_COUNT"
   TOTAL_SUBTASKS=$(jq '[.[] | (.subtasks | length)] | add // 0' <<< "$ISSUES_JSON")
   echo "Total sub-tasks: $TOTAL_SUBTASKS"
   if ((DRY_RUN)); then echo 'Dry-run: no clone operations performed.'; exit 0; fi
   ((ISSUE_COUNT > 0)) || { echo 'No issues found.'; exit 0; }
   mapfile -t ISSUE_LIST < <(jq -r '.[].key' <<< "$ISSUES_JSON")
  else
   # Validate and identify the source issue before either cloning or dry-run.
     load_jira_env
   clean_jira_value() { printf '%s' "$1" | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'; }
   JIRA_BASE=$(clean_jira_value "${JIRA_BASE:-}")
   JIRA_BASE="${JIRA_BASE%/}"
   JIRA_USER=$(clean_jira_value "${JIRA_USER:-}")
   JIRA_TOKEN=$(clean_jira_value "${JIRA_TOKEN:-}")
   [[ "$JIRA_BASE" == http://* || "$JIRA_BASE" == https://* ]] || fail 'Invalid JIRA_BASE: expected http(s) URL'
   [[ -n "$JIRA_USER" && -n "$JIRA_TOKEN" ]] || fail 'Missing Jira credentials in .env'
   command -v curl >/dev/null 2>&1 || fail 'curl is required for single-issue validation'
   ISSUE_ENCODED=$(jq -rn --arg key "$ISSUE" '$key | @uri')
   SOURCE_URL="$JIRA_BASE/rest/api/3/issue/$ISSUE_ENCODED"
   SOURCE_JSON=$(curl --fail --silent --get \
     --user "$JIRA_USER:$JIRA_TOKEN" --data-urlencode 'fields=summary,issuetype,subtasks' \
     "$SOURCE_URL" 2>/dev/null) || fail "Jira issue $ISSUE does not exist or cannot be accessed"
   SOURCE_SUMMARY=$(jq -er '.fields.summary | select(type == "string" and length > 0)' <<< "$SOURCE_JSON") || fail "Invalid Jira issue response for $ISSUE: missing summary"
   SOURCE_TYPE=$(jq -er '.fields.issuetype.name | select(type == "string" and length > 0)' <<< "$SOURCE_JSON") || fail "Invalid Jira issue response for $ISSUE: missing issue type"
   ISSUE_LIST=("$ISSUE")
  fi
}

# Process issues.
process_issues() {
  CLONED_TARGETS=0
  for ISSUE in "${ISSUE_LIST[@]}"; do
   if (( BULK )); then
    echo "Processing issue: $ISSUE"
   else
    SOURCE_SUBTASK_COUNT=$(jq -r '(.fields.subtasks // []) | length' <<< "$SOURCE_JSON")
    printf 'Processing issue: %s %s | Type: %s' "$ISSUE" "$SOURCE_SUMMARY" "$SOURCE_TYPE"
    if (( SOURCE_SUBTASK_COUNT > 0 )); then printf ' | Sub-Tasks: %s' "$SOURCE_SUBTASK_COUNT"; fi
    printf '\n' 
    jq -r '.fields.subtasks[]? | "    - \(.key) \(.fields.summary // "")"' <<< "$SOURCE_JSON"
   fi
   create_targets "$ISSUE"
  done

  if (( !DRY_RUN )); then
   if (( BULK )); then
    echo "Cloned issues browser URL: $(browser_url "$BULK_CLONE_JQL")"
   elif (( CLONED_TARGETS > 0 )); then
    # Summary-only filter, including the original issue and all fix versions.
    SOURCE_SUMMARY_JQL=$(jq -rn --arg x "$SOURCE_SUMMARY" '$x | @json')
    RESULT_JQL="summary ~ ${SOURCE_SUMMARY_JQL} ORDER BY key DESC"
    URL_JQL=$(jq -rn --arg jql "$RESULT_JQL" '$jql | @uri')
    echo "Cloned issues browser URL: ${JIRA_BASE}/issues/?jql=${URL_JQL}"
   fi
  fi
}

parse_arguments "$@"
print_versions
validate_master_file
show_targets_if_requested
validate_options_and_targets
load_source_issues
# Create targets for each issue, invoking Clone Master once per issue.
create_targets() {
 local issue="$1" version tmp count
 tmp=$(mktemp) || fail 'Failed to create temporary file'
 for version in "${VERSIONS[@]}"; do
  jq -c --arg version "$version" --arg original_version "$ORIG_ISSUE_VERSION" --arg platform "$PLATFORM" --arg opco "$OPCO" --arg model "$MODEL" --arg filter_opco "${FILTER_OPCO:-$([[ $BULK -eq 1 ]] && printf '%s' "$OPCO")}" --arg filter_project "$FILTER_PROJECT" --arg filter_model "${FILTER_MODEL:-$([[ $BULK -eq 1 ]] && printf '%s' "$MODEL")}" --arg bulk_project "$PROJECT" '
   .versions[] | select(.name==$version)
   | select(($filter_project=="" or .project==$filter_project) and ($bulk_project=="" or .project==$bulk_project))
   | . as $v | .active_targets[]
   | select($filter_opco=="" or .opco==$filter_opco)
   | select($filter_model=="" or .modelName==$filter_model)
   | select($version!=$original_version or .platform!=$platform or .opco!=$opco or .modelName!=$model)
   | {project:$v.project,fixVersions:[$version],affectsVersions:[$version],labels:([.platform,.opco,.modelName,.modelNameExtra1]|map(select(. != null and . != ""))),linkType:"Cloners"}
  ' "$JSON_FILE" >> "$tmp" || { rm -f "$tmp"; fail "Failed processing version '$version'"; }
 done
 count=$(wc -l < "$tmp")
 if ((count == 0)); then rm -f "$tmp"; echo "INFO: No clone targets for $issue"; return 0; fi
 jq -s '.' "$tmp" > "$OUTPUT_FILE" || { rm -f "$tmp"; fail "Failed creating $OUTPUT_FILE"; }
 rm -f "$tmp"
 echo "Preparing $count clone targets for $issue"
 jq -r '.[] | "  \(.project) \(.fixVersions[0]): \(.labels | join(","))"' "$OUTPUT_FILE"
 if ((DRY_RUN)); then
  echo "Created $OUTPUT_FILE"
 fi
 if ((DRY_RUN)); then echo 'Dry-run: Clone Master skipped.'; return 0; fi
 [[ -d "$CLONE_MASTER_DIR" ]] || fail "Clone Master directory missing: $CLONE_MASTER_DIR"
 [[ -f "$CLONE_MASTER_DIR/$CLONE_MASTER_BIN" && -x "$CLONE_MASTER_DIR/$CLONE_MASTER_BIN" ]] || fail "Clone Master binary missing or not executable: $CLONE_MASTER_BIN"
 mv -f -- "$OUTPUT_FILE" "$CLONE_MASTER_DIR/targets.json"
 local -a clone_args=("$issue")
 if ((COPY_STATUS)); then clone_args+=(--copy-status); fi
 if ((COPY_COMMENTS)); then clone_args+=(--copy-comments); fi
 (cd "$CLONE_MASTER_DIR" && "./$CLONE_MASTER_BIN" "${clone_args[@]}") || fail "Clone Master failed for $issue"
 echo "Clone Master Done: $issue"
 CLONED_TARGETS=$((CLONED_TARGETS + count))
}
process_issues
