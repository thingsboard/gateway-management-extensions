#!/usr/bin/env bash
#
# Copyright © 2016-2025 The Thingsboard Authors
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#
# Merges master forward into release/4.4, builds both lines and opens the pull
# requests (see --help and CONTRIBUTING.md). Must run on macOS (bash 3.2, BSD
# tools) and Linux. Requires git, gh, jq, yarn.

set -euo pipefail

# ─── Configuration ────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="${SRC_DIR:-$(cd "$SCRIPT_DIR/.." && pwd)}"
DIST_DIR="${DIST_DIR:-$SRC_DIR/../gateway-management-extensions-dist}"
REMOTE="${REMOTE:-origin}"
DIST_REMOTE="${DIST_REMOTE:-origin}"
SRC_REPO="${SRC_REPO:-thingsboard/gateway-management-extensions}"
DIST_REPO="${DIST_REPO:-thingsboard/gateway-management-extensions-dist}"

LTS_BRANCH=master
RC_BRANCH=release/4.4
DIST_LTS=rc-lts
DIST_RC=rc
JS_FILE=gateway-management-extension.js
SBOM_FILE=gateway-management-extension.cdx.json

ALLOWED_DIVERGENCE_FILE="$SCRIPT_DIR/allowed-divergence.txt"

DRY_RUN=false
AUTO_YES=false
MERGE_PRS=false
VERIFY=true
KEEP=false
DO_SYNC=true
DO_BUILD=true
DO_FORWARD=false
ONLY_LINE=""
FORWARD_SHA=""

# ─── Colors ───────────────────────────────────────────────────────────────────
if [ -t 1 ]; then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'
  CYAN=$'\033[0;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
  RED=""; GREEN=""; YELLOW=""; CYAN=""; BOLD=""; NC=""
fi
info()    { printf '%s==> %s%s\n' "$CYAN$BOLD" "$*" "$NC"; }
success() { printf '%s  ✔ %s%s\n' "$GREEN" "$*" "$NC"; }
warn()    { printf '%s  ! %s%s\n' "$YELLOW" "$*" "$NC"; }
fail()    { printf '%s  ✘ %s%s\n' "$RED" "$*" "$NC" >&2; }
die()     { fail "$*"; exit 1; }
dry()     { printf '%s  [dry-run] %s%s\n' "$YELLOW" "$*" "$NC"; }

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Phases (sync and build run by default):
  sync     Merge $REMOTE/$LTS_BRANCH into $RC_BRANCH on a merge/master-into-4.4-<date>
           branch, check that only allowed files differ, build it, push it
           and open a PR against $RC_BRANCH.
  build    Build $LTS_BRANCH → dist $DIST_LTS and $RC_BRANCH → dist $DIST_RC.
           Check the Angular markers, the absence of ngDevMode and the SBOM,
           then push a build/<dist branch>-<sha> branch and open a PR in the dist repository.
           A line is skipped when the dist branch already has that commit's build.
  forward  Merge dist $DIST_LTS into $DIST_RC, keeping $DIST_RC's .js and SBOM, and
           push the merge commit straight to $DIST_RC, without a PR. Run it
           after the $DIST_LTS build PR is merged.

Options:
  --merge            Also merge the PRs, asking first unless --yes: the sync PR
                     (merge commit) before building, so the $DIST_RC build contains
                     it, then the dist build PRs (squash).
  --only lts|rc      Build only one line.
  --skip-sync        Skip the sync phase.
  --skip-build       Skip the build phase.
  --forward          Also run the forward phase (dist $DIST_LTS → $DIST_RC), after
                     the builds.
  --forward-only     Run only the forward phase.
  --no-verify        Do not build/lint the sync merge before pushing it.
  --keep             Keep the temporary worktrees (their paths are printed).
  --dry-run          Show what would happen; push, create and merge nothing.
  --yes, -y          Do not ask for confirmation before pushing/merging.
  --help, -h         Show this help.

Environment:
  SRC_DIR   source checkout    (default: $SRC_DIR)
  DIST_DIR  dist checkout      (default: $DIST_DIR)
  REMOTE / DIST_REMOTE         remote names (default: origin)
EOF
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h) usage ;;
    --dry-run) DRY_RUN=true ;;
    --yes|-y) AUTO_YES=true ;;
    --merge) MERGE_PRS=true ;;
    --only)
      shift
      case "${1:-}" in lts|rc) ONLY_LINE="$1" ;; *) die "--only takes lts or rc" ;; esac ;;
    --skip-sync) DO_SYNC=false ;;
    --skip-build) DO_BUILD=false ;;
    --forward) DO_FORWARD=true ;;
    --forward-only) DO_SYNC=false; DO_BUILD=false; DO_FORWARD=true ;;
    --no-verify) VERIFY=false ;;
    --keep) KEEP=true ;;
    *) die "Unknown option: $1 (see --help)" ;;
  esac
  shift
done

# ─── Helpers ──────────────────────────────────────────────────────────────────
for tool in git gh jq yarn; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool is required"
done

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

confirm() {
  if $AUTO_YES; then
    return 0
  fi
  local answer
  printf '%s  %s [Enter to confirm, anything else aborts] %s' "$BOLD" "$*" "$NC"
  read -r answer </dev/tty
  [ -z "$answer" ] || die "Aborted by user"
}

is_allowed_divergence() {
  local file="$1" pattern
  while read -r pattern _; do
    case "$pattern" in ''|'#'*) continue ;; esac
    # shellcheck disable=SC2254
    case "$file" in $pattern) return 0 ;; esac
  done <"$ALLOWED_DIVERGENCE_FILE"
  return 1
}

# yarn_build <worktree> <log name>: install and build, logs in $TMP_ROOT
yarn_build() {
  (cd "$1" && yarn install --frozen-lockfile --silent >"$TMP_ROOT/$2-install.log" 2>&1) ||
    die "yarn install failed, see $TMP_ROOT/$2-install.log (use --keep)"
  (cd "$1" && yarn build >"$TMP_ROOT/$2-build.log" 2>&1) ||
    die "yarn build failed, see $TMP_ROOT/$2-build.log (use --keep)"
}

# wait_for_conflicts <worktree> <what to run>
wait_for_conflicts() {
  local answer
  git -C "$1" diff --name-only --diff-filter=U | sed 's/^/    /'
  warn "Resolve them in $1 ($2), then press Enter; type 'abort' to stop."
  read -r answer </dev/tty
  [ "$answer" != "abort" ] || die "Aborted"
  [ -z "$(git -C "$1" ls-files -u)" ] || die "Unresolved conflicts remain"
}

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/release-sync.XXXXXX")"
WORKTREES=""

# add_worktree <repo dir> <path> <git worktree add args...>
add_worktree() {
  local repo="$1" path="$2"
  shift 2
  git -C "$repo" worktree add -q "$path" "$@"
  WORKTREES="$WORKTREES$repo|$path
"
}

cleanup() {
  local code=$? repo path
  if [ -n "$WORKTREES" ]; then
    $KEEP && info "Kept worktrees:"
    printf '%s' "$WORKTREES" | while IFS='|' read -r repo path; do
      if $KEEP; then
        echo "    $path"
      else
        git -C "$repo" worktree remove --force "$path" 2>/dev/null || true
        git -C "$repo" worktree prune 2>/dev/null || true
      fi
    done
  fi
  $KEEP || rm -rf "$TMP_ROOT"
  [ $code -eq 0 ] || fail "Exited with code $code"
}
trap cleanup EXIT

# open_pr <gh repo> <base> <head branch prefix>: "url branch" of an open PR
# from a branch with that prefix, or nothing
open_pr() {
  gh pr list -R "$1" --base "$2" --state open --json url,headRefName \
    --jq "[.[] | select(.headRefName | startswith(\"$3\"))][0] // empty | \"\\(.url) \\(.headRefName)\""
}

open_pr_url() { # <gh repo> <base> <head branch prefix>
  local pr
  pr=$(open_pr "$@")
  printf '%s' "${pr%% *}"
}

remote_has_branch() { # <repo dir> <remote> <branch>
  git -C "$1" ls-remote --exit-code --heads "$2" "$3" >/dev/null 2>&1
}

# publish <worktree> <remote> <gh repo> <branch> <base> <title> <body>
# Pushes the worktree's HEAD as <branch> (unless it is already on the remote)
# and opens the PR; sets PR_URL. Worktrees are detached, so no local branch is
# left behind.
PR_URL=""
publish() {
  local wt="$1" remote="$2" repo="$3" branch="$4" base="$5" title="$6" body="$7"
  PR_URL=""
  if $DRY_RUN; then
    dry "git push $remote HEAD:refs/heads/$branch"
    dry "gh pr create -R $repo --base $base --head $branch --title \"$title\""
    printf '%s\n' "$body" | sed 's/^/    | /'
    return 0
  fi
  if remote_has_branch "$wt" "$remote" "$branch"; then
    confirm "$branch is already on $remote. Open a PR from it against $base?"
  else
    confirm "Push $branch and open a PR against $base?"
    git -C "$wt" push -q "$remote" "HEAD:refs/heads/$branch"
  fi
  PR_URL=$(gh pr create -R "$repo" --base "$base" --head "$branch" --title "$title" --body "$body") ||
    die "$branch is pushed, but gh pr create failed. Open the PR by hand, or re-run the script"
  success "Opened $PR_URL"
}

# Lists the PRs that landed between two commits, as "- <prefix>#N Title",
# skipping the merge-forward PRs themselves.
pr_list() { # <repo dir> <from> <to> <link prefix>
  local repo="$1" from="$2" to="$3" prefix="$4"
  [ -n "$from" ] && git -C "$repo" cat-file -e "$from^{commit}" 2>/dev/null || return 0
  git -C "$repo" log --reverse --format='%s%x1f%b%x1e' "$from..$to" | awk -v p="$prefix" '
    BEGIN { RS = "\036"; FS = "\037" }
    { sub(/^\n+/, "") }
    $1 == "" { next }
    $1 ~ /^Merge (master|remote-tracking branch)/ { next }
    match($1, / \(#[0-9]+\)$/) {
      n = substr($1, RSTART + 3, RLENGTH - 4); t = substr($1, 1, RSTART - 1); sub(/^ +/, "", t)
      print "- " p "#" n " " t; next
    }
    match($1, /^Merge pull request #[0-9]+/) {
      n = substr($1, 21, RLENGTH - 20); split($2, b, "\n")
      print "- " p "#" n " " b[1]
    }'
}

# ─── Phase 1: master → release/4.4 ────────────────────────────────────────────
SYNC_PR_URL=""

# lint_errors <worktree> <files...>: "count file rule" lines; fails if eslint did not run
lint_errors() {
  local wt="$1" out
  shift
  [ $# -gt 0 ] || return 0
  out=$(cd "$wt" && npx eslint -f json "$@" 2>/dev/null) || true # exits 1 when it finds errors
  printf '%s' "$out" | jq -e 'type == "array"' >/dev/null 2>&1 || return 1
  printf '%s' "$out" |
    jq -r '.[] | .filePath as $f | .messages[] | select(.severity == 2) | "\($f | sub(".*/src/"; "src/")) \(.ruleId)"' |
    sort | uniq -c
}

phase_sync() {
  info "Phase 1: $LTS_BRANCH → $RC_BRANCH"
  local src="$REMOTE/$LTS_BRANCH" dst="$REMOTE/$RC_BRANCH"
  if git -C "$SRC_DIR" merge-base --is-ancestor "$src" "$dst"; then
    success "$RC_BRANCH already contains $LTS_BRANCH ($(git -C "$SRC_DIR" rev-parse --short "$src")) — skipping"
    return 0
  fi

  # An open merge-forward PR is reused. If master has moved on since it was
  # opened, master is merged into its branch, so merging it brings everything.
  local existing existing_branch="" start="$dst" branch
  existing=$(open_pr "$SRC_REPO" "$RC_BRANCH" "merge/master-into-4.4-")
  if [ -n "$existing" ]; then
    existing_branch="${existing#* }"
    existing="${existing%% *}"
    git -C "$SRC_DIR" fetch -q "$REMOTE" "+refs/heads/$existing_branch:refs/remotes/$REMOTE/$existing_branch"
    if git -C "$SRC_DIR" merge-base --is-ancestor "$src" "$REMOTE/$existing_branch"; then
      success "A merge-forward PR with the latest $LTS_BRANCH is already open: $existing"
      SYNC_PR_URL="$existing"
      return 0
    fi
    warn "A merge-forward PR is open, but $LTS_BRANCH has moved on since: $existing — updating it"
    branch="$existing_branch"
    start="$REMOTE/$existing_branch"
  else
    branch="merge/master-into-4.4-$(date +%Y%m%d)"
    # A branch from an earlier run that never got its PR: start a fresh one.
    if remote_has_branch "$SRC_DIR" "$REMOTE" "$branch"; then
      branch="$branch-$(date +%H%M)"
    fi
  fi

  local wt="$TMP_ROOT/sync" brings
  brings=$(pr_list "$SRC_DIR" "$(git -C "$SRC_DIR" merge-base "$src" "$dst")" "$src" "")
  echo "  Brings in:"
  [ -z "$brings" ] || printf '%s\n' "$brings" | sed 's/^/    /'

  add_worktree "$SRC_DIR" "$wt" --detach "$start"
  if ! git -C "$wt" -c merge.autoStash=false merge --no-ff --no-edit "$src" -m "Merge master into $RC_BRANCH" >/dev/null 2>&1; then
    fail "Merge has conflicts:"
    wait_for_conflicts "$wt" "git add + git commit"
    git -C "$wt" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 && git -C "$wt" commit --no-edit -q
  fi
  success "Merged $src into $branch"

  local file bad=""
  for file in $(git -C "$wt" diff --name-only "$src" HEAD); do
    is_allowed_divergence "$file" || bad="$bad $file"
  done
  if [ -n "$bad" ]; then
    fail "Files differ from $LTS_BRANCH that are not in the allowed list:"
    for file in $bad; do echo "    $file"; done
    die "Make them match $LTS_BRANCH, or, if the difference is intended, add them with the reason to $ALLOWED_DIVERGENCE_FILE"
  fi
  success "Only allowed files differ from $LTS_BRANCH"

  local verify_note="" lint_note=""
  if $VERIFY; then
    info "Building the merge (yarn install && yarn build)"
    yarn_build "$wt" sync
    success "yarn build passed"
    verify_note=' `yarn build` passes.'

    info "Comparing lint on changed files with $RC_BRANCH"
    local changed="" before="" after="" lint_ok=true new_lint=""
    changed=$(git -C "$wt" diff --name-only --diff-filter=M "$dst" HEAD -- 'src/*.ts' 'src/*.html' | tr '\n' ' ')
    if [ -n "$changed" ]; then
      # shellcheck disable=SC2086
      git -C "$wt" checkout -q "$dst" -- $changed
      # shellcheck disable=SC2086
      before=$(lint_errors "$wt" $changed) || lint_ok=false
      # shellcheck disable=SC2086
      git -C "$wt" checkout -q HEAD -- $changed
    fi
    # shellcheck disable=SC2086
    after=$(lint_errors "$wt" $(git -C "$wt" diff --name-only --diff-filter=AM "$dst" HEAD -- 'src/*.ts' 'src/*.html')) || lint_ok=false
    $lint_ok && new_lint=$(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed -n 's/^> *//p' || true)
    if ! $lint_ok; then
      warn "eslint did not run, so lint was not compared (re-run with --keep, then run npx eslint in $wt)"
    elif [ -n "$new_lint" ]; then
      warn "New lint errors compared with $RC_BRANCH (count file rule):"
      printf '%s\n' "$new_lint" | sed 's/^/    /'
      lint_note=$'\n\n`eslint` reports errors on the changed files that `'"$RC_BRANCH"'` does not have:\n\n```\n'"$new_lint"$'\n```'
    else
      success "No new lint errors on the changed files"
      lint_note=$'\n\n`eslint` shows no new errors on the changed files.'
    fi
  fi

  local body
  body="Sync of master into $RC_BRANCH. It brings in:

$brings

Only the allowed files differ from \`master\` (CONTRIBUTING.md).$verify_note$lint_note"

  if [ -z "$existing_branch" ]; then
    publish "$wt" "$REMOTE" "$SRC_REPO" "$branch" "$RC_BRANCH" "Merge master into $RC_BRANCH" "$body"
    SYNC_PR_URL="$PR_URL"
    return 0
  fi
  SYNC_PR_URL="$existing"
  if $DRY_RUN; then
    dry "git push $REMOTE HEAD:refs/heads/$branch"
    dry "gh pr edit $existing --body …"
    printf '%s\n' "$body" | sed 's/^/    | /'
    return 0
  fi
  confirm "Push the update to $branch and refresh the description of $existing?"
  git -C "$wt" push -q "$REMOTE" "HEAD:refs/heads/$branch"
  gh pr edit "$existing" --body "$body" >/dev/null || warn "Pushed, but could not update the description of $existing"
  success "Updated $existing"
}

# merge_pr <url> <merge|squash> <subject> <repo dir> <remote>
# Merges a PR once GitHub has computed that it can, then fetches.
merge_pr() {
  local url="$1" method="$2" subject="$3" repo="$4" remote="$5" state="" i
  if $DRY_RUN; then
    dry "gh pr merge $url --$method --subject \"$subject\""
    return 0
  fi
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    state=$(gh pr view "$url" --json mergeable --jq .mergeable)
    [ "$state" != "UNKNOWN" ] && break
    sleep 5
  done
  [ "$state" = "MERGEABLE" ] || die "PR is not mergeable ($state): $url"
  confirm "Merge $url ($method)?"
  gh pr merge "$url" "--$method" --subject "$subject" >/dev/null || die "gh pr merge failed: $url"
  git -C "$repo" fetch -q "$remote"
  success "Merged $url"
}

# supersede_builds <dist branch> <current build branch> <current PR url>
# Closes older open build PRs for the same dist branch: they would conflict
# with the current one, which already includes their changes.
supersede_builds() {
  local dist_branch="$1" current="$2" url="$3" old
  for old in $(gh pr list -R "$DIST_REPO" --base "$dist_branch" --state open --json url,headRefName \
      --jq ".[] | select(.headRefName | startswith(\"build/$dist_branch-\")) | select(.headRefName != \"$current\") | .url"); do
    if $DRY_RUN; then
      dry "gh pr close $old --delete-branch (superseded by $current)"
      continue
    fi
    confirm "Close $old, superseded by ${url:-$current}?"
    gh pr close "$old" --comment "Superseded by ${url:-$current}." --delete-branch >/dev/null
    success "Closed $old"
  done
}

# ─── Phase 2: builds → dist ───────────────────────────────────────────────────
DIST_PR_LTS=""
DIST_PR_RC=""

set_dist_pr() { # <lts|rc> <url>
  if [ "$1" = lts ]; then DIST_PR_LTS="$2"; else DIST_PR_RC="$2"; fi
}

build_line() { # <lts|rc>
  local line="$1" src_branch dist_branch marker marker_desc
  if [ "$line" = lts ]; then
    src_branch="$LTS_BRANCH"; dist_branch="$DIST_LTS"
    marker='@license Angular v18'; marker_desc='has the `@license Angular v18` header'
  else
    src_branch="$RC_BRANCH"; dist_branch="$DIST_RC"
    marker='@angular/core/rxjs-interop'; marker_desc='imports `@angular/core/rxjs-interop` (Angular 20)'
  fi
  info "Phase 2: $src_branch → dist $dist_branch"

  if [ "$line" = rc ] && ! git -C "$SRC_DIR" merge-base --is-ancestor "$REMOTE/$LTS_BRANCH" "$REMOTE/$RC_BRANCH"; then
    warn "$RC_BRANCH does not contain the latest $LTS_BRANCH yet (merge the sync PR, or use --merge)."
    if $DRY_RUN; then
      dry "would ask whether to build $RC_BRANCH anyway"
    else
      confirm "Build $RC_BRANCH anyway?"
    fi
  fi

  local sha short prev
  sha=$(git -C "$SRC_DIR" rev-parse "$REMOTE/$src_branch")
  short=$(git -C "$SRC_DIR" rev-parse --short=7 "$sha")
  prev=$(git -C "$DIST_DIR" show "$DIST_REMOTE/$dist_branch:sbom/$SBOM_FILE" 2>/dev/null |
    jq -r '.metadata.component.version // empty' 2>/dev/null || true)
  if [ "$prev" = "$sha" ]; then
    success "dist $dist_branch already has the build of $short — skipping"
    return 0
  fi
  local build_branch="build/$dist_branch-$short" existing
  local title="Updated build from gateway-management-extensions $src_branch ($short)"
  existing=$(open_pr_url "$DIST_REPO" "$dist_branch" "$build_branch")
  if [ -n "$existing" ]; then
    success "A PR with this build is already open: $existing"
    set_dist_pr "$line" "$existing"
    finish_build "$dist_branch" "$build_branch" "$existing" "$title"
    return 0
  fi

  local changes
  changes=$(pr_list "$SRC_DIR" "$prev" "$sha" "$SRC_REPO")
  local prev_short="${prev:0:7}"
  echo "  Builds $short; previous dist build: ${prev_short:-unknown}"
  if [ -n "$changes" ]; then
    echo "  Adds:"
    printf '%s\n' "$changes" | sed 's/^/    /'
  fi

  local body
  body="Build of gateway-management-extensions \`$src_branch\` at $short.${changes:+ It adds:

$changes}

Files:
- \`resources/$JS_FILE\`: the new build. It $marker_desc and has no \`ngDevMode\`.
- \`sbom/$SBOM_FILE\`: the CycloneDX SBOM of this build. Its version is $short, and its SHA-256 matches the \`.js\`."
  if [ "$line" = lts ]; then
    body="$body

When \`$DIST_LTS\` is merged into \`$DIST_RC\` after this, both files will conflict. Keep \`$DIST_RC\`'s copies (see \`CONTRIBUTING.md\`)."
  elif [ -n "$DIST_PR_LTS" ]; then
    body="$body

The matching \`$DIST_LTS\` build is in #${DIST_PR_LTS##*/}."
  fi

  # A branch from an earlier run that never got its PR holds this same build
  # (its name has the commit): open the PR from it instead of building again.
  if ! $DRY_RUN && remote_has_branch "$DIST_DIR" "$DIST_REMOTE" "$build_branch"; then
    publish "$DIST_DIR" "$DIST_REMOTE" "$DIST_REPO" "$build_branch" "$dist_branch" "$title" "$body"
    set_dist_pr "$line" "$PR_URL"
    finish_build "$dist_branch" "$build_branch" "$PR_URL" "$title"
    return 0
  fi

  local wt="$TMP_ROOT/build-$line" out
  add_worktree "$SRC_DIR" "$wt" --detach "$sha"
  info "Building $src_branch@$short"
  yarn_build "$wt" "build-$line"
  out="$wt/target/generated-resources"

  grep -q "$marker" "$out/$JS_FILE" || die "$JS_FILE does not contain '$marker' — wrong Angular line?"
  ! grep -q ngDevMode "$out/$JS_FILE" || die "$JS_FILE contains ngDevMode — the build is broken"
  local sbom_version sbom_hash js_hash
  sbom_version=$(jq -r '.metadata.component.version' "$out/$SBOM_FILE")
  sbom_hash=$(jq -r '.metadata.component.hashes[]? | select(.alg == "SHA-256") | .content' "$out/$SBOM_FILE")
  js_hash=$(sha256 "$out/$JS_FILE")
  [ "$sbom_version" = "$sha" ] || die "SBOM version $sbom_version does not match $sha"
  [ "$sbom_hash" = "$js_hash" ] || die "SBOM SHA-256 does not match $JS_FILE"
  success "Build checked: marker present, no ngDevMode, SBOM matches"

  local dwt="$TMP_ROOT/dist-$line"
  add_worktree "$DIST_DIR" "$dwt" --detach "$DIST_REMOTE/$dist_branch"
  cp "$out/$JS_FILE" "$dwt/resources/$JS_FILE"
  cp "$out/$SBOM_FILE" "$dwt/sbom/$SBOM_FILE"
  git -C "$dwt" add "resources/$JS_FILE" "sbom/$SBOM_FILE"
  git -C "$dwt" commit -q -m "$title"

  publish "$dwt" "$DIST_REMOTE" "$DIST_REPO" "$build_branch" "$dist_branch" "$title" "$body"
  set_dist_pr "$line" "$PR_URL"
  finish_build "$dist_branch" "$build_branch" "$PR_URL" "$title"
}

# finish_build <dist branch> <build branch> <PR url> <title>
finish_build() {
  supersede_builds "$1" "$2" "$3"
  if $MERGE_PRS && [ -n "$3" ]; then
    merge_pr "$3" squash "$4 (#${3##*/})" "$DIST_DIR" "$DIST_REMOTE"
  fi
}

# ─── Phase 3: dist rc-lts → rc ────────────────────────────────────────────────
# Pushed to rc directly, as a merge commit and without a PR: a squash would
# drop rc-lts from rc's history, and every later forward would conflict again.
phase_forward() {
  info "Phase 3: dist $DIST_LTS → $DIST_RC"
  # The build phase may have just merged PRs into both branches.
  git -C "$DIST_DIR" fetch -q "$DIST_REMOTE"
  local src="$DIST_REMOTE/$DIST_LTS" dst="$DIST_REMOTE/$DIST_RC"
  if git -C "$DIST_DIR" merge-base --is-ancestor "$src" "$dst"; then
    success "$DIST_RC already contains $DIST_LTS — skipping"
    return 0
  fi
  local wt="$TMP_ROOT/forward"
  add_worktree "$DIST_DIR" "$wt" --detach "$dst"
  git -C "$wt" -c merge.autoStash=false merge --no-ff --no-commit "$src" >/dev/null 2>&1 || true
  # The build files always stay rc's own; the merge must not change them.
  git -C "$wt" checkout "$dst" -- "resources/$JS_FILE" "sbom/$SBOM_FILE"
  git -C "$wt" add "resources/$JS_FILE" "sbom/$SBOM_FILE"
  if [ -n "$(git -C "$wt" ls-files -u)" ]; then
    fail "Other files conflict:"
    wait_for_conflicts "$wt" "git add"
  fi
  # rc-lts build commits only touch the files rc keeps, so after a build the
  # merge often changes nothing; skip it rather than add an empty merge.
  if git -C "$wt" diff --cached --quiet "$dst"; then
    git -C "$wt" merge --abort 2>/dev/null || true
    success "Nothing to forward: $DIST_LTS only has changes to the build files, which $DIST_RC keeps — skipping"
    return 0
  fi
  git -C "$wt" commit -q --no-edit -m "Merge $DIST_LTS into $DIST_RC (keep $DIST_RC build files)"

  local unexpected
  unexpected=$(git -C "$wt" diff --name-only "$src" HEAD |
    grep -v -x -e "resources/$JS_FILE" -e "sbom/$SBOM_FILE" -e "dashboards/gateways_dashboard.json" || true)
  [ -z "$unexpected" ] || { fail "Unexpected differences from $DIST_LTS:"; printf '%s\n' "$unexpected" | sed 's/^/    /'; die "Make $DIST_RC match $DIST_LTS outside the build files and the dashboard (see the dist CONTRIBUTING.md)"; }
  git -C "$wt" diff --quiet "$dst" HEAD -- "resources/$JS_FILE" "sbom/$SBOM_FILE" ||
    die "The merge changed $DIST_RC's build files"
  success "Merged; $DIST_RC keeps its own build files. Changes:"
  git -C "$wt" diff --stat "$dst" HEAD | sed 's/^/    /'

  if $DRY_RUN; then
    dry "git push $DIST_REMOTE HEAD:refs/heads/$DIST_RC"
    return 0
  fi
  confirm "Push the merge commit straight to dist $DIST_RC (no PR)?"
  git -C "$wt" push -q "$DIST_REMOTE" "HEAD:refs/heads/$DIST_RC" ||
    die "Push to $DIST_RC was rejected (did it move meanwhile?). Re-run with --forward-only"
  FORWARD_SHA=$(git -C "$wt" rev-parse --short=7 HEAD)
  success "Pushed $FORWARD_SHA to $DIST_RC"
}

# ─── Main ─────────────────────────────────────────────────────────────────────
[ -e "$SRC_DIR/.git" ] || die "Not a git checkout: $SRC_DIR"
[ -f "$ALLOWED_DIVERGENCE_FILE" ] || die "Missing $ALLOWED_DIVERGENCE_FILE"
if $DO_BUILD || $DO_FORWARD; then
  [ -d "$DIST_DIR" ] || die "Dist checkout not found: $DIST_DIR (set DIST_DIR)"
fi
$DRY_RUN && warn "Dry run: nothing will be pushed, created or merged"

info "Fetching"
git -C "$SRC_DIR" fetch -q "$REMOTE"
if $DO_BUILD || $DO_FORWARD; then
  git -C "$DIST_DIR" fetch -q "$DIST_REMOTE"
fi

if $DO_SYNC; then
  phase_sync
  if $MERGE_PRS && [ -n "$SYNC_PR_URL" ]; then
    merge_pr "$SYNC_PR_URL" merge "Merge master into $RC_BRANCH (#${SYNC_PR_URL##*/})" "$SRC_DIR" "$REMOTE"
  fi
fi

if $DO_BUILD; then
  [ "$ONLY_LINE" = rc ] || build_line lts
  [ "$ONLY_LINE" = lts ] || build_line rc
fi

if $DO_FORWARD; then
  phase_forward
fi

info "Done"
[ -z "$SYNC_PR_URL" ] || echo "  sync PR:     $SYNC_PR_URL"
[ -z "$DIST_PR_LTS" ] || echo "  dist $DIST_LTS: $DIST_PR_LTS"
[ -z "$DIST_PR_RC" ]  || echo "  dist $DIST_RC:     $DIST_PR_RC"
[ -z "$FORWARD_SHA" ] || echo "  forward:     $FORWARD_SHA pushed to dist $DIST_RC"
