#!/usr/bin/env bash
#
# MIT License
#
# Copyright (c) 2026 Roberto Leinardi
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.
#
# Tests scripts/check-license-headers.sh offline, in scratch repositories, the way pre-commit runs
# it: from a copy of the hook that lies in another repository. First with this repository's own
# .license-headers.conf, then with the configurations a consumer can write. Each rule has its
# negative control: the same file with that one thing broken, which must be listed.
#
# expect() compares the exit status and the whole list of files, so a file listed beside the
# expected ones fails a case as surely as a missing one.

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

# A git hook exports GIT_DIR, GIT_INDEX_FILE and friends; the scratch repositories must not inherit
# them, or "git add" below would write into the real index.
while IFS= read -r var; do
	unset "$var"
done < <(env | sed -n 's/^\(GIT_[A-Z_]*\)=.*/\1/p')

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASS=0
FAIL=0
STATUS=0
pass() {
	PASS=$((PASS + 1))
	echo "ok   - $1"
}
fail() {
	FAIL=$((FAIL + 1))
	echo "FAIL - $1: $2"
	while IFS= read -r line; do printf '       %s\n' "$line"; done <"$WORK/out"
}

# --- The hook, as pre-commit finds it ---

# What pre-commit clones: the manifest and the script it names, in a repository of their own. It
# tracks a file without a header, so a check that read its own repository would list that file.
CACHE="$WORK/cache"
mkdir -p "$CACHE/scripts"
cp "$ROOT/.pre-commit-hooks.yaml" "$CACHE/"
cp "$ROOT/scripts/check-license-headers.sh" "$CACHE/scripts/"
cp "$ROOT/.license-headers.conf" "$CACHE/"
printf 'echo cache\n' >"$CACHE/scripts/cache-only.sh"
git init -q "$CACHE"
git -C "$CACHE" add -A
HOOK="$CACHE/$(sed -n 's/^  entry: //p' "$ROOT/.pre-commit-hooks.yaml")"

R=""
# Starts a scratch repository.
new_repo() {
	R="$WORK/$1"
	mkdir -p "$R"
	git init -q "$R"
}
# put <path> <content>: writes and adds a file.
put() {
	mkdir -p "$(dirname "$R/$1")"
	printf '%s\n' "$2" >"$R/$1"
	git -C "$R" add -- "$1"
}
conf() { printf '%s\n' "$1" >"$R/.license-headers.conf"; }
run() {
	STATUS=0
	(cd "$R/${DIR:-.}" && "$HOOK" "$@") >"$WORK/out" 2>&1 || STATUS=$?
}
# expect <name> <status> [<file>...]: the result of the last run. The check sorts files within one
# list as git does.
expect() {
	local name="$1" status="$2" listed want=""
	shift 2
	if [[ $# -gt 0 ]]; then
		want=$(printf '%s\n' "$@")
	fi
	listed=$(sed -n 's/^  \([^ ].*\)/\1/p' "$WORK/out")
	if [[ $STATUS -ne $status ]]; then
		fail "$name" "exit status $STATUS, not $status"
	elif [[ $listed != "$want" ]]; then
		fail "$name" "the files listed are not the expected ones ($want)"
	else
		pass "$name"
	fi
}
# says <name> <text>: the output of the last run holds the text.
says() {
	if grep -qF -- "$2" "$WORK/out"; then
		pass "$1"
	else
		fail "$1" "the output does not say: $2"
	fi
}
silent_on() {
	if grep -qF -- "$2" "$WORK/out"; then
		fail "$1" "the output says: $2"
	else
		pass "$1"
	fi
}
# with_file <path> <content> <name> <status> [<file>...]: a run with one more tracked file.
with_file() {
	local path="$1"
	put "$path" "$2"
	shift 2
	run
	expect "$@"
	git -C "$R" rm -q --cached -- "$path"
	rm -f -- "$R/$path"
}
repeated() { for _ in $(seq 1 "$2"); do printf '%s\n' "$1"; done; }

echo "# this repository's own configuration"

# The header exactly as this repository's files carry it (lines 2-24 of the checker), with the year
# of the file under test.
mit() { sed -n '2,24p' "$HOOK" | sed "s/Copyright (c) [0-9-]* /Copyright (c) $1 /"; }

new_repo self
cp "$ROOT/.license-headers.conf" "$R/"
put .mk/good.mk "$(mit 2025)"$'\n\nifndef X\nendif'
put Makefile "$(mit 2025-2026)"$'\n\nall:'
put scripts/bootstrap-mk-common.sh "$(mit 2025)"
put Makefile.sample 'all:'
put config.yaml 'key: value'
put README.md '# Title'
run
expect "a tree with every header passes" 0
says "Makefile.sample, YAML and Markdown are not governed" "3 files checked"

with_file .mk/bare.mk $'ifndef X\nendif' "a snippet without a header" 1 .mk/bare.mk
with_file scripts/empty.sh "" "a file holding an empty line" 1 scripts/empty.sh
with_file scripts/other.sh "$(mit 2026 | sed 's/Roberto Leinardi/Someone Else/')" \
	"a header with another copyright holder" 1 scripts/other.sh
with_file scripts/no-year.sh "$(mit 2026 | sed 's/(c) 2026/(c)/')" \
	"a header with no year" 1 scripts/no-year.sh
with_file scripts/gpl.sh $'#!/usr/bin/env bash\n#\n# Copyright (c) 2026 Roberto Leinardi\n#\n# This program is free software: you can redistribute it and/or modify' \
	"a header from another licence" 1 scripts/gpl.sh
with_file scripts/partial.sh "$(mit 2026 | grep -v 'above copyright notice')" \
	"a header that lacks one required line" 1 scripts/partial.sh
# The last required line is the sixteenth of the header, and the window holds 30.
with_file scripts/edge.sh "$(repeated '#' 14 && mit 2026)" "a header ending on the window's last line" 0
with_file scripts/late.sh "$(repeated '#' 15 && mit 2026)" "a header ending one line past the window" 1 scripts/late.sh

# make-common sets no MK_COMMON_FILES, so the snippets and the bootstrap are its own to check.
with_file scripts/bootstrap-mk-common.sh 'echo' \
	"the bootstrap is governed where it is not fetched" 1 scripts/bootstrap-mk-common.sh
put scripts/bootstrap-mk-common.sh "$(mit 2025)"

printf 'echo untracked\n' >"$R/scripts/untracked.sh"
run
expect "an untracked file is not checked" 0
git -C "$R" add scripts/untracked.sh
run
expect "a file staged and not yet committed is checked" 1 scripts/untracked.sh
git -C "$R" rm -qf scripts/untracked.sh

rm -f "$R/.mk/good.mk"
run
expect "a tracked file deleted in the working tree is skipped" 0

echo "# how it is run"

DIR=scripts run
expect "from a subdirectory" 0
run some-file
expect "an argument is refused" 2
R_SAVED="$R"
R="$WORK"
run
expect "outside a repository" 2
says "outside a repository, why" "not inside a git working tree"
R="$R_SAVED"
rm "$R/.license-headers.conf"
run
expect "no configuration" 2
says "no configuration, why" "no readable .license-headers.conf"
cp "$ROOT/.license-headers.conf" "$R/"

# A git that prints part of the list and then fails.
mkdir -p "$WORK/bin"
REAL_GIT=$(command -v git)
cat >"$WORK/bin/git" <<EOF
#!/bin/sh
if [ "\$1" = ls-files ]; then
	printf 'Makefile\\0'
	exit 128
fi
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$WORK/bin/git"
PATH="$WORK/bin:$PATH" run
expect "git failing to list the files" 2
says "git failing to list the files, why" "git could not list the tracked files"

# An awk that cannot read the headers, though it reads the Makefile.
cat >"$WORK/bin/awk" <<EOF
#!/bin/sh
case "\$1" in
-v) exit 2 ;;
esac
exec "$(command -v awk)" "\$@"
EOF
chmod +x "$WORK/bin/awk"
rm "$WORK/bin/git"
PATH="$WORK/bin:$PATH" run
expect "awk failing" 2
says "awk failing, why" "awk could not read the governed files"
rm "$WORK/bin/awk"

echo "# a consumer: patterns, make-common's files, several licenses"

GOOD='# Copyright 2026 Ann Author.'
BAD='echo'
new_repo consumer
conf 'exempt vendor/
exempt src/gen.rs
exempt */testdata/*.rs

license Foreign
  govern src/foreign.rs
  text Copyright 2020 OTHER CORP

license Own
  window 5
  govern *.rs
  govern .mk/*.mk
  govern tools/run-*
  govern /Makefile
  govern *.sh
  regex ^Copyright [0-9]{4} Ann Author\.$'
put Makefile "$GOOD"'
MK_COMMON_FILES := help.mk \
                   rust.mk pre-commit.mk \
                   web.mk # the last one
MK_LOCAL_FILES := local.mk'
for name in help rust pre-commit web; do put ".mk/$name.mk" "$BAD"; done
put .mk/local.mk "$GOOD"
put scripts/bootstrap-mk-common.sh "$BAD"
put vendor/deep/x.rs "$BAD"
put src/gen.rs "$BAD"
put src/testdata/x.rs "$BAD"
put src/lib.rs "/*
 * Copyright 2026 Ann Author.
 */"
put src/foreign.rs '// Copyright 2020 OTHER CORP'
put tools/run-it "$GOOD"
put tools/other "$BAD"
put sub/Makefile "$BAD"
run
expect "exemptions, a continued MK_COMMON_FILES and the bootstrap are skipped" 0
says "only the governed files are counted" "5 files checked"

with_file .mk/unlisted.mk "$BAD" "a snippet MK_COMMON_FILES does not name" 1 .mk/unlisted.mk
with_file sub/help.mk "$BAD" "a pattern with a slash starts at the root" 0
with_file sub/.mk/help.mk "$BAD" "a pattern with a slash starts at the root, below a directory" 0
with_file src/vendor/x.rs "$BAD" "an exempt directory is the one at the root" 1 src/vendor/x.rs
with_file src/testdatax/x.rs "$BAD" "a directory named like an exempt one" 1 src/testdatax/x.rs
with_file src/testdata/x.sh "$BAD" "an exemption holds for its own pattern only" 1 src/testdata/x.sh
with_file tools/run-that "$BAD" "a * at the end of a path" 1 tools/run-that
with_file a/b/c.rs "$BAD" "a pattern without a slash matches at any depth" 1 a/b/c.rs
with_file src/foreign.rs "$GOOD" "the first license that governs a file is the one it needs" 1 src/foreign.rs
put src/foreign.rs '// Copyright 2020 OTHER CORP'
with_file src/claims.rs '// Copyright 2020 OTHER CORP' \
	"another license's header is not accepted elsewhere" 1 src/claims.rs
with_file src/late.rs "$(repeated '//' 5)
// Copyright 2026 Ann Author." "window sets how far the header is looked for" 1 src/late.rs

# The whole list is reported, over both licenses, in one run.
put src/foreign.rs "$BAD"
put src/a.rs "$BAD"
put src/z.rs "$BAD"
run
expect "every offending file is listed" 1 src/foreign.rs src/a.rs src/z.rs
put src/foreign.rs '// Copyright 2020 OTHER CORP'
git -C "$R" rm -qf src/a.rs src/z.rs

ln -s ../tools/other "$R/src/link.rs"
git -C "$R" add src/link.rs
run
expect "a symbolic link is not judged" 0
git -C "$R" rm -qf src/link.rs
ln -s a.rs "$R/src/link.rs"
git -C "$R" add src/link.rs
with_file src/a.rs "$BAD" "its governed target is, under its own name only" 1 src/a.rs
git -C "$R" rm -qf src/link.rs

put moved/x.rs "$BAD"
mv "$R/moved" "$WORK/moved"
ln -s "$WORK/moved" "$R/moved"
run
expect "a path below a directory replaced by a link is not judged" 0
git -C "$R" rm -q --cached moved/x.rs
rm -f "$R/moved"

# In a merge conflict the index names the path once per side.
OWN=$(git -C "$R" hash-object -w "$R/src/lib.rs")
git -C "$R" rm -q --cached src/lib.rs
for stage in 1 2 3; do printf '100644 %s %s\tsrc/lib.rs\n' "$OWN" "$stage"; done |
	git -C "$R" update-index --index-info
run
says "a path in a merge conflict is judged once" "5 files checked"
git -C "$R" add src/lib.rs

# root reads every file, whatever its mode.
if [[ $(id -u) -ne 0 ]]; then
	chmod 000 "$R/src/lib.rs"
	run
	expect "a file that cannot be read" 1 src/lib.rs
	says "a file that cannot be read, why" "cannot be read"
	chmod 644 "$R/src/lib.rs"
fi

if [[ $(id -u) -ne 0 ]]; then
	put src/deep/er/x.rs "$BAD"
	put src/deep/vendor/x.txt "$BAD"
	chmod 000 "$R/src/deep"
	run
	expect "a file below a directory that cannot be searched" 1 src/deep/er/x.rs
	says "a file below a directory that cannot be searched, why" "cannot be read"
	chmod 755 "$R/src/deep"
	mv "$R/src/deep/er" "$WORK/er"
	run
	expect "a directory deleted in the working tree is skipped" 0
	git -C "$R" rm -rq --cached src/deep
	rm -f "$R/src/deep/vendor/x.txt"
fi

echo "# the forms of MK_COMMON_FILES"

for form in 'MK_COMMON_FILES       := help.mk rust.mk pre-commit.mk web.mk' \
	'MK_COMMON_FILES ?= help.mk rust.mk
MK_COMMON_FILES += pre-commit.mk web.mk' \
	'MK_COMMON_FILES=help.mk rust.mk pre-commit.mk web.mk'; do
	put Makefile "$GOOD
$form"
	run
	expect "${form//$'\n'/; }" 0
done
put Makefile "$GOOD
#MK_COMMON_FILES := help.mk rust.mk pre-commit.mk web.mk
MK_LOCAL_FILES := help.mk"
run
expect "a list that is commented out exempts nothing" 1 \
	.mk/help.mk .mk/pre-commit.mk .mk/rust.mk .mk/web.mk scripts/bootstrap-mk-common.sh


# What counts is the value the bootstrap gets, so .mk/local.mk has no header from here on.
put .mk/local.mk "$BAD"
ALL='help.mk rust.mk pre-commit.mk web.mk'
# shellcheck disable=SC2016  # make expands it
CALL='MK_COMMON_BOOTSTRAP := $(shell "$(MK_COMMON_BOOTSTRAP_SCRIPT)" \
  "$(MK_COMMON_DIR)" \
  "$(MK_COMMON_FILES)")'
# makefile <name> <lines> <status> [<file>...]: a run with these lines in the Makefile.
makefile() {
	local name="$1"
	put Makefile "$GOOD"$'\n'"$2"
	shift 2
	run
	expect "$name" "$@"
}
makefile "a := replaces the names before it" "MK_COMMON_FILES := local.mk
MK_COMMON_FILES := $ALL
$CALL" 1 .mk/local.mk
makefile "a = does too, also with no bootstrap call" "MK_COMMON_FILES = local.mk
MK_COMMON_FILES = $ALL" 1 .mk/local.mk
makefile "a ?= after a := sets nothing" "MK_COMMON_FILES := $ALL
MK_COMMON_FILES ?= local.mk
$CALL" 1 .mk/local.mk
makefile "a comment runs over a continued line" "MK_COMMON_FILES := $ALL # not \\
MK_COMMON_FILES += local.mk
$CALL" 1 .mk/local.mk
makefile "a += before the bootstrap call counts" "MK_COMMON_FILES := $ALL
MK_COMMON_FILES += local.mk
$CALL" 0
makefile "an export counts" "export MK_COMMON_FILES := $ALL local.mk
$CALL" 0
makefile "an include before a plain := does not matter" "include settings.mk
MK_COMMON_FILES := $ALL local.mk
$CALL" 0
makefile "nor does one after the first use, or a recipe" "MK_COMMON_FILES := $ALL local.mk
$CALL
include \$(addprefix .mk/,\$(MK_COMMON_FILES))
update:
ifdef VERBOSE
	@echo updating
endif
	MK_COMMON_FILES=\"\$(MK_COMMON_FILES)\" ./scripts/bootstrap.sh" 0
makefile "a name that only contains MK_COMMON_FILES is another variable" "X := \$(MK_COMMON_FILES_DIR)
MK_COMMON_FILES := $ALL local.mk" 0

# MK_COMMON_SCRIPTS is read in the same way, for the scripts the bootstrap fetches.
put .mk/local.mk "$GOOD"
put scripts/release.sh "$BAD"
put scripts/local.sh "$GOOD"
makefile "a script MK_COMMON_SCRIPTS does not name" "MK_COMMON_FILES := $ALL
$CALL" 1 scripts/release.sh
makefile "the scripts MK_COMMON_SCRIPTS names are skipped" "MK_COMMON_FILES := $ALL
MK_COMMON_SCRIPTS := release.sh refs.jq
$CALL" 0
put scripts/local.sh "$BAD"
makefile "and no other one, local ones included" "MK_COMMON_FILES := $ALL
MK_COMMON_SCRIPTS := release.sh
$CALL" 1 scripts/local.sh
put .mk/release.sh "$BAD"
makefile "nor one of that name in .mk" "MK_COMMON_FILES := $ALL
MK_COMMON_SCRIPTS := release.sh local.sh
$CALL" 1 .mk/release.sh
git -C "$R" rm -qf .mk/release.sh scripts/local.sh
makefile "a list of scripts only make can tell" "MK_COMMON_FILES := $ALL
MK_COMMON_SCRIPTS := \$(MORE)
$CALL" 2
says "a list of scripts only make can tell, why" "cannot tell which files MK_COMMON_SCRIPTS names"
git -C "$R" rm -qf scripts/release.sh
put .mk/local.mk "$BAD"

# unclear <name> <lines> <text>: the Makefile is refused, with the text as the reason.
unclear() {
	makefile "$1" "$2" 2
	says "$1, why" "cannot tell which files MK_COMMON_FILES names without running make: Makefile $3"
}
unclear "a list in another variable" "MK_COMMON_FILES := $ALL \$(MORE)
$CALL" "line 2 holds more than plain file names"
unclear "a list in a conditional" "MK_COMMON_FILES := $ALL
ifdef MORE
MK_COMMON_FILES += local.mk
endif
$CALL" "line 4 sets it inside a conditional"
unclear "a list in the body of a define" "MK_COMMON_FILES := $ALL
define HELP
MK_COMMON_FILES += local.mk
endef
$CALL" "line 4 sets it inside a conditional or a define"
unclear "a list from a command" "MK_COMMON_FILES != ls .mk
$CALL" "line 2 sets it with override, private or !="
unclear "a list set with override" "override MK_COMMON_FILES := $ALL
$CALL" "line 2 sets it with override"
unclear "a list set with define" "define MK_COMMON_FILES
$ALL
endef
$CALL" "line 2 sets it with eval, define"
unclear "a list set with eval" "\$(eval MK_COMMON_FILES := $ALL)
$CALL" "line 2 sets it with eval"
unclear "a list undefined" "MK_COMMON_FILES := $ALL
undefine MK_COMMON_FILES
$CALL" "line 3 sets it with eval, define or undefine"
unclear "an include between the list and its use" "MK_COMMON_FILES := $ALL
include settings.mk
$CALL" "line 3 includes a file that may set it"
unclear "an include after the list, which only a recipe uses" "MK_COMMON_FILES := $ALL
include settings.mk
update:
	./scripts/bootstrap.sh \"\$(MK_COMMON_FILES)\"" "line 3 includes a file that may set it"

# However the list reaches the bootstrap, what is added below does not.
while IFS= read -r use; do
	unclear "a list changed below: $use" "MK_COMMON_FILES := $ALL
$use
MK_COMMON_FILES += local.mk" "line 4 sets it after its use on line 3"
done <<'EOF'
X := $(shell $(S) "$(MK_COMMON_FILES)")
X = $(shell $(S) "$(MK_COMMON_FILES)")
BOOT != ./scripts/bootstrap.sh "$(MK_COMMON_FILES)"
BOOT := $(shell ./scripts/bootstrap.sh $(MK_COMMON_FILES:%=%))
BOOT := $(shell X="a#b" ./scripts/bootstrap.sh "$(MK_COMMON_FILES)")
	BOOT := $(shell ./scripts/bootstrap.sh "$(MK_COMMON_FILES)")
LIST := $(MK_COMMON_FILES)
EOF
unclear "a list replaced below the bootstrap call" "MK_COMMON_FILES := $ALL
$CALL
MK_COMMON_FILES := local.mk" "line 6 sets it after its use on line 3"
unclear "a list changed below a call in a conditional" "MK_COMMON_FILES := $ALL
ifdef NEVER
$CALL
endif
MK_COMMON_FILES := local.mk" "line 8 sets it after its use on line 4"
unclear "a list changed after a tab, with no rule above" "MK_COMMON_FILES := $ALL
$CALL
	MK_COMMON_FILES += local.mk" "line 6 sets it after its use on line 3"

echo "# file names"

new_repo names
conf 'license Own
  govern *.rs
  regex ^Copyright [0-9]{4} Ann Author\.$'
for name in 'a b.rs' 'b=c.rs' '-n.rs' $'tab\there.rs' $'new\nline.rs' 'caffè 日本.rs' "quote'\".rs" '\back.rs'; do
	put "./$name" "$GOOD"
done
run
expect "unusual names, every header there" 0
says "unusual names, all read" "8 files checked"
for name in 'a b.rs' 'b=c.rs' '-n.rs' 'caffè 日本.rs' "quote'\".rs" '\back.rs'; do
	put "./$name" "$BAD"
	run
	expect "no header in: $name" 1 "$name"
	put "./$name" "$GOOD"
done
put $'./new\nline.rs' "$BAD"
run
expect "no header in a name with a newline, kept on one line" 1 "\$'new\\nline.rs'"
put $'./new\nline.rs' "$GOOD"
: >"$R/empty.rs"
git -C "$R" add empty.rs
run
expect "an empty file has no header" 1 empty.rs
printf '// Copyright 2026 Ann Author.' >"$R/empty.rs"
run
expect "a last line without a newline counts" 0

# More files than one awk process reads, with the offending ones on both sides of the boundary.
for i in $(seq 1000 1600); do printf '%s\n' "$GOOD" >"$R/n$i.rs"; done
printf 'x\n' | tee "$R/n1000.rs" "$R/n1300.rs" >"$R/n1600.rs"
git -C "$R" add -A
run
expect "more files than one awk process reads" 1 n1000.rs n1300.rs n1600.rs

# An awk that takes no more than the 128 KiB of operands that every Linux grants.
cat >"$WORK/bin/awk" <<EOF
#!/bin/sh
all="\$*"
[ "\${#all}" -lt 131072 ] || exit 126
exec "$(command -v awk)" "\$@"
EOF
chmod +x "$WORK/bin/awk"
new_repo long
conf 'license Own
  govern *.rs
  regex ^Copyright [0-9]{4} Ann Author\.$'
LONG=$(printf '%0200d' 0)
mkdir -p "$R/$LONG/$LONG"
for i in $(seq 100 399); do printf '%s\n' "$GOOD" >"$R/$LONG/$LONG/$LONG$i.rs"; done
printf 'x\n' | tee "$R/$LONG/$LONG/$LONG"100.rs >"$R/$LONG/$LONG/$LONG"399.rs
git -C "$R" add -A
PATH="$WORK/bin:$PATH" run
expect "more bytes of file names than one command line holds" 1 \
	"$LONG/$LONG/$LONG"100.rs "$LONG/$LONG/$LONG"399.rs
rm "$WORK/bin/awk"

echo "# kinds of rule"

new_repo rules
conf 'license Own
  after-docstring *.py
  govern *.py
  govern-scripts
  window 4
  line The License
  text (at your option)
  regex ^Copyright [0-9]{4} Ann Author$
  forbid Other License'
HEAD='# The License
# Copyright 2026 Ann Author
# or (at your option) later'
put tool $'#!/bin/sh\n'"$HEAD"
put notes "$BAD"
put tool.txt $'#!/bin/sh\n'"$BAD"
put a.py "$HEAD"
run
expect "line, text and regex" 0
says "a script with no extension is governed, other such files are not" "2 files checked"
with_file bin/bare $'#!/bin/sh\necho' "a script with no extension and no header" 1 bin/bare
if [[ $(id -u) -ne 0 ]]; then
	put bin/locked $'#!/bin/sh\necho'
	chmod 000 "$R/bin/locked"
	run
	expect "a file with no extension that cannot be read" 1 bin/locked
	says "a file with no extension that cannot be read, why" "cannot be read"
	git -C "$R" rm -qf bin/locked
	put bin/tool $'#!/bin/sh\necho'
	chmod 000 "$R/bin"
	run
	expect "a file with no extension below a directory that cannot be searched" 1 bin/tool
	chmod 755 "$R/bin"
	git -C "$R" rm -qf bin/tool
fi
with_file b.py "${HEAD/The License/The License, changed}" "line wants the whole line" 1 b.py
with_file b.py "${HEAD/at your option/at no option}" "text wants its text" 1 b.py
with_file b.py "${HEAD/Author/Author and others}" "regex is held to its anchors" 1 b.py
with_file b.py "$HEAD"$'\n# Other License' "forbid" 1 b.py
says "forbid, why" "holds text that the Own header may not"
with_file b.py "$HEAD"$'\n#\n# Other License' "forbid looks in the window only" 0
with_file b.py $'#!/usr/bin/env python3\n"""Doc.\n\nMore.\nAnd more.\n"""\n\n'"$HEAD" "a header after the docstring" 0
with_file b.py $'r"""One line."""\n\n'"$HEAD" "a header after a docstring of one line" 0
with_file b.py $'"""Doc."""\n\n\n'"$HEAD" "a header too far below the docstring" 1 b.py
with_file b.py $'"""Doc.\n'"$HEAD"$'\n"""' "a header inside the docstring" 1 b.py
with_file b.py $'\'\'\'Doc.\n\nIt says """.\nMore.\n\'\'\'\n'"$HEAD" "a header after a docstring in single quotes" 0
with_file b.py $'\'\'\'Doc.\n'"$HEAD"$'\n\'\'\'' "a header inside a docstring in single quotes" 1 b.py
with_file b.py $'#!/usr/bin/env python3\n# -*- coding: utf-8 -*-\n\n# A note.\n"""Doc.\n\nMore.\n"""\n\n'"$HEAD" \
	"a header after comments and a docstring" 0
with_file b.py $'# A note.\n"""Doc.\n'"$HEAD"$'\n"""' "a header inside a docstring after a comment" 1 b.py
with_file b.py "$HEAD"$'\n\n"""Doc."""' "a header before the docstring" 0
with_file b.py $'#\n#\n'"$HEAD"$'\nx = 1' "comments with no docstring after them take room" 1 b.py
with_file b.py $'#\n#\n'"$HEAD" "so do they in a file of comments only" 1 b.py
with_file b.py $'x = 1\n"""Doc."""\n'"$HEAD" "a string that is no docstring gets no room" 1 b.py

with_file b.py "$(printf '%s\n' "$HEAD" | sed $'s/$/\r/')" "a header with CRLF line ends" 0
with_file b.py "$(printf '%s\n' "$HEAD" | sed $'s/$/\r\r/')" "only one CR is part of the line end" 1 b.py
put moved/tool $'#!/bin/sh\necho'
mv "$R/moved" "$WORK/moved-tool"
ln -s "$WORK/moved-tool" "$R/moved"
run
expect "a script below a directory replaced by a link is not judged" 0
git -C "$R" rm -q --cached moved/tool
rm -f "$R/moved"

echo "# provenance"

new_repo provenance
PROVENANCE='license Own
  govern *.rs
  line The License
  provenance-start Adapted from
  provenance-regex ^Adapted from [^ ]+/[^ ]+ at [0-9a-f]{7,40}, +(MIT|Apache-2\.0), Copyright \(c\) [0-9]{4} Ann Author$'
conf "$PROVENANCE"
H='// The License
//'
put a.rs "$H"
run
expect "a provenance statement is not required" 0
FULL='// Adapted from repo/src/a.rs at 0123abc, MIT, Copyright (c) 2026 Ann Author'
WRAPPED='// Adapted from repo/src/a.rs at 0123abc,
// MIT, Copyright (c) 2026
// Ann Author
// More words.'
with_file b.rs "$H
$FULL" "a complete statement" 0
with_file b.rs "$H
${FULL/ at 0123abc/}" "a statement without its commit" 1 b.rs
says "a statement without its commit, why" "does not name its source"
with_file b.rs "$H
${FULL/MIT/Unknown}" "a statement with a licence the rule does not name" 1 b.rs
with_file b.rs "$H
$FULL
// Adapted from memory" "a second statement is judged too" 1 b.rs
with_file b.rs "$H
$WRAPPED" "a statement may not wrap by default" 1 b.rs
conf "$PROVENANCE
  provenance-lines 3"
with_file b.rs "$H
$WRAPPED" "provenance-lines lets a statement wrap" 0
with_file b.rs "$H
${WRAPPED/2026/2026 of}" "a wrapped statement must be complete" 1 b.rs
with_file b.rs "$H
// Adapted from repo/src/a.rs at 0123abc,
//
// MIT, Copyright (c) 2026 Ann Author" "a blank line ends a statement" 1 b.rs
conf "$PROVENANCE
  provenance-lines 2"
with_file b.rs "$H
$WRAPPED" "a statement longer than provenance-lines" 1 b.rs

conf "$PROVENANCE
  provenance-lines 3
  govern *.py
  after-docstring *.py"
with_file b.py '# The License
# Adapted from repo/src/a.rs at 0123abc,
"""Doc."""
# MIT, Copyright (c) 2026 Ann Author' "a statement does not run on across a docstring" 1 b.py

echo "# patterns that match nothing"

new_repo stale
put a.rs '// The License'
BASE='license Own
  govern *.rs
  line The License'
conf "$BASE
  govern srcipts/*.sh"
run
expect "a governed path that matches no file" 1
says "a governed path that matches no file, why" ".license-headers.conf:4: no tracked file matches the governed path srcipts/*.sh"
conf "exempt vendor/
$BASE
  govern *.tsx
  govern-scripts
  after-docstring *.py"
run
expect "other patterns that match no file do not fail" 0
for pattern in 'vendor/' '*.tsx' 'a file with no extension' '*.py'; do
	says "but are named: $pattern" "note: no tracked file matches $pattern"
done
silent_on "a pattern that matches is not named" 'matches *.rs'
put moved/tool $'#!/bin/sh\necho'
mv "$R/moved" "$WORK/moved-script"
ln -s "$WORK/moved-script" "$R/moved"
conf "$BASE
  govern-scripts"
run
expect "a script below a directory replaced by a link" 0
says "is not read as one" "note: no tracked file matches a file with no extension"
git -C "$R" rm -q --cached moved/tool
rm -f "$R/moved"
# The only file a pattern matches may be exempt: the pattern is still no typo.
conf "exempt /a.rs
$BASE
  govern b/c.rs"
put b/c.rs '// The License'
run
expect "a pattern whose file is exempt is not stale" 0
silent_on "nor named" "note:"

new_repo directory
put a.rs '// The License'
put web/a.ts "$BAD"
conf "$BASE
  govern web"
run
expect "the bare name of a directory" 1
says "the bare name of a directory, why" ".license-headers.conf:4: web is a directory, not a file"
conf "$BASE
  govern web/"
run
expect "the directory with its slash" 1 web/a.ts
conf "$BASE
  govern wo"
run
expect "a name that no directory has" 0
put tools/web '# The License'
conf "$BASE
  govern web"
run
expect "a file named like a directory" 0

echo "# a license that an earlier one overrides"

new_repo order
OWN='license Own
  govern *.rs
  line The License'
SPECIAL='license Special
  govern src/special.rs
  line The License
  forbid Other License'
put a.rs '// The License'
put src/special.rs '// The License
// Other License'
conf "$SPECIAL
$OWN"
run
expect "the special case above the general one" 1 src/special.rs
conf "$OWN
$SPECIAL"
run
expect "the special case below the general one" 1
says "the special case below the general one, why" ".license-headers.conf:5: an earlier license governs every file that matches src/special.rs; move license Special above it"
conf "$OWN
$SPECIAL
  govern *.sh"
put b.sh '# The License'
run
expect "a path below the general one, in a license with other files" 1
conf "$OWN
license Two
  govern *.rs
  line Another"
run
expect "a license left with no file" 1
says "a license left with no file, why" "move license Two above it"
conf "$OWN
license Two
  govern *.rs
  govern *.sh
  line The License"
run
expect "a kind of file taken earlier, in a license with other files" 0
says "a kind of file taken earlier is named" ".license-headers.conf:5: note: an earlier license governs every file that matches *.rs"
conf "$OWN
  govern src/special.rs"
run
expect "two patterns of one license may overlap" 0
silent_on "and are not named" "earlier license"
# A file nobody judges says nothing about the order.
conf "exempt src/
$OWN
$SPECIAL"
run
expect "an exempt file is not taken by the earlier license" 0
silent_on "nor is its pattern named" "earlier license"

new_repo nothing
put a.rs '// The License'
conf 'license Own
  govern *.go
  line The License'
run
expect "no governed file at all" 1
says "no governed file at all, why" "No governed file found"

echo "# a malformed configuration"

refused() {
	conf "$2"
	run
	if [[ $STATUS -ne 2 ]]; then
		fail "$1" "exit status $STATUS, not 2"
	else
		says "$1" "$3"
	fi
}
refused "an empty configuration" '# nothing' "has no license line"
refused "an unknown keyword" "$BASE
  goven *.sh" ".license-headers.conf:4: unknown keyword: goven"
refused "a keyword without its value" "$BASE
  govern" ".license-headers.conf:4: govern needs a value"
refused "a value where none is taken" "$BASE
  govern-scripts bin/*" ".license-headers.conf:4: govern-scripts takes no value"
refused "a rule before the first license" "govern *.rs
$BASE" ".license-headers.conf:1: govern must come after a license line"
refused "an exemption after a license" "$BASE
  exempt vendor/" ".license-headers.conf:4: exempt must come before the first license line"
refused "a license that governs nothing" 'license Own
  line The License' ".license-headers.conf:1: license Own has no govern line"
refused "a license that requires nothing" 'license Own
  govern *.rs
  forbid Other' ".license-headers.conf:1: license Own requires nothing"
refused "a second license is checked too" "$BASE
license Two
  govern *.go" ".license-headers.conf:4: license Two requires nothing"
refused "an invalid regular expression" "$BASE
  regex (Copyright" ".license-headers.conf:4: not a valid extended regular expression: (Copyright"
refused "a regular expression that anything matches" "$BASE
  regex Copyright|.*" ".license-headers.conf:4: the regular expression matches an empty line"
refused "a window that is no number" "$BASE
  window ten" ".license-headers.conf:4: window needs a number"
refused "a window of no lines" "$BASE
  window 0" ".license-headers.conf:4: window needs a number"
refused "a setting given twice" "$BASE
  window 20
  window 30" ".license-headers.conf:5: window is already set"
refused "a pattern given twice" "$BASE
  govern *.rs" ".license-headers.conf:4: govern *.rs repeats line 2"
ONE="one pattern per line, no trailing comment"
refused "two patterns on a govern line" "$BASE
  govern *.go *.py" ".license-headers.conf:4: $ONE"
refused "a comment after a govern pattern" "$BASE
  govern *.go # Go" ".license-headers.conf:4: $ONE"
refused "two patterns on an exempt line" "exempt a/ b/
$BASE" ".license-headers.conf:1: $ONE"
refused "two patterns on an after-docstring line" "$BASE
  after-docstring *.py *.pyi" ".license-headers.conf:4: $ONE"
for marker in '#' '//' '/*' '*' '--' ';' '%' '<!--'; do
	refused "forbid with the marker $marker" "$BASE
  forbid $marker Other License" ".license-headers.conf:4: forbid starts with a comment marker"
done
refused "a provenance start with a marker" "$BASE
  provenance-start // Adapted from
  provenance-regex ^Adapted from x$" ".license-headers.conf:4: provenance-start starts with a comment marker"
for pattern in '*.{ts,tsx}' '*.ts,*.tsx' '*.ts;*.tsx' '"*.ts"' "'*.ts'" '*\.ts' '!*.ts' '*.@(ts|tsx)' '*.ts|*.tsx'; do
	refused "the pattern $pattern" "$BASE
  govern $pattern" ".license-headers.conf:4: a pattern may not start with ! nor hold any of"
done
refused "such a pattern on an exempt line" "exempt {a,b}/
$BASE" ".license-headers.conf:1: a pattern may not"
refused "such a pattern on an after-docstring line" "$BASE
  after-docstring *.{py,pyi}" ".license-headers.conf:4: a pattern may not"
refused "a [ without its ]" "$BASE
  govern *.[ch" ".license-headers.conf:4: the [ has no ]"
refused "a **" "$BASE
  govern **/*.sh" ".license-headers.conf:4: ** is not supported"
for keyword in forbid provenance-start; do
	refused "$keyword with a trailing comment" "$BASE
  $keyword Other License # the old notice" ".license-headers.conf:4: $keyword takes no trailing comment"
	refused "$keyword in double quotes" "$BASE
  $keyword \"Other License\"" ".license-headers.conf:4: $keyword takes its text without quotes"
	refused "$keyword in single quotes" "$BASE
  $keyword 'Other License'" ".license-headers.conf:4: $keyword takes its text without quotes"
done
refused "a provenance start without its expression" "$BASE
  provenance-start Adapted from" "provenance-start and provenance-regex need each other"
refused "a provenance expression without its start" "$BASE
  provenance-regex ^Adapted from x$" "provenance-start and provenance-regex need each other"
refused "every malformed line is reported" "$BASE
  window ten
  goven *.sh" ".license-headers.conf:5: unknown keyword"
says "with the others" ".license-headers.conf:4: window needs a number"
printf 'license Own\r\n\tgovern\t*.rs\r\n  line The License' >"$R/.license-headers.conf"
run
expect "tabs, CRLF and a last line without a newline are read" 0

put c.h '// The License'
conf "$BASE
  govern *.[ch]
  forbid The \"Other\" License, C#"
run
expect "a closed set, and quotes and a # inside a forbidden text" 0
put c.h '// The License
// The "Other" License, C#'
run
expect "such a text is found" 1 c.h
git -C "$R" rm -qf c.h

put 'a b.go' '// The License'
conf "$BASE
  govern /a?b.go"
run
expect "a ? stands for a space" 0
silent_on "and matches it" "note:"

echo
echo "$PASS passed, $FAIL failed"
[[ $FAIL -eq 0 ]]
