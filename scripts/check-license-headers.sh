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
# Licence header checker, the pre-commit hook check-license-headers of .pre-commit-hooks.yaml.
#
# Fails on every tracked source file whose first lines do not carry the licence header that
# .license-headers.conf, at the root of the repository being checked, asks of it. pre-commit runs
# this file from its own clone of make-common, so it reads the repository of the current directory
# and never the one it lies in. README.md ("The licence header hook") documents the configuration.
#
# It needs bash, git, awk and coreutils, and keeps to what the bash 3.2 and the awk of macOS
# understand: no associative arrays, no mapfile, and no {n} interval in an awk regular expression,
# which older mawk releases read literally.

set -euo pipefail

usage() {
	cat <<'USAGE'
Usage: check-license-headers.sh

Checks every tracked file that .license-headers.conf governs for its licence header and lists the
files that lack it. Run from anywhere inside the repository to check.
USAGE
}

if [[ $# -gt 0 ]]; then
	usage >&2
	exit 2
fi

# File names and file contents are compared byte by byte, whatever the caller's locale.
export LC_ALL=C

CONF=".license-headers.conf"
# How many leading lines the header must sit in, unless the configuration says otherwise: the MIT
# notice is 21 lines, and a shebang and an opening comment line may precede it.
DEFAULT_WINDOW=30
# The separator of the lines of a file's window (ASCII unit separator).
FIELD=$'\x1f'
# How many files one awk process reads: enough to make its start-up cheap, and few enough to stay
# below the system's limit on the length of a command line, which counts bytes: 128 KiB, environment
# included, is the least that Linux grants.
CHUNK=500
CHUNK_BYTES=65536

# 1 is for a file that breaks a rule; 2 is for a check that could not be made.
die() {
	echo "check-license-headers: $1" >&2
	exit 2
}

# --- The configuration ---------------------------------------------------------------------------

# One entry per "license" line.
license_count=0
license_names=()
license_lines=()
license_windows=()
provenance_starts=()
provenance_regexes=()
provenance_wraps=()

# One entry per pattern, in the order of the file. pattern_kinds is exempt, govern, scripts or
# docstring; pattern_globs is what a path (or, when pattern_by_name is 1, its last component) is
# compared with, and pattern_texts the pattern as it was written. pattern_used is 1 once the pattern
# matched a tracked file, pattern_judged once one of those was a file to judge, and pattern_won once
# such a file went to the pattern's own license rather than to an earlier one.
pattern_count=0
pattern_kinds=()
pattern_licenses=()
pattern_globs=()
pattern_by_name=()
pattern_texts=()
pattern_lines=()
pattern_used=()
pattern_judged=()
pattern_won=()

# One entry per rule on the text: line, text, regex or forbid.
rule_count=0
rule_kinds=()
rule_licenses=()
rule_values=()

line_number=0
conf_errors=0

malformed() {
	echo "$CONF:$1: $2" >&2
	conf_errors=$((conf_errors + 1))
}

# Says whether a value starts with one of the comment markers that read_windows takes off a line.
starts_with_marker() {
	[[ $1 == "#"* || $1 == "//"* || $1 == "/*"* || $1 == "*"* || $1 == "--"* || $1 == ";"* ||
		$1 == "%"* || $1 == "<!--"* ]]
}

# A pattern with a slash anywhere is compared with the whole path from the root, a trailing slash
# standing for everything below that directory; one without is compared with the file name.
add_pattern() {
	local kind="$1" text="$2" glob="$2" by_name=1 i

	# Each refusal below is of a pattern that means something elsewhere and would match nothing here,
	# or less than it seems to, which a passing run would not show.
	if [[ $kind != scripts && $text == *[[:space:]]* ]]; then
		malformed "$line_number" "one pattern per line, no trailing comment (a ? stands for a space in a name): $text"
		return
	fi
	if [[ $kind != scripts ]]; then
		case "$text" in
		*"**"*)
			malformed "$line_number" "** is not supported: * already crosses slashes, and a pattern without a slash, such as *.sh, matches at any depth: $text"
			return
			;;
		"!"* | *["{}(),;|\"'\\"]*)
			malformed "$line_number" "a pattern may not start with ! nor hold any of { } ( ) , ; | \" ' \\; write one line per pattern, unquoted, and a ? for such a character in a name: $text"
			return
			;;
		esac
		if [[ $text == *"["* && ${text##*"["} != *"]"* ]]; then
			malformed "$line_number" "the [ has no ]: $text"
			return
		fi
	fi

	for ((i = 0; i < pattern_count; i++)); do
		if [[ $text == "${pattern_texts[i]}" && $kind == "${pattern_kinds[i]}" &&
			${pattern_licenses[i]} -eq $((license_count - 1)) ]]; then
			malformed "$line_number" "$kind $text repeats line ${pattern_lines[i]}"
			return
		fi
	done

	if [[ $glob == */* ]]; then
		by_name=0
		glob="${glob#/}"
		if [[ $glob == */ || -z $glob ]]; then
			glob="$glob*"
		fi
	fi

	if [[ $kind == scripts ]]; then
		glob="*"
	fi

	pattern_kinds[pattern_count]="$kind"
	pattern_licenses[pattern_count]=$((license_count - 1))
	pattern_globs[pattern_count]="$glob"
	pattern_by_name[pattern_count]=$by_name
	pattern_texts[pattern_count]="$text"
	pattern_lines[pattern_count]=$line_number
	pattern_used[pattern_count]=0
	pattern_judged[pattern_count]=0
	pattern_won[pattern_count]=0
	pattern_count=$((pattern_count + 1))
}

matches_empty_line() {
	[[ "" =~ $1 ]]
}

# Refuses what is not an extended regular expression, and one that the empty line matches: it would
# accept a file with no header at all.
check_regex() {
	local status=0
	matches_empty_line "$1" 2>/dev/null || status=$?
	if [[ $status -eq 0 ]]; then
		malformed "$line_number" "the regular expression matches an empty line, so it checks nothing: $1"
	elif [[ $status -ne 1 ]]; then
		malformed "$line_number" "not a valid extended regular expression: $1"
	fi
}

add_rule() {
	rule_kinds[rule_count]="$1"
	rule_licenses[rule_count]=$((license_count - 1))
	rule_values[rule_count]="$2"
	rule_count=$((rule_count + 1))
}

# Refuses a second value for a setting, which would silently win over the first.
set_once() {
	if [[ -n $2 ]]; then
		malformed "$line_number" "$1 is already set for this license"
	fi
}

read_conf_line() {
	local keyword="$1" value="$2" current=$((license_count - 1))

	case "$keyword" in
	license | exempt) ;;
	window | govern | govern-scripts | after-docstring | line | text | regex | forbid | provenance-start | provenance-regex | provenance-lines)
		if [[ $license_count -eq 0 ]]; then
			malformed "$line_number" "$keyword must come after a license line"
			return
		fi
		;;
	*)
		malformed "$line_number" "unknown keyword: $keyword"
		return
		;;
	esac

	if [[ $keyword == govern-scripts ]]; then
		if [[ -n $value ]]; then
			malformed "$line_number" "govern-scripts takes no value"
			return
		fi
	elif [[ -z $value ]]; then
		malformed "$line_number" "$keyword needs a value"
		return
	fi

	# These two would never match with a marker in front, which no line is left with, nor with a
	# trailing comment or quotes, and would never say so. The same mistake in a line or text shows by
	# itself, through the files that all lack it.
	if [[ $keyword == forbid || $keyword == provenance-start ]]; then
		if starts_with_marker "$value"; then
			malformed "$line_number" "$keyword starts with a comment marker, which is taken off every line before it is compared: $value"
			return
		fi
		if [[ $value == *[[:space:]]"#"* ]]; then
			malformed "$line_number" "$keyword takes no trailing comment, and its text may not hold a # after a blank: $value"
			return
		fi
		if [[ $value == '"'*'"' || $value == "'"*"'" ]]; then
			malformed "$line_number" "$keyword takes its text without quotes: $value"
			return
		fi
	fi

	case "$keyword" in
	license)
		license_names[license_count]="$value"
		license_lines[license_count]=$line_number
		license_windows[license_count]=""
		provenance_starts[license_count]=""
		provenance_regexes[license_count]=""
		provenance_wraps[license_count]=""
		license_count=$((license_count + 1))
		;;
	exempt)
		# An exemption holds for every license, so it may not look like part of one.
		if [[ $license_count -gt 0 ]]; then
			malformed "$line_number" "exempt must come before the first license line"
			return
		fi
		add_pattern exempt "$value"
		;;
	govern) add_pattern govern "$value" ;;
	govern-scripts) add_pattern scripts "a file with no extension that starts with #!" ;;
	after-docstring) add_pattern docstring "$value" ;;
	line | text | forbid) add_rule "$keyword" "$value" ;;
	regex)
		check_regex "$value"
		add_rule regex "$value"
		;;
	window | provenance-lines)
		if ! [[ $value =~ ^[1-9][0-9]{0,3}$ ]]; then
			malformed "$line_number" "$keyword needs a number from 1 to 9999, not: $value"
		elif [[ $keyword == window ]]; then
			set_once window "${license_windows[current]}"
			license_windows[current]=$value
		else
			set_once provenance-lines "${provenance_wraps[current]}"
			provenance_wraps[current]=$value
		fi
		;;
	provenance-start)
		set_once provenance-start "${provenance_starts[current]}"
		provenance_starts[current]="$value"
		;;
	provenance-regex)
		set_once provenance-regex "${provenance_regexes[current]}"
		check_regex "$value"
		provenance_regexes[current]="$value"
		;;
	esac
}

# A license that governs nothing, or asks for nothing, would pass whatever the files say.
check_license() {
	local license="$1" i governs=0 requires=0

	for ((i = 0; i < pattern_count; i++)); do
		if [[ ${pattern_licenses[i]} -eq $license && ${pattern_kinds[i]} != docstring ]]; then
			governs=1
		fi
	done
	for ((i = 0; i < rule_count; i++)); do
		if [[ ${rule_licenses[i]} -eq $license && ${rule_kinds[i]} != forbid ]]; then
			requires=1
		fi
	done

	if [[ $governs -eq 0 ]]; then
		malformed "${license_lines[license]}" "license ${license_names[license]} has no govern line"
	fi
	if [[ $requires -eq 0 ]]; then
		malformed "${license_lines[license]}" "license ${license_names[license]} requires nothing: it has no line, text or regex"
	fi
	if [[ -n ${provenance_starts[license]} && -z ${provenance_regexes[license]} ]] ||
		[[ -z ${provenance_starts[license]} && -n ${provenance_regexes[license]}${provenance_wraps[license]} ]]; then
		malformed "${license_lines[license]}" "license ${license_names[license]}: provenance-start and provenance-regex need each other"
	fi

	license_windows[license]="${license_windows[license]:-$DEFAULT_WINDOW}"
	provenance_wraps[license]="${provenance_wraps[license]:-1}"
}

read_conf() {
	local line keyword value i

	if [[ ! -f $CONF || ! -r $CONF ]]; then
		die "no readable $CONF at the root of this repository; it says which files carry which header (README.md of leinardi/make-common)"
	fi

	while IFS= read -r line || [[ -n $line ]]; do
		line_number=$((line_number + 1))
		line="${line#"${line%%[![:space:]]*}"}"
		line="${line%"${line##*[![:space:]]}"}"
		if [[ -z $line || $line == "#"* ]]; then
			continue
		fi
		keyword="${line%%[[:space:]]*}"
		value="${line#"$keyword"}"
		value="${value#"${value%%[![:space:]]*}"}"
		read_conf_line "$keyword" "$value"
	done <"$CONF"

	if [[ $license_count -eq 0 && $conf_errors -eq 0 ]]; then
		die "$CONF has no license line, so it configures no check"
	fi
	for ((i = 0; i < license_count; i++)); do
		check_license "$i"
	done
	if [[ $conf_errors -gt 0 ]]; then
		die "$CONF is malformed; nothing was checked"
	fi
}

# --- The files -----------------------------------------------------------------------------------

# make-common's own files in a repository that fetches them: the snippets and the scripts its Makefile
# names and the bootstrap, which carry make-common's header under its licence. The lists are read from
# the Makefile so that they cannot drift from what the bootstrap fetches. A repository that sets
# neither MK_COMMON_FILES nor MK_COMMON_SCRIPTS, make-common itself among them, has no such file.
common_files=()

# Prints the files that the assignments of the variable $1 add up to, or a ! and the reason why only
# make could tell: an exemption too many would pass a file without a word. Every mention of the name
# outside a recipe, other than an assignment, counts as the call that fetches the files, so no
# assignment may follow one.
fetched_files() {
	awk '
		function give_up(why) { if (unknown == "") unknown = "line " start " " why }
		function read_line(line,    name, value) {
			# Newer releases of make take a # inside a function call as text.
			if (line !~ /^[^#]*([$][({]|\\#)/) sub(/#.*/, "", line)
			if (line ~ /^[[:space:]]*$/ || (recipe && line ~ /^\t/)) return

			if (line ~ /^[[:space:]]*((export|override)[[:space:]]+)*(ifeq|ifneq|ifdef|ifndef|define)[[:space:](]/) depth++
			if (line ~ /^[[:space:]]*(endif|endef)([[:space:]]|$)/) depth--
			# A recipe goes on after a conditional line, and ends at any other that is no rule.
			if (line !~ /^[[:space:]]*(ifeq|ifneq|ifdef|ifndef|else|endif)([[:space:](]|$)/)
				recipe = (line ~ /:/ && line !~ /^[^:=]*[:?+!]*=/)

			if (line !~ ("^[[:space:]]*([a-z]+[[:space:]]+)*" list "[[:space:]]*[:?+!]*=")) {
				if (line ~ ("(eval[[:space:]].*|define[[:space:]]+)" list)) give_up("sets it with eval, define or undefine")
				if (!used && line ~ ("(^|[^A-Za-z0-9_])" list "([^A-Za-z0-9_]|$)")) used = start
				if (!used && line ~ /^[[:space:]]*(-include|sinclude|include)[[:space:]]/) included = start
				return
			}

			name = value = line
			sub(/=.*/, "", name)
			sub(/^[^=]*=/, "", value)
			if (name ~ /[?]$/ && assigned) return
			if (used) give_up("sets it after its use on line " used)
			if (depth) give_up("sets it inside a conditional or a define")
			if (name ~ /override|private|!$/) give_up("sets it with override, private or !=")
			if (value ~ /[^A-Za-z0-9_.+\/[:space:]-]/) give_up("holds more than plain file names")
			if (name !~ /[?+]$/) {
				files = ""
				included = 0
			}
			assigned = 1
			files = files " " value
		}
		{
			sub(/\r$/, "")
			if (!more) start = NR
			# A comment runs over a continued line too, so the lines are joined first.
			more = sub(/\\$/, " ")
			buffer = buffer $0
			if (!more) {
				read_line(buffer)
				buffer = ""
			}
		}
		END {
			if (buffer != "") read_line(buffer)
			if (assigned && included) {
				start = included
				give_up("includes a file that may set it")
			}
			if (unknown != "") print "!" unknown
			else print files
		}
	' list="$1" Makefile
}

# Adds the files variable $1 of the Makefile names, each below $2.
read_list() {
	local names name

	names="$(fetched_files "$1")" || die "cannot read $1 from the Makefile"
	if [[ $names == "!"* ]]; then
		die "cannot tell which files $1 names without running make: Makefile ${names#!}; set it with a plain := or += and literal names, above its first use"
	fi

	for name in $names; do
		common_files[${#common_files[@]}]="$2/$name"
	done
}

read_common_files() {
	if [[ ! -f Makefile ]]; then
		return
	fi

	read_list MK_COMMON_FILES .mk
	read_list MK_COMMON_SCRIPTS scripts
	if [[ ${#common_files[@]} -gt 0 ]]; then
		common_files[${#common_files[@]}]="scripts/bootstrap-mk-common.sh"
	fi
}

is_common_file() {
	local i
	for ((i = 0; i < ${#common_files[@]}; i++)); do
		if [[ $1 == "${common_files[i]}" ]]; then
			return 0
		fi
	done
	return 1
}

# Says whether a path looks absent only because a directory above it cannot be searched.
is_hidden() {
	local parent="$1"
	while [[ $parent == */* ]]; do
		parent="${parent%/*}"
		if [[ -e $parent ]]; then
			[[ -d $parent && ! -x $parent ]]
			return
		fi
	done
	return 1
}

# Says whether a path is a symbolic link or lies below one. git lists neither what a link leads to nor
# what is reached through it: a path below a directory since replaced by a link is a deleted file.
is_linked() {
	local part="$1"
	while [[ ! -L $part ]]; do
		if [[ $part != */* ]]; then
			return 1
		fi
		part="${part%/*}"
	done
}

# A file with no extension says what it is in its first two bytes. One that cannot be read may be a
# script, so it counts as one, and sort_path reports it.
is_script() {
	local magic=""
	if [[ ${1##*/} == *.* ]] || is_linked "$1"; then
		return 1
	fi
	if [[ ! -f $1 ]]; then
		is_hidden "$1"
		return
	fi
	if [[ ! -r $1 ]]; then
		return 0
	fi
	IFS= read -r -n 2 magic <"$1" || true
	[[ $magic == "#!" ]]
}

# One entry per file to judge.
governed_count=0
governed_paths=()
governed_licenses=()
governed_docstrings=()
unreadable=()

# Gives a path to the first license that governs it, and records which patterns matched something.
# The comparison comes first in the loop, which runs once per pattern for every tracked file.
sort_path() {
	local path="$1" base="${1##*/}" license=-1 exempted=0 docstring=0 docstrings=" " matched="" i

	for ((i = 0; i < pattern_count; i++)); do
		# Unquoted on purpose: the right-hand side is a glob.
		# shellcheck disable=SC2053
		if [[ ${pattern_by_name[i]} -eq 1 ]]; then
			[[ $base == ${pattern_globs[i]} ]] || continue
		else
			[[ $path == ${pattern_globs[i]} ]] || continue
		fi

		case "${pattern_kinds[i]}" in
		exempt) exempted=1 ;;
		docstring)
			# The license is not known yet when this line comes before its govern lines.
			docstrings="$docstrings${pattern_licenses[i]} "
			;;
		scripts | govern)
			if [[ ${pattern_kinds[i]} == scripts ]] && ! is_script "$path"; then
				continue
			fi
			if [[ $license -lt 0 ]]; then
				license="${pattern_licenses[i]}"
			fi
			matched="$matched $i"
			;;
		esac
		pattern_used[i]=1
	done

	# A tracked file deleted in the working tree is not this check's concern, nor is a submodule, or
	# a symbolic link or what lies below one: it has no text of its own, and the target is judged only
	# if it is tracked and governed under its own name.
	if [[ $license -lt 0 || $exempted -eq 1 ]] || is_linked "$path" || is_common_file "$path"; then
		return
	fi
	if [[ ! -f $path ]] && ! is_hidden "$path"; then
		return
	fi

	for i in $matched; do
		pattern_judged[i]=1
		if [[ ${pattern_licenses[i]} -eq $license ]]; then
			pattern_won[i]=1
		fi
	done

	if [[ ! -r $path ]]; then
		unreadable[${#unreadable[@]}]="$path"
		return
	fi

	if [[ $docstrings == *" $license "* ]]; then
		docstring=1
	fi

	governed_paths[governed_count]="$path"
	governed_licenses[governed_count]=$license
	governed_docstrings[governed_count]=$docstring
	governed_count=$((governed_count + 1))
}

# The index names the files, so one that is staged and not yet committed is checked too.
read_paths() {
	local path previous=""

	git ls-files -z >"$TEMP/paths" || die "git could not list the tracked files"

	while IFS= read -r -d '' path; do
		# git names a path in a merge conflict once per side.
		if [[ $path != "$previous" ]]; then
			sort_path "$path"
			previous="$path"
		fi
	done <"$TEMP/paths"
}

# --- The headers ---------------------------------------------------------------------------------

# Prints one record per file named after the first three arguments, in one awk process: starting one
# or more per file took seconds on every commit. A record is the number of the file, counted from
# the first argument, and each line of its window without its comment marker and the blanks around
# it (some tools write two after a #), all separated by FIELD.
# An empty file prints nothing. The paths start with ./, which keeps awk from reading one with an =
# in it as an assignment.
read_windows() {
	local first="$1" window="$2" docstring="$3"
	shift 3
	awk -v first="$first" -v window="$window" -v docstring="$docstring" -v field="$FIELD" '
		# A line without its comment marker and the blanks around it.
		function bare(line) {
			sub(/^[[:space:]]*(#+|\/\/+!?|\/\*+!?|\*+|--+|;+|%+|<!--+)?[[:space:]]*/, "", line)
			return line
		}
		function finish() {
			if (state == "before") record = record lead
			if (record != "") print record
		}
		BEGIN { for (i = 1; i < ARGC; i++) number[ARGV[i]] = first + i - 1 }
		FNR == 1 {
			finish()
			record = number[FILENAME]
			taken = 0
			lead = ""
			state = docstring ? "before" : "window"
			# The window of a Python file starts after its shebang and module docstring.
			if (docstring && /^#!/) next
		}
		{ sub(/\r$/, "") }
		# Comments and blank lines may precede a docstring. Whether one follows decides what they are:
		# the start of the window, or lines that a header may stand in too but that take no room from
		# the window after the docstring.
		state == "before" {
			if (/^[[:space:]]*(#|$)/) {
				if (++taken <= window) lead = lead field bare($0)
				next
			}
			record = record lead
			state = "window"
			text = $0
			sub(/^[rRuU]/, "", text)
			quotes = substr(text, 1, 3)
			if (quotes == "\"\"\"" || quotes == "\047\047\047") {
				if (!index(substr(text, 4), quotes)) state = "docstring"
				# An empty line keeps a statement from running on from one side to the other.
				if (lead != "") record = record field
				taken = 0
				next
			}
		}
		state == "docstring" {
			if (index($0, quotes)) state = "window"
			next
		}
		++taken > window { nextfile }
		{ record = record field bare($0) }
		END { finish() }
	' "$@"
}

lacking=()
forbidden=()
misattributed=()
judged=()

# The window starts and ends with FIELD, so each of its lines stands between two.
window_has_match() {
	local rest="${1#"$FIELD"}" regex="$2" line
	while [[ -n $rest ]]; do
		line="${rest%%"$FIELD"*}"
		if [[ $line =~ $regex ]]; then
			return 0
		fi
		rest="${rest#*"$FIELD"}"
	done
	return 1
}

# Every line that starts a provenance statement must complete it, on itself or over as many lines
# as the license lets it wrap. Fails at the first one that does not.
window_names_sources() {
	local rest="${1#"$FIELD"}" license="$2" line following statement taken
	local start="${provenance_starts[license]}" regex="${provenance_regexes[license]}"

	while [[ -n $rest ]]; do
		line="${rest%%"$FIELD"*}"
		rest="${rest#*"$FIELD"}"
		if [[ $line != "$start"* ]]; then
			continue
		fi

		statement="$line"
		following="$rest"
		taken=1
		while ! [[ $statement =~ $regex ]]; do
			line="${following%%"$FIELD"*}"
			if [[ $taken -ge ${provenance_wraps[license]} || -z $line ]]; then
				return 1
			fi
			statement="$statement $line"
			following="${following#*"$FIELD"}"
			taken=$((taken + 1))
		done
	done
	return 0
}

judge_window() {
	local path="$1" license="$2" window="$3" value i complete=1 clean=1

	for ((i = 0; i < rule_count; i++)); do
		if [[ ${rule_licenses[i]} -ne $license ]]; then
			continue
		fi
		value="${rule_values[i]}"
		case "${rule_kinds[i]}" in
		line) [[ $window == *"$FIELD$value$FIELD"* ]] || complete=0 ;;
		text) [[ $window == *"$value"* ]] || complete=0 ;;
		regex) window_has_match "$window" "$value" || complete=0 ;;
		forbid) [[ $window != *"$value"* ]] || clean=0 ;;
		esac
	done

	if [[ $complete -eq 0 ]]; then
		lacking[${#lacking[@]}]="$path"
	fi
	if [[ $clean -eq 0 ]]; then
		forbidden[${#forbidden[@]}]="$path"
	fi
	if [[ -n ${provenance_starts[license]} && $window == *"${provenance_starts[license]}"* ]] &&
		! window_names_sources "$window" "$license"; then
		misattributed[${#misattributed[@]}]="$path"
	fi
}

# Judges the files named after the first three arguments, the numbers of which start at the first.
judge_chunk() {
	local first="$1" license="$2" docstring="$3" record number i
	shift 3
	judged=()

	read_windows "$first" "${license_windows[license]}" "$docstring" "$@" >"$TEMP/windows" ||
		die "awk could not read the governed files"

	while IFS= read -r record; do
		number="${record%%"$FIELD"*}"
		judged[number]=1
		judge_window "${batch[number]}" "$license" "${record#"$number"}$FIELD"
	done <"$TEMP/windows"

	# awk says nothing of an empty file, which has no header either.
	for ((i = first; i < first + $#; i++)); do
		if [[ -z ${judged[i]:-} ]]; then
			lacking[${#lacking[@]}]="${batch[i]}"
		fi
	done
}

# Prints a list of paths as it is, except that a name holding a control character, such as a
# newline, is quoted so that it stays on its line.
print_paths() {
	local path
	for path in "$@"; do
		if [[ $path == *[[:cntrl:]]* ]]; then
			printf '  %q\n' "$path" >&2
		else
			printf '  %s\n' "$path" >&2
		fi
	done
}

# Says what a header of this license must hold, so that a listed file can be put right.
print_requirements() {
	local license="$1" i
	echo "Each needs, in its first ${license_windows[license]} lines (the comment marker aside):" >&2
	for ((i = 0; i < rule_count; i++)); do
		if [[ ${rule_licenses[i]} -eq $license && ${rule_kinds[i]} != forbid ]]; then
			printf '    %-5s  %s\n' "${rule_kinds[i]}" "${rule_values[i]}" >&2
		fi
	done
	echo "Copy the header from a file of the same kind that has it, with the year of the new file's first commit." >&2
}

# Judges every file of one license and reports it. Returns 1 when a file breaks a rule.
check_files_of() {
	local license="$1" docstring i first count bytes status=0
	local name="${license_names[license]}"
	local batch operands
	lacking=()
	forbidden=()
	misattributed=()

	for docstring in 0 1; do
		batch=()
		operands=()
		for ((i = 0; i < governed_count; i++)); do
			if [[ ${governed_licenses[i]} -eq $license && ${governed_docstrings[i]} -eq $docstring ]]; then
				batch[${#batch[@]}]="${governed_paths[i]}"
				operands[${#operands[@]}]="./${governed_paths[i]}"
			fi
		done
		for ((first = 0; first < ${#batch[@]}; first += count)); do
			bytes=0
			for ((count = 0; count < CHUNK && first + count < ${#batch[@]}; count++)); do
				# Each operand also takes a closing NUL and a pointer.
				bytes=$((bytes + ${#operands[first + count]} + 9))
				if [[ $count -gt 0 && $bytes -gt $CHUNK_BYTES ]]; then
					break
				fi
			done
			judge_chunk "$first" "$license" "$docstring" "${operands[@]:first:count}"
		done
	done

	if [[ ${#lacking[@]} -gt 0 ]]; then
		echo "These files lack the $name header:" >&2
		print_paths "${lacking[@]}"
		print_requirements "$license"
		status=1
	fi
	if [[ ${#forbidden[@]} -gt 0 ]]; then
		echo "The header of these files holds text that the $name header may not, such as another licence's:" >&2
		print_paths "${forbidden[@]}"
		status=1
	fi
	if [[ ${#misattributed[@]} -gt 0 ]]; then
		echo "These files have a provenance statement that does not name its source as required:" >&2
		print_paths "${misattributed[@]}"
		echo "A line starting \"${provenance_starts[license]}\" must match: ${provenance_regexes[license]}" >&2
		status=1
	fi
	return "$status"
}

# Says whether a license got any file to judge.
license_won() {
	local i
	for ((i = 0; i < pattern_count; i++)); do
		if [[ ${pattern_licenses[i]} -eq $1 && ${pattern_won[i]} -eq 1 ]]; then
			return 0
		fi
	done
	return 1
}

# Says whether a tracked file lies below a directory of this name.
is_tracked_directory() {
	local path
	while IFS= read -r -d '' path; do
		if [[ /$path == */"$1"/* ]]; then
			return 0
		fi
	done <"$TEMP/paths"
	return 1
}

# A file goes to the first license that governs it, so a special case written below the general one
# is never applied. It is an error where that was plainly not meant: for a pattern that names a path,
# and for a license that is left with no file at all.
check_overridden() {
	local i="$1"
	if [[ ${pattern_by_name[i]} -eq 0 ]] || ! license_won "${pattern_licenses[i]}"; then
		echo "$CONF:${pattern_lines[i]}: an earlier license governs every file that matches ${pattern_texts[i]}; move license ${license_names[pattern_licenses[i]]} above it" >&2
		return 1
	fi
	echo "$CONF:${pattern_lines[i]}: note: an earlier license governs every file that matches ${pattern_texts[i]}" >&2
}

# A pattern that matches no tracked file may be a typo. One that governs a named path is an error,
# since the files it was written for would go unchecked without a word, and so is the bare name of a
# directory, which takes a trailing slash. The others are only named:
# "*.tsx" may be waiting for the first such file, and a mistyped exemption shows by itself, through
# the files it fails to exempt.
check_patterns() {
	local i status=0

	for ((i = 0; i < pattern_count; i++)); do
		if [[ ${pattern_used[i]} -eq 1 ]]; then
			if [[ ${pattern_judged[i]} -eq 1 && ${pattern_won[i]} -eq 0 ]]; then
				check_overridden "$i" || status=1
			fi
			continue
		fi
		if [[ ${pattern_kinds[i]} == govern && ${pattern_texts[i]} != *[*?[]* ]] &&
			is_tracked_directory "${pattern_texts[i]}"; then
			echo "$CONF:${pattern_lines[i]}: ${pattern_texts[i]} is a directory, not a file; write it with its path from the root and a trailing slash, such as ${pattern_texts[i]}/" >&2
			status=1
		elif [[ ${pattern_kinds[i]} == govern && ${pattern_by_name[i]} -eq 0 ]]; then
			echo "$CONF:${pattern_lines[i]}: no tracked file matches the governed path ${pattern_texts[i]}; correct or remove it" >&2
			status=1
		else
			echo "$CONF:${pattern_lines[i]}: note: no tracked file matches ${pattern_texts[i]}" >&2
		fi
	done
	return "$status"
}

root="$(git rev-parse --show-toplevel)" || die "not inside a git working tree"
cd "$root" || die "cannot enter $root"

read_conf
read_common_files

# The output of git and awk goes through files rather than pipes: their exit status counts, and bash
# reads a pipe one byte at a time, which took seconds on a large repository.
TEMP="$(mktemp -d)" || die "cannot create a temporary directory"
trap 'rm -rf "$TEMP"' EXIT

read_paths

status=0
check_patterns || status=1

if [[ ${#unreadable[@]} -gt 0 ]]; then
	echo "These files cannot be read:" >&2
	print_paths "${unreadable[@]}"
	status=1
fi

if [[ $governed_count -eq 0 ]]; then
	echo "No governed file found: the patterns in $CONF leave nothing to check." >&2
	exit 1
fi

for ((license = 0; license < license_count; license++)); do
	check_files_of "$license" || status=1
done

if [[ $status -eq 0 ]]; then
	echo "License headers: $governed_count files checked, all carry their header."
fi
exit "$status"
