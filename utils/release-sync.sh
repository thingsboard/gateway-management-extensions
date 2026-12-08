#!/usr/bin/env bash
#
# Merges master forward into release/4.4, builds both lines and opens the
# pull requests, following CONTRIBUTING.md here and in the dist repository.
#
#   1. sync      master → release/4.4: merge branch + PR (optionally merged)
#   2. build     master → dist rc-lts, release/4.4 → dist rc: build + PR each
#   3. forward   dist rc-lts → rc merge-forward PR, keeping rc's build files
#
# Each phase is idempotent: if the target already contains the source (or the
# dist branch already holds a build of that commit), it is skipped. All work is
# done in temporary worktrees, so your checkouts are never touched.
#
# Written for macOS (bash 3.2, BSD tools) and Linux. Requires git, gh, jq, yarn.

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

# Files allowed to differ between master and release/4.4 (CONTRIBUTING.md,
# "What may differ between branches"). Shell glob patterns.
ALLOWED_DIVERGENCE="
package.json
yarn.lock
src/package.json
src/tsconfig.lib.json
patches/*
angular.json
tsconfig.json
.eslintrc.json
src/.eslintrc.json
eslint.config.mjs
src/eslint.config.mjs
install.js
builders/package.json
builders/static-serve/index.ts
builders/static-serve/index.js
src/app/gateway/shared/models/gateway-locale.constant.ts
src/app/gateway/gateway-extension.module.ts
README.md
UPDATING.md
"

DRY_RUN=false
AUTO_YES=false
MERGE_SYNC_PR=false
VERIFY=true
KEEP=false
DO_SYNC=true
DO_BUILD=true
DO_FORWARD=false
ONLY_LINE=""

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
           then push a build/<branch>-<sha> branch and open a PR in the dist repository.
           A line is skipped when the dist branch already has that commit's build.
  forward  Merge dist $DIST_LTS into $DIST_RC, keeping $DIST_RC's .js and SBOM, and
           open a PR. Run it after the $DIST_LTS build PR is merged.

Options:
  --merge            Merge the sync PR (merge commit, never squash) before
                     building, so the $DIST_RC build contains it. Asks first unless --yes.
  --only lts|rc      Build only one line.
  --skip-sync        Skip the sync phase.
  --skip-build       Skip the build phase.
  --forward          Also run the forward phase (dist $DIST_LTS → $DIST_RC).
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
    --merge) MERGE_SYNC_PR=true ;;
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
  local file="$1" pattern found=1
  set -f # the patterns must not be expanded against the current directory
  for pattern in $ALLOWED_DIVERGENCE; do
    # shellcheck disable=SC2254
    case "$file" in $pattern) found=0; break ;; esac
  done
  set +f
  return $found
}

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/release-sync.XXXXXX")"
WORKTREES=""

# add_worktree <repo dir> <path> <git worktree add args...>
add_worktree() {
  local repo="$1" path="$2"
  shift 2
  git -C "$repo" worktree add -q "$path" "$@"
  WORKTREES="$WORKTREES $repo|$path"
}

cleanup() {
  local code=$? entry repo path
  if [ -n "$WORKTREES" ]; then
    if $KEEP; then
      info "Kept worktrees:"
      for entry in $WORKTREES; do echo "    ${entry#*|}"; done
    else
      for entry in $WORKTREES; do
        repo="${entry%%|*}"; path="${entry#*|}"
        git -C "$repo" worktree remove --force "$path" 2>/dev/null || true
      done
      for entry in $WORKTREES; do git -C "${entry%%|*}" worktree prune 2>/dev/null || true; done
    fi
  fi
  $KEEP || rm -rf "$TMP_ROOT"
  [ $code -eq 0 ] || fail "Exited with code $code"
}
trap cleanup EXIT

open_pr_url() { # <repo> <head branch> <base branch>
  gh pr list -R "$1" --head "$2" --base "$3" --state open --json url --jq '.[0].url // empty' 2>/dev/null
}

# Lists the PRs that landed between two commits, as "- <prefix>#N Title",
# skipping the merge-forward PRs themselves.
pr_list() { # <repo dir> <from> <to> <link prefix>
  local repo="$1" from="$2" to="$3" prefix="$4" range
  if [ -n "$from" ] && git -C "$repo" cat-file -e "$from^{commit}" 2>/dev/null; then
    range="$from..$to"
  else
    return 0
  fi
  git -C "$repo" log --reverse --format='%s%x1f%b%x1e' "$range" | awk -v p="$prefix" '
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

lint_errors() { # <worktree> <files...> → "file rule" lines with counts
  local wt="$1"; shift
  [ $# -gt 0 ] || return 0
  (cd "$wt" && npx eslint -f json "$@" 2>/dev/null || true) |
    jq -r '.[] | .filePath as $f | .messages[] | select(.severity == 2) | "\($f | sub(".*/src/"; "src/")) \(.ruleId)"' 2>/dev/null |
    sort | uniq -c
}

phase_sync() {
  info "Phase 1: $LTS_BRANCH → $RC_BRANCH"
  local src="$REMOTE/$LTS_BRANCH" dst="$REMOTE/$RC_BRANCH"
  if git -C "$SRC_DIR" merge-base --is-ancestor "$src" "$dst"; then
    success "$RC_BRANCH already contains $LTS_BRANCH ($(git -C "$SRC_DIR" rev-parse --short "$src")) — skipping"
    return 0
  fi

  local existing
  existing=$(gh pr list -R "$SRC_REPO" --base "$RC_BRANCH" --state open --json url,headRefName \
    --jq '[.[] | select(.headRefName | startswith("merge/master-into-4.4-"))][0].url // empty')
  if [ -n "$existing" ]; then
    warn "A merge-forward PR is already open: $existing"
    SYNC_PR_URL="$existing"
    return 0
  fi

  local branch wt
  branch="merge/master-into-4.4-$(date +%Y%m%d)"
  if git -C "$SRC_DIR" ls-remote --exit-code --heads "$REMOTE" "$branch" >/dev/null 2>&1; then
    branch="$branch-$(date +%H%M)"
  fi
  wt="$TMP_ROOT/sync"
  echo "  Brings in:"
  pr_list "$SRC_DIR" "$(git -C "$SRC_DIR" merge-base "$src" "$dst")" "$src" "" | sed 's/^/    /'

  if $DRY_RUN; then
    add_worktree "$SRC_DIR" "$wt" --detach "$dst"
  else
    add_worktree "$SRC_DIR" "$wt" -B "$branch" "$dst"
  fi
  if ! git -C "$wt" -c merge.autoStash=false merge --no-ff --no-edit "$src" -m "Merge master into $RC_BRANCH" >/dev/null 2>&1; then
    fail "Merge has conflicts:"
    git -C "$wt" diff --name-only --diff-filter=U | sed 's/^/    /'
    warn "Resolve them in $wt (git add + git commit), then press Enter; type 'abort' to stop."
    local answer
    read -r answer </dev/tty
    [ "$answer" != "abort" ] || die "Aborted"
    [ -z "$(git -C "$wt" ls-files -u)" ] || die "Unresolved conflicts remain"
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
    die "Make them match $LTS_BRANCH, or, if the difference is intended, add them to ALLOWED_DIVERGENCE and to the table in CONTRIBUTING.md"
  fi
  success "Only allowed files differ from $LTS_BRANCH"

  local lint_note=""
  if $VERIFY; then
    info "Building the merge (yarn install && yarn build)"
    (cd "$wt" && yarn install --frozen-lockfile --silent >"$TMP_ROOT/sync-install.log" 2>&1) ||
      die "yarn install failed, see $TMP_ROOT/sync-install.log (use --keep)"
    (cd "$wt" && yarn build >"$TMP_ROOT/sync-build.log" 2>&1) ||
      die "yarn build failed, see $TMP_ROOT/sync-build.log (use --keep)"
    success "yarn build passed"

    info "Comparing lint on changed files with $RC_BRANCH"
    local changed="" before="" after=""
    changed=$(git -C "$wt" diff --name-only --diff-filter=M "$dst" HEAD -- 'src/*.ts' 'src/*.html' | tr '\n' ' ')
    if [ -n "$changed" ]; then
      # shellcheck disable=SC2086
      git -C "$wt" checkout -q "$dst" -- $changed
      # shellcheck disable=SC2086
      before=$(lint_errors "$wt" $changed)
      # shellcheck disable=SC2086
      git -C "$wt" checkout -q HEAD -- $changed
    fi
    # shellcheck disable=SC2086
    after=$(lint_errors "$wt" $(git -C "$wt" diff --name-only --diff-filter=AM "$dst" HEAD -- 'src/*.ts' 'src/*.html'))
    local new_lint
    new_lint=$(diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed -n 's/^> *//p' || true)
    if [ -n "$new_lint" ]; then
      warn "New lint errors compared with $RC_BRANCH (count file rule):"
      printf '%s\n' "$new_lint" | sed 's/^/    /'
      lint_note=$'\n\n`yarn lint` reports errors on the changed files that `'"$RC_BRANCH"'` does not have:\n\n```\n'"$new_lint"$'\n```'
    else
      success "No new lint errors on the changed files"
      lint_note=$'\n\n`yarn lint` shows no new errors on the changed files.'
    fi
  fi

  local body
  body="Sync of master into $RC_BRANCH. It brings in:

$(pr_list "$SRC_DIR" "$(git -C "$SRC_DIR" merge-base "$src" "$dst")" "$src" "")

Only the allowed files differ from \`master\` (CONTRIBUTING.md).$($VERIFY && echo ' `yarn build` passes.')$lint_note"

  if $DRY_RUN; then
    dry "git push -u $REMOTE $branch"
    dry "gh pr create --base $RC_BRANCH --head $branch --title \"Merge master into $RC_BRANCH\""
    printf '%s\n' "$body" | sed 's/^/    | /'
    return 0
  fi
  confirm "Push $branch and open a PR against $RC_BRANCH?"
  git -C "$wt" push -q -u "$REMOTE" "$branch"
  SYNC_PR_URL=$(gh pr create -R "$SRC_REPO" --base "$RC_BRANCH" --head "$branch" \
    --title "Merge master into $RC_BRANCH" --body "$body")
  success "Opened $SYNC_PR_URL"
}

merge_sync_pr() {
  [ -n "$SYNC_PR_URL" ] || return 0
  if $DRY_RUN; then
    dry "gh pr merge $SYNC_PR_URL --merge"
    return 0
  fi
  info "Merging $SYNC_PR_URL (merge commit)"
  local state i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
    state=$(gh pr view "$SYNC_PR_URL" --json mergeable --jq .mergeable)
    [ "$state" != "UNKNOWN" ] && break
    sleep 5
  done
  [ "$state" = "MERGEABLE" ] || die "PR is not mergeable ($state): $SYNC_PR_URL"
  confirm "Merge $SYNC_PR_URL with a merge commit?"
  local number
  number="${SYNC_PR_URL##*/}"
  gh pr merge "$SYNC_PR_URL" --merge --subject "Merge master into $RC_BRANCH (#$number)" >/dev/null
  git -C "$SRC_DIR" fetch -q "$REMOTE"
  success "Merged: $(git -C "$SRC_DIR" log -1 --format='%h %s' "$REMOTE/$RC_BRANCH")"
}

# ─── Phase 2: builds → dist ───────────────────────────────────────────────────
DIST_PR_LTS=""
DIST_PR_RC=""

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
  existing=$(open_pr_url "$DIST_REPO" "$build_branch" "$dist_branch")
  if [ -n "$existing" ]; then
    success "A PR with this build is already open: $existing"
    [ "$line" = lts ] && DIST_PR_LTS="$existing" || DIST_PR_RC="$existing"
    return 0
  fi

  local changes
  changes=$(pr_list "$SRC_DIR" "$prev" "$sha" "$SRC_REPO")
  local prev_short="${prev:0:7}"
  echo "  Builds $short; previous dist build: ${prev_short:-unknown}"
  [ -z "$changes" ] || echo "  Adds:"
  [ -n "$changes" ] && printf '%s\n' "$changes" | sed 's/^/    /'

  local wt="$TMP_ROOT/build-$line" out
  add_worktree "$SRC_DIR" "$wt" --detach "$sha"
  info "Building $src_branch@$short"
  (cd "$wt" && yarn install --frozen-lockfile --silent >"$TMP_ROOT/build-$line-install.log" 2>&1) ||
    die "yarn install failed, see $TMP_ROOT/build-$line-install.log (use --keep)"
  (cd "$wt" && yarn build >"$TMP_ROOT/build-$line.log" 2>&1) ||
    die "yarn build failed, see $TMP_ROOT/build-$line.log (use --keep)"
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
  if $DRY_RUN; then
    add_worktree "$DIST_DIR" "$dwt" --detach "$DIST_REMOTE/$dist_branch"
  else
    add_worktree "$DIST_DIR" "$dwt" -B "$build_branch" "$DIST_REMOTE/$dist_branch"
  fi
  cp "$out/$JS_FILE" "$dwt/resources/$JS_FILE"
  cp "$out/$SBOM_FILE" "$dwt/sbom/$SBOM_FILE"
  local title="Updated build from gateway-management-extensions $src_branch ($short)"
  git -C "$dwt" add "resources/$JS_FILE" "sbom/$SBOM_FILE"
  git -C "$dwt" commit -q -m "$title"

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

  if $DRY_RUN; then
    dry "git push -u $DIST_REMOTE $build_branch"
    dry "gh pr create -R $DIST_REPO --base $dist_branch --title \"$title\""
    printf '%s\n' "$body" | sed 's/^/    | /'
    return 0
  fi
  confirm "Push $build_branch and open a PR against dist $dist_branch?"
  git -C "$dwt" push -q -u "$DIST_REMOTE" "$build_branch"
  local url
  url=$(gh pr create -R "$DIST_REPO" --base "$dist_branch" --head "$build_branch" --title "$title" --body "$body")
  success "Opened $url"
  [ "$line" = lts ] && DIST_PR_LTS="$url" || DIST_PR_RC="$url"
}

# ─── Phase 3: dist rc-lts → rc ────────────────────────────────────────────────
phase_forward() {
  info "Phase 3: dist $DIST_LTS → $DIST_RC"
  local src="$DIST_REMOTE/$DIST_LTS" dst="$DIST_REMOTE/$DIST_RC"
  if git -C "$DIST_DIR" merge-base --is-ancestor "$src" "$dst"; then
    success "$DIST_RC already contains $DIST_LTS — skipping"
    return 0
  fi
  local branch="merge/rc-lts-into-rc-$(date +%Y%m%d)" existing
  existing=$(open_pr_url "$DIST_REPO" "$branch" "$DIST_RC")
  if [ -n "$existing" ]; then
    success "Already open: $existing"
    return 0
  fi
  # Detached: the branch is only created on the remote, by the push below.
  local wt="$TMP_ROOT/forward"
  add_worktree "$DIST_DIR" "$wt" --detach "$dst"
  git -C "$wt" -c merge.autoStash=false merge --no-ff --no-commit "$src" >/dev/null 2>&1 || true
  # The build files always stay rc's own; the merge must not change them.
  git -C "$wt" checkout "$dst" -- "resources/$JS_FILE" "sbom/$SBOM_FILE"
  git -C "$wt" add "resources/$JS_FILE" "sbom/$SBOM_FILE"
  if [ -n "$(git -C "$wt" ls-files -u)" ]; then
    fail "Other files conflict:"
    git -C "$wt" diff --name-only --diff-filter=U | sed 's/^/    /'
    warn "Resolve them in $wt (git add), then press Enter; type 'abort' to stop."
    local answer
    read -r answer </dev/tty
    [ "$answer" != "abort" ] || die "Aborted"
    [ -z "$(git -C "$wt" ls-files -u)" ] || die "Unresolved conflicts remain"
  fi
  # rc-lts build commits only touch the files rc keeps, so after a build the
  # merge often changes nothing. A PR for that would only move history.
  if git -C "$wt" diff --cached --quiet "$dst"; then
    git -C "$wt" merge --abort 2>/dev/null || true
    success "Nothing to forward: $DIST_LTS only has changes to the build files, which $DIST_RC keeps — skipping"
    return 0
  fi
  git -C "$wt" commit -q --no-edit -m "Merge $DIST_LTS into $DIST_RC"

  local unexpected
  unexpected=$(git -C "$wt" diff --name-only "$src" HEAD |
    grep -v -x -e "resources/$JS_FILE" -e "sbom/$SBOM_FILE" -e "dashboards/gateways_dashboard.json" || true)
  [ -z "$unexpected" ] || { fail "Unexpected differences from $DIST_LTS:"; printf '%s\n' "$unexpected" | sed 's/^/    /'; die "Make $DIST_RC match $DIST_LTS outside the build files and the dashboard (see the dist CONTRIBUTING.md)"; }
  git -C "$wt" diff --quiet "$dst" HEAD -- "resources/$JS_FILE" "sbom/$SBOM_FILE" ||
    die "The merge changed $DIST_RC's build files"
  success "Merged; $DIST_RC keeps its own build files"

  local body
  body="Merge-forward of \`$DIST_LTS\` into \`$DIST_RC\`. \`resources/$JS_FILE\` and \`sbom/$SBOM_FILE\` keep \`$DIST_RC\`'s copies (CONTRIBUTING.md). Only the allowed files differ from \`$DIST_LTS\`."
  if $DRY_RUN; then
    dry "git push $DIST_REMOTE HEAD:refs/heads/$branch"
    dry "gh pr create -R $DIST_REPO --base $DIST_RC --title \"Merge $DIST_LTS into $DIST_RC\""
    printf '%s\n' "$body" | sed 's/^/    | /'
    return 0
  fi
  confirm "Push $branch and open a PR against dist $DIST_RC?"
  git -C "$wt" push -q "$DIST_REMOTE" "HEAD:refs/heads/$branch"
  success "Opened $(gh pr create -R "$DIST_REPO" --base "$DIST_RC" --head "$branch" --title "Merge $DIST_LTS into $DIST_RC" --body "$body")"
}

# ─── Main ─────────────────────────────────────────────────────────────────────
[ -d "$SRC_DIR/.git" ] || [ -f "$SRC_DIR/.git" ] || die "Not a git checkout: $SRC_DIR"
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
  if $MERGE_SYNC_PR; then
    merge_sync_pr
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
[ -z "$SYNC_PR_URL" ] || echo "  sync PR:      $SYNC_PR_URL"
[ -z "$DIST_PR_LTS" ] || echo "  dist $DIST_LTS: $DIST_PR_LTS"
[ -z "$DIST_PR_RC" ]  || echo "  dist $DIST_RC:     $DIST_PR_RC"
