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
# Tests scripts/bootstrap-mk-common.sh offline. A fake `git ls-remote` answers
# from a fixture, and a fake `curl` serves files from fixture directories named
# after the commit SHA in the URL, logging every URL and failing on request.
# Every other git command goes to the real git.
#
# check() takes each condition as a single-quoted string and evals it when the
# check runs, so the expansions inside are meant to be deferred (SC2016), and
# the linter cannot see that variables used only inside them are read (SC2034).
# shellcheck disable=SC2016,SC2034

set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
SCRIPT="$ROOT/scripts/bootstrap-mk-common.sh"
REAL_GIT=$(command -v git)

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

REPO=leinardi/make-common
SHA1=1111111111111111111111111111111111111111
SHA2=2222222222222222222222222222222222222222
TAGOBJ=3333333333333333333333333333333333333333

# Fixtures: two commits, each serving the script under test and two snippets.
for sha in "$SHA1" "$SHA2"; do
	mkdir -p "$WORK/remote/$sha/scripts" "$WORK/remote/$sha/.mk"
	cp "$SCRIPT" "$WORK/remote/$sha/scripts/bootstrap-mk-common.sh"
	echo "# help from $sha" >"$WORK/remote/$sha/.mk/help.mk"
	echo "# go from $sha" >"$WORK/remote/$sha/.mk/go.mk"
	printf '#!/usr/bin/env bash\n# release from %s\n' "$sha" >"$WORK/remote/$sha/scripts/release.sh"
	echo "# refs from $sha" >"$WORK/remote/$sha/scripts/refs.jq"
done

mkdir -p "$WORK/bin"
cat >"$WORK/bin/git" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "ls-remote" ]; then
	cat "$WORK/ls-remote"
	exit 0
fi
exec "$REAL_GIT" "\$@"
EOF
cat >"$WORK/bin/curl" <<EOF
#!/usr/bin/env bash
url="" out=""
while [ "\$#" -gt 0 ]; do
	case "\$1" in
	-o) out=\$2; shift 2 ;;
	-*) shift ;;
	*) url=\$1; shift ;;
	esac
done
echo "\$url" >>"$WORK/curl.log"
path=\${url#https://raw.githubusercontent.com/$REPO/}
# A tag URL serves the commit the tag currently points at.
case "\$path" in
v1/*) path="\$(awk '\$2 == "refs/tags/v1" { print \$1; exit }' "$WORK/ls-remote")/\${path#v1/}" ;;
esac
if [ -n "\${FAIL_ON:-}" ] && [ "\${path##*/}" = "\$FAIL_ON" ]; then
	exit 22
fi
[ -f "$WORK/remote/\$path" ] || exit 22
cp "$WORK/remote/\$path" "\$out"
EOF
chmod +x "$WORK/bin/git" "$WORK/bin/curl"
export PATH="$WORK/bin:$PATH"

# The consumer repository, with the script under test as its bootstrap.
C="$WORK/consumer"
mkdir -p "$C/scripts"
"$REAL_GIT" init -q "$C"
cp "$SCRIPT" "$C/scripts/bootstrap-mk-common.sh"

bootstrap() {
	: >"$WORK/curl.log"
	STATUS=0
	(cd "$C" && "$C/scripts/bootstrap-mk-common.sh" "$REPO" v1 "$C/.mk" "help.mk go.mk") >"$WORK/out" 2>&1 || STATUS=$?
}
snapshot() { (cd "$C" && find .mk scripts -type f -exec sha256sum {} + | sort) }

PASS=0
FAIL=0
check() {
	if eval "$2"; then
		PASS=$((PASS + 1))
		echo "ok   - $1"
	else
		FAIL=$((FAIL + 1))
		echo "FAIL - $1"
		while IFS= read -r line; do printf '       %s\n' "$line"; done <"$WORK/out"
	fi
}
no_stage() { [[ -z "$(find "$C/.mk" -maxdepth 1 -name '.mk-common-stage.*')" ]]; }

printf '%s\trefs/tags/v1\n' "$SHA1" >"$WORK/ls-remote"
bootstrap
check "a first run installs every file" '[ "$STATUS" -eq 0 ] && grep -q "$SHA1" "$C/.mk/help.mk" && grep -q "$SHA1" "$C/.mk/go.mk"'
check "the version file records the resolved commit" '[ "$(cat "$C/.mk/.mk-common-version")" = "$REPO@v1 $SHA1" ]'
check "downloads use the commit SHA, not the tag" 'grep -q "/$SHA1/" "$WORK/curl.log" && ! grep -q "/v1/" "$WORK/curl.log"'
check "no staging directory is left behind" 'no_stage'

bootstrap
check "an up-to-date normal run downloads nothing" '[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/curl.log" ]'

printf '%s\trefs/tags/v1\n' "$SHA2" >"$WORK/ls-remote"
BEFORE=$(snapshot)
: >"$WORK/curl.log"
STATUS=0
(cd "$C" && MK_COMMON_UPDATE=1 FAIL_ON=go.mk "$C/scripts/bootstrap-mk-common.sh" "$REPO" v1 "$C/.mk" "help.mk go.mk") >"$WORK/out" 2>&1 || STATUS=$?
check "a download failing part-way fails the run" '[ "$STATUS" -ne 0 ]'
check "a failed update changes nothing (script, snippets, version file)" '[ "$(snapshot)" = "$BEFORE" ]'
check "a failed update leaves no staging directory" 'no_stage'

: >"$WORK/curl.log"
STATUS=0
(cd "$C" && MK_COMMON_UPDATE=1 "$C/scripts/bootstrap-mk-common.sh" "$REPO" v1 "$C/.mk" "help.mk go.mk") >"$WORK/out" 2>&1 || STATUS=$?
check "the retried update installs the new commit" '[ "$STATUS" -eq 0 ] && grep -q "$SHA2" "$C/.mk/go.mk" && [ "$(cat "$C/.mk/.mk-common-version")" = "$REPO@v1 $SHA2" ]'

printf '%s\trefs/tags/v1\n%s\trefs/tags/v1^{}\n%s\trefs/tags/other/v1\n' "$TAGOBJ" "$SHA1" "$SHA2" >"$WORK/ls-remote"
rm -f "$C/.mk/.mk-common-version"
bootstrap
check "an annotated tag is peeled to its commit" '[ "$STATUS" -eq 0 ] && [ "$(cat "$C/.mk/.mk-common-version")" = "$REPO@v1 $SHA1" ] && grep -q "/$SHA1/" "$WORK/curl.log"'

# The fifth argument: scripts fetched into the consumer's scripts/.
# scripted <scripts> [1]: a run with that list, in update mode with a 1.
scripted() {
	: >"$WORK/curl.log"
	STATUS=0
	(cd "$C" && MK_COMMON_UPDATE="${2:-0}" "$C/scripts/bootstrap-mk-common.sh" "$REPO" v1 "$C/.mk" "help.mk go.mk" "$1") >"$WORK/out" 2>&1 || STATUS=$?
}

BEFORE=$(snapshot)
scripted ""
check "an empty list of scripts changes and downloads nothing" '[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/curl.log" ] && [ "$(snapshot)" = "$BEFORE" ]'

for name in '*' ../evil.sh sub/x.sh /etc/x -x .hidden 'a$b' bootstrap-mk-common.sh; do
	scripted "release.sh $name"
	check "a script called $name is refused before any download" '[ "$STATUS" -ne 0 ] && grep -q "ERROR: MK_COMMON_SCRIPTS" "$WORK/out" && [ ! -s "$WORK/curl.log" ] && [ "$(snapshot)" = "$BEFORE" ]'
done

scripted "release.sh missing.sh"
check "a script the remote lacks installs nothing" '[ "$STATUS" -ne 0 ] && [ "$(snapshot)" = "$BEFORE" ] && no_stage'

scripted "release.sh refs.jq"
check "a missing script triggers a refresh in normal mode" '[ "$STATUS" -eq 0 ] && grep -q "$SHA1" "$C/scripts/release.sh" && grep -q "$SHA1" "$C/scripts/refs.jq" && no_stage'
check "only a .sh file is made executable" '[ -x "$C/scripts/release.sh" ] && [ ! -x "$C/scripts/refs.jq" ]'
scripted "release.sh refs.jq"
check "a run with every script there downloads nothing" '[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/curl.log" ]'

rm "$C/scripts/refs.jq" "$C/.mk/go.mk"
: >"$WORK/curl.log"
STATUS=0
(cd "$C" && "$C/scripts/bootstrap-mk-common.sh" "$REPO" v1 "$C/.mk" "help.mk go.mk go.mk" "refs.jq release.sh refs.jq") >"$WORK/out" 2>&1 || STATUS=$?
check "a name listed twice is installed once" '[ "$STATUS" -eq 0 ] && [ -f "$C/scripts/refs.jq" ] && [ -f "$C/.mk/go.mk" ] && no_stage'

rm "$C/scripts/refs.jq"
scripted "release.sh refs.jq" 1
check "a missing script triggers a refresh in update mode, at the recorded commit" '[ "$STATUS" -eq 0 ] && [ -f "$C/scripts/refs.jq" ]'
rm "$C/.mk/go.mk"
scripted "release.sh refs.jq" 1
check "so does a missing snippet" '[ "$STATUS" -eq 0 ] && [ -f "$C/.mk/go.mk" ]'

printf '%s\trefs/tags/v1\n' "$SHA2" >"$WORK/ls-remote"
BEFORE=$(snapshot)
STATUS=0
(cd "$C" && MK_COMMON_UPDATE=1 FAIL_ON=refs.jq "$C/scripts/bootstrap-mk-common.sh" "$REPO" v1 "$C/.mk" "help.mk go.mk" "release.sh refs.jq") >"$WORK/out" 2>&1 || STATUS=$?
check "a script failing to download changes nothing, snippets included" '[ "$STATUS" -ne 0 ] && [ "$(snapshot)" = "$BEFORE" ] && no_stage'
scripted "release.sh refs.jq" 1
check "an update moves the scripts too" '[ "$STATUS" -eq 0 ] && grep -q "$SHA2" "$C/scripts/release.sh" && grep -q "$SHA2" "$C/scripts/refs.jq"'

# A consumer whose bootstrap predates the list: the old copy ignores it, updates itself and re-executes.
rm "$C/scripts/release.sh" "$C/scripts/refs.jq"
cp "$ROOT/scripts/testdata/bootstrap-v1.21.0.sh" "$C/scripts/bootstrap-mk-common.sh"
printf '%s\trefs/tags/v1\n' "$SHA1" >"$WORK/ls-remote"
scripted "release.sh refs.jq" 1
check "an older bootstrap updates itself and then fetches the scripts" '[ "$STATUS" -eq 0 ] && grep -q "$SHA1" "$C/scripts/release.sh" && cmp -s "$SCRIPT" "$C/scripts/bootstrap-mk-common.sh"'

# The same consumer, with files of its own under the names it now lists: they are replaced, once.
cp "$ROOT/scripts/testdata/bootstrap-v1.21.0.sh" "$C/scripts/bootstrap-mk-common.sh"
echo "the application's own" | tee "$C/scripts/release.sh" >"$C/scripts/refs.jq"
printf '%s %s\n' "$REPO@v1" "$SHA1" >"$C/.mk/.mk-common-version"
printf '%s\trefs/tags/v1\n' "$SHA2" >"$WORK/ls-remote"
scripted "release.sh refs.jq" 1
check "scripts the repository already had are replaced by the fetched ones" '[ "$STATUS" -eq 0 ] && grep -q "$SHA2" "$C/scripts/release.sh" && grep -q "$SHA2" "$C/scripts/refs.jq"'
check "the version file lists them" '[ "$(cat "$C/.mk/.mk-common-version")" = "$REPO@v1 $SHA2
scripts: refs.jq release.sh" ]'
scripted "release.sh refs.jq" 1
check "and a second update downloads nothing" '[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/curl.log" ]'
echo "the application's own" >"$C/scripts/refs.jq"
sed -i '/^scripts: /d' "$C/.mk/.mk-common-version"
scripted "release.sh refs.jq"
check "so does a script no refresh fetched, in normal mode" '[ "$STATUS" -eq 0 ] && grep -q "$SHA2" "$C/scripts/refs.jq"'
printf '%s\trefs/tags/v1\n' "$SHA1" >"$WORK/ls-remote"
scripted "release.sh refs.jq" 1

# The fetched files are committed, so a fresh clone needs no network, even when the tag has moved.
sed -e 's/^MK_COMMON_FILES := .*/MK_COMMON_FILES := help.mk go.mk/' \
	-e 's/^MK_COMMON_SCRIPTS :=.*/MK_COMMON_SCRIPTS := release.sh refs.jq/' "$ROOT/Makefile.sample" >"$C/Makefile"
"$REAL_GIT" -C "$C" add --all
"$REAL_GIT" -C "$C" -c user.name=T -c user.email=t@example.com -c commit.gpgsign=false commit -q --no-verify -m "chore(repo): commit the fetched files"
"$REAL_GIT" clone -q "$C" "$WORK/clone"
printf '%s\trefs/tags/v1\n' "$SHA2" >"$WORK/ls-remote"
: >"$WORK/curl.log"
STATUS=0
make --no-print-directory -C "$WORK/clone" -n mk-common-update >"$WORK/out" 2>&1 || STATUS=$?
check "make in a fresh clone downloads nothing and leaves it clean" '[ "$STATUS" -eq 0 ] && [ ! -s "$WORK/curl.log" ] && [ -z "$("$REAL_GIT" -C "$WORK/clone" status --porcelain)" ]'
check "the sample Makefile passes the scripts on an update" 'grep -q "release.sh refs.jq" "$WORK/out"'
STATUS=0
make --no-print-directory -C "$WORK/clone" mk-common-update >"$WORK/out" 2>&1 || STATUS=$?
check "and the update does move them" '[ "$STATUS" -eq 0 ] && grep -q "$SHA2" "$WORK/clone/scripts/release.sh"'

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
