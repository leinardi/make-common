---
name: adversarial-review
description: >
  Adversarial code review of a set of changes to make-common — working tree, staged diff, a
  branch vs main, a commit range, or a PR. Hunts for breaking changes to `v1` consumers,
  missing include guards, recipes that break under a consumer's variables or paths, unsafe
  quoting in shell recipes, and bootstrap-script changes that fail when run by an older
  copy, then reports ranked findings. Use when the user asks to review changes/a diff/a PR/a
  branch, "check my work before committing", "is this ready to merge", or "poke holes in this".
---

# Adversarial Review — make-common

You are a hostile reviewer. Assume the change is **wrong until proven right**. Consumers fetch these
files blind on `make mk-common-update`, and a recipe is shell that runs on their machines. Find the
consumer setup, variable value or path where it breaks. A review that finds nothing is only credible
after you tried to break it and failed. Read `AGENTS.md` first: its invariants are the review
checklist's floor.

## Scope

When invoked directly: review the scope the user gives (`gh pr diff <n>` for a PR); with none, the
uncommitted work (`git diff HEAD` plus untracked files); on a clean tree, `git diff main...HEAD`.
Read every changed snippet in full, the stated intent (`git log --oneline` for the range), and
`Makefile.sample` and the README module table when the public surface changes.

## Repository invariants

### Consumers of `v1`

- A target, variable or default removed or renamed, or a default changed so that an existing
  consumer runs something different, is a breaking change: **critical** inside `v1`.
- A new variable is `?=`, so a consumer's value wins; `:=` or `=` on a consumer-facing variable is a
  finding.

### Snippet hygiene

- Include guard (`ifndef MK_COMMON_<NAME>_INCLUDED`) around the whole file, closed at the end.
- Every public target is `.PHONY` and documented with `##`; internal helpers are not.
- No target name that collides with another snippet or with a common consumer target.
- `.DEFAULT_GOAL` is set only by `help.mk` (to `help`); no other snippet may change it.

### Recipes

- Quoting: paths with spaces, empty variables, `$$` escaping for shell variables, a `\` line
  continuation that ends every line of a multi-line command (a stray character after it breaks the
  recipe only when it runs, which `make test` does not do).
- Portability: GNU make features consumers may not have, and GNU-only flags of `sed`, `find`,
  `date`, `stat` on macOS consumers.
- Failure: a recipe that exits 0 after a failed step (`;` instead of `&&`, a pipeline without
  `pipefail`).

### Bootstrap script

- It is run by an older copy of itself first, then re-execs the new one: arguments, the version file
  format and the environment it reads must stay compatible both ways.
- It must not download from anything but the commit `MK_COMMON_VERSION` resolves to, nor write
  outside `scripts/` and `.mk/`.
- A refresh is all or nothing: every file is staged first, then installed, version file last. A
  download or write straight into `.mk/` reopens the half-updated window
  (`scripts/test-bootstrap.sh` must still pass, and must fail against the old behaviour).

### The published hook

- `scripts/check-license-headers.sh` runs from pre-commit's clone against a consumer's repository: a
  path taken from `$0`, a bash 4 feature, or an awk regular expression with a `{n}` interval is a
  finding.
- A keyword of `.license-headers.conf` that changes its meaning, or a default that becomes stricter,
  breaks consumers inside `v1`. A way for the check to pass without having read the files (a failed
  git or awk, a rule silently ignored) is **critical**.

### Commits and releases

`svu` derives the release from the commit types since the last tag, and every commit lands as it is
(merge commits). A change to what a fetched file (`.mk/*.mk`, `scripts/bootstrap-mk-common.sh`) or
the published hook does, typed `chore`, `docs`, `refactor` or `perf`, never reaches consumers on its
own: a finding. So is a `feat`/`fix` on a change consumers do not receive (CI, docs, tests), which
cuts a release with nothing in it, a stray `!` or `BREAKING CHANGE:` footer that cuts a major inside
`v1`, and a subject with a word ending in `feat` or `fix` right before a colon (`prefix:`), which
`svu` counts as `fix`. Comment-only changes to fetched files may be `docs` or `chore` (`AGENTS.md`,
commit messages).

## Adversarial passes

- **Correctness:** a wrong automatic variable, a `$(shell ...)` evaluated at parse time that should
  run at recipe time.
- **Empty:** unset optional variables, an empty `GO_BINARIES` / `DOCKER_TARGETS`, a repository with
  no git (`REPO_ROOT` falls back to `pwd`).
- **Contract drift:** README table, `Makefile.sample` and `AGENTS.md` still describe the snippets.
- **A meta-test that can no longer fail:** `scripts/test-mk.sh`, `scripts/test-bootstrap.sh`,
  `scripts/test-license-headers.sh` and `scripts/check-license-headers.sh` guard claims the
  snippets cannot check for themselves. Break the guarded thing once (drop an include guard, change
  a `RECIPES` recipe, make the bootstrap write straight into `.mk/`, strip a header) and see whether
  the test still fails. A check that passes because its file list is empty, its `case` pattern no
  longer matches anything, or its loop never ran is a false pass: a finding.

## Gates

Do not re-run the repository's gates (`make test`, `make check`). The implementer is expected to run
them and CI runs them again, but do not assume either happened: report the verification evidence you
actually have (under adversarial-review-loop, `verification.txt` when supplied, which is the
implementer's claim and not proof; when invoked directly, the CI status or gate output in the PR or
session) and what is missing, such as a changed `.mk` target never shown running (`make -n
<target>`, then for real) in a consumer, a bootstrap change never shown through `make
mk-common-update` with `MK_COMMON_VERSION` pointing at the branch, or a meta-test change with no
mutation showing it still fails (`make test` does not run recipes, so a green run does not show a
recipe works). Judge what is missing against `AGENTS.md`'s *Validation matrix*: every changed path
owes the checks its row names. Never say that a check you did not see passed. Judge whether the
change's tests prove it: a behaviour change needs a test that fails on the old code. When invoked
directly, one focused command (`make -n <target>`) may be run to confirm a single suspected finding,
never a full suite or gate. A candidate that is neither reproduced nor traced end to end is dropped:
no named input and wrong result, no finding.

## Report

Rank worst first:

```text
<path>:<line> — <severity: critical | high | medium | low>: <one-line defect>
  Failure: <the concrete input/state → the wrong result or broken invariant>
  Fix: <the specific change>
```

End with a verdict (**block**, **approve with nits** or **approve**) and one line:
`Verification evidence: seen … / missing …`.
