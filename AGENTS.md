# AGENTS.md

## What this is

Shared Makefile snippets (`.mk/*.mk`), and the scripts some of them run, that other `leinardi/*`
repositories fetch into their own `.mk/` and `scripts/` with `scripts/bootstrap-mk-common.sh`, pinned
to a tag (usually the moving `v1`). Consumers
run `make mk-common-update` to pick up a new release, so a change here reaches every repository that
pins `v1` the next time it refreshes; there it shows up only as a diff of the fetched files, which
is easy to wave through.

It is also a pre-commit hook repository (`.pre-commit-hooks.yaml`) with one hook,
`check-license-headers`, which consumers pin by release and configure in a `.license-headers.conf`.

## Common commands

```bash
make check               # pre-commit on all files (checkmake, shellcheck, actionlint, yamllint, markdownlint, prettier, licence headers, …)
make check-stage         # pre-commit on the staged files only
make test                # snippet smoke test and pinned recipe dry-runs; the bootstrap and the licence header check, offline
make test-rust-pin-bump  # rust.mk's rust-pin-bump for real against local git fixtures (cargo, git, python3; offline)
make test-rust-run       # rust.mk's rust-run for real on a scratch crate, stamped and unstamped (cargo; offline)
make test-release        # the release scripts on two fictional applications (cargo, git, jq, curl, tar)
make pre-commit-install  # installs the pre-commit and commit-msg hooks
scripts/check-license-headers.sh  # the licence header check alone (also a pre-commit hook)
```

This repository includes its snippets straight from `.mk/` (see `Makefile`); it does not bootstrap
itself like a consumer.

## Layout

| Path | What lives there |
| --- | --- |
| `.mk/*.mk` | the shared snippets; every file a consumer lists in `MK_COMMON_FILES` is fetched from here |
| `scripts/bootstrap-mk-common.sh` | the bootstrap consumers copy once; it updates itself from the pinned tag |
| `scripts/release-conf.sh`, `release-policy.sh`, `release.sh`, `app-release-bump.sh`, `flathub-*` | the release of a Meson-built Rust application, fetched by a consumer that lists them in `MK_COMMON_SCRIPTS` and configured by its `build-aux/release.conf` (README, "The release configuration") |
| `tests/release/` | `make test-release` and the `release-scripts` CI job: a Rust crate of its own that runs those scripts on the two applications of `fixtures/`, with a fake `gh` and local git repositories |
| `Makefile.sample` | the canonical consumer `Makefile` (`MK_COMMON_FILES` / `MK_LOCAL_FILES` split) |
| `scripts/test-mk.sh`, `scripts/test-bootstrap.sh` | the tests behind `make test`: snippet smoke test and the `RECIPES` dry-runs, bootstrap with a fake `git`/`curl` (`scripts/testdata/bootstrap-v1.21.0.sh` is the last one that fetched no scripts, kept as it was) |
| `scripts/test-rust-pin-bump.sh` | `make test-rust-pin-bump` and the `rust-pin-bump` CI job: `rust.mk`'s `rust-pin-bump` run for real (real cargo, local `file://` git repositories, a cargo wrapper for the moves a pin-only step never makes) |
| `scripts/test-rust-run.sh` | `make test-rust-run` and a step of the `rust-pin-bump` CI job: `rust.mk`'s `rust-run` run for real (real cargo, a scratch crate printing its stamp compiled in and at run time), default, `RUST_RUN_UNSTAMPED=1` and beside a runner the workspace configures |
| `scripts/test-mk-defaults.sh`, `scripts/testdata/mk-defaults.golden` | the whole `make -n` output of `rust.mk`, `rust-release.mk`, `image.mk` and `web.mk` with no opt-in set, compared byte for byte; `--update` rewrites it, only for an intended change of a default (a `v2`) |
| `.pre-commit-hooks.yaml`, `scripts/check-license-headers.sh` | the `check-license-headers` hook consumers take from here, and this repository's own header check |
| `.license-headers.conf` | what that hook asks of this repository's files; the README documents the format |
| `scripts/test-license-headers.sh` | the offline test of the hook, run from a copy in another repository as pre-commit does, with a negative control for every rule |
| `.github/workflows/ci.yaml` | `pre-commit-all`, `mk-smoke`, `rust-pin-bump` and `release-scripts` gate, the reviewdog jobs annotate pull requests, `ci-result` is the one required check of CI |
| `.github/workflows/ai-review.yaml` | reviews every pull request with [ai-code-review](https://github.com/leinardi/ai-code-review); the settings are in `.ai-code-review.yaml` ([Pull request reviews](#pull-request-reviews)) |

## Invariants

- **Backward compatible within `v1`.** A target, variable or default that consumers rely on is never
  removed or renamed, and a default is never changed in a way that changes what an existing consumer
  runs. A breaking change is a `v2`.
- **Every snippet has an include guard** (`ifndef MK_COMMON_<NAME>_INCLUDED`) and documents its
  public targets with `##`, so `make help` lists them.
- **Configurable through `?=` variables**, never by editing the snippet in the consumer: consumers
  overwrite `.mk/` on every refresh, so a local edit to a fetched file is lost.
- **The bootstrap script is fetched by itself too.** A change to it must keep working when it is run
  by an older copy of itself. It downloads everything into a staging directory, from the exact
  commit it records, and installs only once every download succeeded, with the version file last: a
  failed refresh changes nothing. `scripts/test-bootstrap.sh` holds it to that.
- **The fetched scripts are committed by their consumers**, whose CI runs them before any `make`: they
  may read nothing but the consumer's own files. What differs between applications is a key of
  `build-aux/release.conf` or an optional file, never a condition on a name. A key is as public as a
  variable: within `v1` none is removed, and a new one is optional.
- **The hook runs from pre-commit's clone, on a consumer's machine.** It reads the repository of the
  current directory, never its own, and keeps to bash 3.2 and any awk (macOS, and mawk on Debian).
  Its keywords in `.license-headers.conf` are as public as a variable: within `v1` none changes its
  meaning, and no default becomes stricter.
- **Recipes are shell run by `make`:** `make test` parses them and dry-runs the few pinned in
  `scripts/test-mk.sh`'s `RECIPES` table, but runs none of them, so a recipe change needs running by
  hand in a consumer (e.g. with `make -n <target>` and then for real).

## Validation matrix

Run before considering an edit done. `make check` applies to every row.

| You edited | Run |
| --- | --- |
| `.mk/*.mk` | `make test`; then the changed target in a consumer, `make -n <target>` and for real. A new or changed recipe gets a `RECIPES` line in `scripts/test-mk.sh`. `rust.mk`'s `rust-pin-bump` (its embedded script included): `make test-rust-pin-bump` too. `rust.mk`'s `rust-run` or the stamps: `make test-rust-run` too |
| `scripts/bootstrap-mk-common.sh` | `make test`; then in a consumer, `make mk-common-update` with `MK_COMMON_VERSION` set to the branch |
| `scripts/release*.sh`, `scripts/app-release-bump.sh`, `scripts/flathub-*`, `tests/release/**` | `make test-release`; then in a consumer, against a scratch clone or a bare mirror, never Flathub itself |
| `scripts/test-*.sh` | `make test`; break what the test guards once and see it fail |
| `scripts/check-license-headers.sh`, `.pre-commit-hooks.yaml` | `make test`; break the changed rule once and see it fail; then in a consumer, `pre-commit try-repo <this checkout> check-license-headers --all-files --verbose` |
| `.license-headers.conf` | `make check`, `make test` |
| `Makefile`, `Makefile.sample` | `make help`, `make test` |
| `.github/workflows/**` | `pre-commit run actionlint --all-files` |
| `.pre-commit-config.yaml` | `make check` (it is the change's own test) |
| `*.md` | `make check`: markdownlint holds prose to 100 columns; tables, code blocks and headings are exempt |

## Licence headers

Every tracked shell script, `jq` filter, Rust source, `.mk` snippet and the `Makefile` carries the
MIT header, dated with the year of the file's first commit; `scripts/check-license-headers.sh` (an
always-run pre-commit hook) fails on any that lacks it, as `.license-headers.conf` tells it to. Copy
the header from an existing file, or use the IntelliJ copyright profile in `.idea/copyright/`.
`Makefile.sample` has none: consumers copy it as their own `Makefile`. The snippets and the scripts
are fetched into consumers with their header; the hook skips them there, where the `Makefile` sets
`MK_COMMON_FILES` and `MK_COMMON_SCRIPTS`. It does not set them here, so here they are checked.

## Pull request reviews

[ai-code-review](https://github.com/leinardi/ai-code-review) reviews every pull request with Claude
(`.github/workflows/ai-review.yaml`, settings in `.ai-code-review.yaml`; the versions on `main`
count). The App `leinardi-ai-review-public` posts the results. It replaces CodeRabbit: do not comment
`@coderabbitai` any more.

- **It starts by itself** when a pull request is opened, marked ready or pushed to. Comment `/review`,
  with nothing else in the comment, to get a review again or after a failed one. Every review uses the
  maintainer's Claude plan, so push finished work, not every small step.
- **One comment is the summary**, edited after each round: the result, the open findings and a prompt
  with all of them. New findings on the diff also get inline comments. Older reviews are hidden.
- **Check each finding against the code.** Fix it, or answer in its conversation why it does not hold:
  the next round reads the answer. Conversations about fixed findings are resolved automatically.
- **The required check `ai-code-review (main)`** is green when nothing blocks the merge, yellow while
  there is no result, and red for blocking findings or a failed review; its text gives the reason.
- **Approvals:** the App approves the maintainer's pull requests when nothing blocks them. It never
  approves those of bots, such as Dependabot, or from forks: they get the comment, the check and,
  where something blocks, a request for changes, and the maintainer decides. A fork's pull request
  needs a `/review` from the maintainer for each commit.
- A push makes the approval outdated, and a pull request has to be up to date with `main`: update it
  once, right before the merge.

## Commit messages

All commits MUST be [Conventional Commits 1.0.0](https://www.conventionalcommits.org/en/v1.0.0/)
**with a scope**: `<type>(<scope>)[!]: <description>`, optional blank-line body and footers.
Enforced by the `conventional-pre-commit` `commit-msg` hook (`--force-scope`) and by the
`conventional-commits` CI job. Types: `feat`, `fix`, `docs`, `test`, `refactor`, `perf`, `build`,
`ci`, `chore`, `style`, `revert`. Use the snippet name as the scope. Examples:
`fix(go): quote the package list in go-fmt-check`, `ci(ci): add the ci-result job`.

Release versions are derived by `svu` (in the reusable `simple-tag-and-release` workflow) from the
commits since the last tag, so a wrong type ships a wrong version:

| Release | Commit | Example |
| --- | --- | --- |
| major | any type with `!` before the colon, or a `BREAKING CHANGE:` footer | `feat(go)!: rename GO_CMD to GO_MAIN` (a `v2`, never inside `v1`) |
| minor | `feat` | `feat(go): add the go-lint target` |
| patch | `fix` | `fix(help): keep a consumer's goal` |
| none | everything else: `perf`, `refactor`, `build`, `ci`, `chore`, `docs`, `style`, `test`, `revert` | `docs(readme): fix a link` |

The highest bump among the commits wins; with only "none" commits since the last tag, a release with
no version fails with "nothing to bump".

**Pick the type by whether consumers should receive the change, not by what kind of change it is.**
Anything that changes what a fetched file (`.mk/*.mk`, the bootstrap, a release script) or the
published hook (`.pre-commit-hooks.yaml`, `scripts/check-license-headers.sh`) does is `fix` (or
`feat`), even when it is a performance improvement, a refactor or a revert. A change to
comments only in a fetched file (a licence header, a typo) may be `docs` or `chore`; it reaches
consumers with the next release. A `revert` of a shipped `feat` or `fix` is itself a `fix`. `svu`
matches `feat`/`fix` anywhere in the subject (e.g. `prefix:` counts as `fix:`), so avoid a word
ending in `feat` or `fix` directly before a colon in other subjects. PRs land as merge commits, so
every commit counts, not just the PR title. See [CONTRIBUTING.md](CONTRIBUTING.md#releasing).

## Project skills

- `.agents/skills/adversarial-review/` — how to review a change to this repository. `.claude/skills`
  is a symlink to `.agents/skills`.
