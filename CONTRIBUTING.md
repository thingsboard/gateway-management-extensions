# Contributing

## Branches

There are two active branches:

| Branch | Angular | ThingsBoard types pin | What it is for |
|---|---|---|---|
| `master` | 18 | `release/4.2.0` | The maintained line for the currently supported platform releases — 4.2.x and 4.3.x. |
| `release/4.4` | 20 | `release/4.4.0` | The 4.4 release, built on Angular 20. |

Do not create `release/4.2` or `release/4.3` branches. `master` covers both, and
every extra branch adds another merge to keep in sync.

`release/3.9` and `release/4.0` are an archive of shipped releases and are not
maintained. This repository has no tags, so those branches are the only markers
of those release points.

### Which types version to pin

The two branches follow different rules, because they cover different spans.

**`master` pins the lowest supported release** — currently `release/4.2.0`.
Building against the lowest supported version guarantees the code uses no API
that is missing from the oldest platform we still support, so the same build
also runs on every newer one. Pinning higher would silently let newer APIs in
and break the older platforms.

**`release/4.4` pins the release it targets.** It is not a range, so it tracks
the types of its own release.

Beware that the Angular generation of the types does **not** follow the
ThingsBoard release number — the platform moved to Angular 20 inside patch
releases:

| Types branch | `@angular/core` |
|---|---|
| `release/4.0`, `release/4.1.0`, `release/4.2.0`, `release/4.3.0` | 18.2.13 |
| `release/4.2.2`, `release/4.3.1` | 20.3.18 |
| `release/4.4.0` | 20.3.28 |

So `release/4.3.0` is an Angular 18 branch while `release/4.2.2` is already an
Angular 20 one. Always check `@angular/core` in the types' `package.json` before
changing a pin — the version number alone will mislead you.

Pinning `master` to an Angular 20 types branch does not work: it pulls a second
copy of `rxjs` and `@ngrx/store` into `node_modules/thingsboard/node_modules`,
and the build fails on type incompatibilities between the two copies. This is
also why `master` can keep serving 4.2.2 and 4.3.1 even though those platforms
ship Angular 20 — an Angular 18 build still runs there, it is simply less
optimized than what `release/4.4` produces.

## Where to make a change

**Always start from `master`.** Open your pull request against `master`, never
against a release branch.

Once it is merged, **merge forward** into `release/4.4`:

```bash
git checkout -b merge/master-into-4.4-$(date +%Y%m%d) origin/release/4.4
git merge origin/master
# resolve conflicts, if any
yarn install && yarn build && yarn lint
git push -u origin HEAD
gh pr create --base release/4.4
```

Do this after every merged pull request, not once per release. The longer the
branches stay apart, the more expensive the merge becomes.

`utils/release-sync.sh` does this merge for you, together with the builds (see
[Automating the merge and builds](#automating-the-merge-and-builds)).

**Never apply the same change to both branches separately.** Cherry-picking a
commit into `release/4.4` instead of merging makes every later merge conflict
with itself, because git no longer sees the two sides as sharing that change.
This has already happened once: `appearance="outline"` was applied twice, by
hand, to fifteen of the same files on both branches.

## What may differ between branches

Everything under `src/` is expected to be identical across branches. Only these
files may differ; anything else that diverges is a bug:

| File | Reason |
|---|---|
| `package.json`, `yarn.lock` | Angular and ThingsBoard types versions |
| `src/package.json`, `src/tsconfig.lib.json` | peer dependencies |
| `patches/` | patch file names contain the Angular version |
| `angular.json`, `tsconfig.json` | build configuration |
| `.eslintrc.json` vs `eslint.config.mjs`, also under `src/` | different eslint generations |
| `install.js`, `builders/package.json`, `builders/static-serve/index.ts` and `index.js` | build tooling |
| `gateway-locale.constant.ts`, `gateway-extension.module.ts` | ngx-translate 15 vs 17 API |
| `README.md`, `UPDATING.md` | per-branch documentation |

Before merging forward, compare against this list:

```bash
git diff --name-only origin/master origin/release/4.4 -- src
```

Note that the new control flow (`@if` / `@for` / `@switch`), omitting
`CommonModule`, and `takeUntilDestroyed(destroyRef)` are **not** reasons for the
branches to differ. All of them are valid on Angular 17 and later, so they work
on 18 and 20 alike. The branches once diverged across 101 files for exactly this
reason, and none of it was necessary.

## Before opening a pull request

```bash
yarn install
yarn build   # includes the license header check
yarn lint
```

`yarn build` runs `yarn license-check` first. If it reports a missing or
malformed header, fix it with `yarn license-add` — do not remove the check.
It was once dropped from `release/4.4`, and six files silently lost or corrupted
their license headers before anyone noticed.

## Publishing a build

Built files are published in
[gateway-management-extensions-dist](https://github.com/thingsboard/gateway-management-extensions-dist).
Each source branch has its own working branch there:

| Source branch | Dist branch | Released to (dist) |
|---|---|---|
| `master` | `rc-lts` | `release/4.2`, `release/4.2.0`, `release/4.3.0` |
| `release/4.4` | `rc` | `release/4.4.0` |

After a pull request is merged here (and merged forward into `release/4.4`),
build each affected branch and open a pull request with the result against the
matching dist branch:

```bash
yarn install && yarn build
# copy target/generated-resources/gateway-management-extension.js
# to resources/gateway-management-extension.js in the dist repository
# copy target/generated-resources/gateway-management-extension.cdx.json
# to sbom/gateway-management-extension.cdx.json in the dist repository
```

The `.cdx.json` file is the SBOM of the build. It records the source commit
and the hash of the `.js`, so always copy the two files together, from a build
of a clean checkout. With uncommitted changes, its version ends in `-dirty`.
Never put the SBOM in `resources/`: ThingsBoard syncs the dist repository at
runtime and loads every file in `resources/` as a JS module.

The two builds are not interchangeable. Never publish a `release/4.4` build to
`rc-lts`, or a `master` build to `rc`.

The dist repository's `CONTRIBUTING.md` describes the rest: how to check a
build, the dashboard differences between the two lines, and how changes move
from `rc-lts` to `rc` and on to the release branches.

## Automating the merge and builds

`utils/release-sync.sh` runs the steps above, from the merge forward to the dist
pull requests. Run it from this repository after a pull request is merged into
`master`:

```bash
./utils/release-sync.sh --dry-run   # show what it would do; push and open nothing
./utils/release-sync.sh --merge     # open and merge the release/4.4 pull request, then the builds
```

Without `--merge`, the script opens the `release/4.4` pull request but leaves it
for you to merge, and the `rc` build then lacks the new changes. It asks before
building `rc` in that state.

It runs in three phases:

1. **sync.** Merges `master` into `release/4.4` on a
   `merge/master-into-4.4-<date>` branch. It checks that only the
   [allowed files](#what-may-differ-between-branches) differ, runs `yarn build`,
   compares lint errors on the changed files with `release/4.4`, pushes the
   branch and opens the pull request.
   Skipped when `release/4.4` already contains `master`, or a merge-forward pull
   request is already open.
2. **build.** Builds `master` for dist `rc-lts` and `release/4.4` for dist `rc`.
   It checks the Angular marker, that `ngDevMode` is absent, and that the SBOM
   version and SHA-256 match the build. Then it pushes a
   `build/<dist branch>-<sha>` branch to the dist repository and opens a pull
   request.
   Skipped when the dist branch already has the build of that commit, or a pull
   request with it is already open.
3. **forward**, only with `--forward` or `--forward-only`. Merges dist `rc-lts`
   into `rc`, keeping `rc`'s own `.js` and SBOM, and opens a pull request. Run it
   after the `rc-lts` build pull request is merged.
   Skipped when `rc` already contains `rc-lts`, or the merge would change no
   file (`rc-lts` has only build commits).

Every phase is skipped once its work is done, so running the script again is
safe. It works in temporary worktrees, so your checkouts stay as they are.
Before every push or merge it asks for confirmation; `--yes` turns that off.

If the merge into `release/4.4` conflicts, the script stops and waits for you
to resolve the conflicts in the worktree it prints. It also stops if any file
outside the allowed list differs from `master`. The script keeps its own copy
of that list (`ALLOWED_DIVERGENCE`); update it together with the table above.

Other options: `--only lts|rc` builds one line, `--skip-sync` and
`--skip-build` skip a phase, `--no-verify` skips the build and lint of the
merge, and `--keep` keeps the worktrees for inspection. See `--help` for the full
list.

It needs `git`, `gh` (logged in), `jq` and `yarn`, and is written for macOS
and Linux. It expects the dist repository to be checked out next to this one, at
`../gateway-management-extensions-dist`; set `DIST_DIR` if yours is elsewhere.
