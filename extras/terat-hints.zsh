# terat-hints.zsh -- an extension, not part of the terat base.
#
# After a command fails, offer a correction in the prompt as ghost text. Tab
# accepts it. The mechanism is the same one zsh-autosuggestions uses
# (POSTDISPLAY plus a Tab widget), and the design is the same one Warp's
# command-corrections crate uses: a table of hand written rules, no model call,
# no popup, no new conversation. The prompt stays in normal mode.
#
#   source ~/.local/bin/terat.zsh
#   source /path/to/terat-hints.zsh
#
# Requires terat.zsh first: it reads the failed command and its exit status from
# the thread terat already writes, and reuses _terat_strip.
#
# Debugging: set TERAT_CORRECT_LOG to a path and every decision is appended.

# --- what failed ---------------------------------------------------------
# terat already records both halves of what is needed, in $TERAT_THREAD:
#
#     cmd: mkdir foo/bar      written by preexec (terat.zsh:37)
#     exit: 1                 written by _terat_rc, and ONLY when rc != 0
#                             (terat.zsh:130)
#     out:                    captured output
#       mkdir: foo: No such file or directory
#     cmd: mkdir -p foo/bar   the retry, so no exit line follows it
#
# Two things follow, and both cost real time to learn by measurement:
#
#   1. The last "cmd:" line is normally the command the user is about to type,
#      because preexec runs before precmd. So it cannot be taken on its own.
#   2. A successful command writes no exit line at all, so "the last nonzero
#      exit" keeps returning a failure that has already been fixed, and the hint
#      sticks on screen forever. Measured with `mkdir foo/bar`, Tab, Enter.
#
# The rule that satisfies both: take the most recent cmd line, and report it
# only if an exit line follows it with a nonzero status.
_terat_hint_failed() {
	_terat_failed_rc='' _terat_failed_cmd=''
	[[ -s ${TERAT_THREAD:-} ]] || return 1
	# Read with builtins only. This ran on every prompt and paid `tail | awk`
	# (~4 ms) even when there was nothing to correct. The file is bounded in
	# practice, and `$(<file)` is a builtin in zsh, so this is ~0 ms.
	local -a lines
	local _size=0
	zmodload -F zsh/stat b:zstat 2>/dev/null
	zstat -A _size +size -- "$TERAT_THREAD" 2>/dev/null
	if (( _size > 131072 )); then
		# $() reads the whole file. For the rare transcript that has grown
		# past 128 KB, take the tail instead of loading all of it at every
		# prompt.
		lines=("${(@f)$(command tail -n 40 "$TERAT_THREAD" 2>/dev/null)}")
	else
		lines=("${(@f)$(<"$TERAT_THREAD")}")
	fi
	local i cmd='' rc='' l
	for (( i = ${#lines}; i >= 1; i-- )); do
		l=${lines[i]}
		case $l in
		'exit: '*)
			[[ -n $rc ]] || rc=${l#exit: } ;;
		'cmd: '*)
			cmd=${l#cmd: }
			break ;;
		esac
	done
	[[ -n $cmd && -n $rc ]] || return 1
	[[ $rc == 0 ]] && return 1
	[[ $rc == <-> ]] || return 1
	_terat_failed_rc=$rc
	_terat_failed_cmd=$cmd
	return 0
}

# The output a failed command printed, with escapes removed. Reimplemented
# rather than calling _terat_grab, which also writes to the ask-mode thread.
_terat_hint_output() {
	REPLY=''
	[[ -s $TERAT_RAW && -n $_terat_off ]] || return 1
	_terat_bytes
	local now=$REPLY
	[[ -n $now ]] && (( now > _terat_off )) || return 1
	local out
	local new=$((now - _terat_off)) window=${TERAT_GRAB_BYTES:-65536}
	local take=$new bounded=0 partial=0
	# The last 40 lines, taken from a bounded window at the end of the file.
	# Streaming the slice from its offset through tail -n 40 read every byte a
	# 10 MB build printed, even though only its tail is ever examined. tail -c N
	# seeks from the end; fall back to the whole slice for very long lines.
	(( take > window )) && { take=$window; bounded=1; partial=1; }
	local -a lines keep
	local l
	while :; do
		out=$(command tail -c "$take" "$TERAT_RAW" 2>/dev/null)
		lines=("${(@f)out}")
		# A bounded window can start mid-line; that fragment is not output.
		(( partial && ${#lines} > 1 )) && lines=("${lines[@]:1}")
		if (( bounded && ${#lines} < 40 )); then
			take=$new bounded=0 partial=0
			continue
		fi
		(( ${#lines} > 40 )) && lines=("${(@)lines[-40,-1]}")
		break
	done
	# Drop the echoed command before stripping: stripping a megabyte of build
	# output only then to look at its tail was the most expensive thing a
	# failed command could do.
	keep=()
	for l in "${lines[@]}"; do
		[[ -n $l && $l != "$_terat_last" ]] && keep+=("$l")
	done
	(( ${#keep} > 40 )) && keep=("${(@)keep[-40,-1]}")
	out="${(F)keep}"
	_terat_strip "$out"
	return 0
}

# --- matching a mistyped command -----------------------------------------
# Warp uses difflib's ratio at a cutoff of 0.6. I tried that shape first, a
# longest-common-subsequence ratio, and measured that it is wrong here:
#
#     gti vs git   = 66
#     gti vs gtail = 75
#
# `gtail` is a real binary on this machine, one of the GNU coreutils aliases
# alongside gtac, gtimeout and gtouch, so a ratio reliably prefers it over the
# command the user obviously meant. Edit distance does not make that mistake,
# because gti to git is a single transposition while gti to gtail inserts twice.
# Measured: 1 against 2.
_terat_editdist() {
	emulate -L zsh
	local a=$1 b=$2
	local la=${#a} lb=${#b}
	local i j cost best
	# Keyed "i,j". Associative because zsh arrays are 1-based and this needs a
	# real row 0 and column 0.
	local -A d=()
	for (( i = 0; i <= la; i++ )); do d[$i,0]=$i; done
	for (( j = 0; j <= lb; j++ )); do d[0,$j]=$j; done
	for (( i = 1; i <= la; i++ )); do
		for (( j = 1; j <= lb; j++ )); do
			if [[ $a[i] == $b[j] ]]; then
				cost=0
			else
				cost=1
			fi
			best=$(( ${d[$((i-1)),$j]} + 1 ))
			cost=$(( ${d[$i,$((j-1))]} + 1 ))
			(( cost < best )) && best=$cost
			if [[ $a[i] == $b[j] ]]; then
				cost=${d[$((i-1)),$((j-1))]}
			else
				cost=$(( ${d[$((i-1)),$((j-1))]} + 1 ))
			fi
			(( cost < best )) && best=$cost
			if (( i > 1 && j > 1 )) && [[ $a[i] == $b[j-1] && $a[i-1] == $b[j] ]]; then
				cost=$(( ${d[$((i-2)),$((j-2))]} + 1 ))
				(( cost < best )) && best=$cost
			fi
			d[$i,$j]=$best
		done
	done
	print -r -- "${d[$la,$lb]}"
}

# True when two words are anagrams, which is the signature of a transposition
# typo: sl against ls. Used only to break ties, never to match.
_terat_is_anagram() {
	local a=$1 b=$2
	(( ${#a} == ${#b} )) || return 1
	# split into characters, sort, rejoin with no separator
	local sa sb
	sa=$(print -r -- "$a" | fold -w1 | sort | tr -d '\n')
	sb=$(print -r -- "$b" | fold -w1 | sort | tr -d '\n')
	[[ $sa == $sb ]]
}

# Prints the cheapest candidate within _TERAT_TYPO_MAX edits, or nothing.
_terat_hint_closest() {
	setopt localoptions extendedglob
	local want=$1
	shift
	local -a words=("$@")
	# One child for all candidates. `dist=$(_terat_editdist ...)` inside the
	# loop forked a subshell per candidate: 1429 candidates was ~530 ms on
	# command-not-found, the slowest thing in the whole shell layer. The same
	# Damerau-Levenshtein DP and tie-break run in awk in a few ms. The
	# candidate array goes through the environment: print -l piped to awk and
	# sort -u in the caller were processes on every typo, and a here-string
	# adds a temp file in this zsh (H1, measured).
	_terat_cand="${(F)words}" awk -v want="$want" -v max="$_TERAT_TYPO_MAX" '
		function anagram(a, b,    i, n, c, p, y) {
			if (length(a) != length(b)) return 0
			y = b
			for (i = 1; i <= length(a); i++) {
				c = substr(a, i, 1)
				p = index(y, c)
				if (p == 0) return 0
				y = substr(y, 1, p - 1) substr(y, p + 1)
			}
			return 1
		}
		function ed(a, b,    la, lb, i, j, t, best, c) {
			split("", d)
			la = length(a); lb = length(b)
			for (i = 0; i <= la; i++) d[i SUBSEP 0] = i
			for (j = 0; j <= lb; j++) d[0 SUBSEP j] = j
			for (i = 1; i <= la; i++) for (j = 1; j <= lb; j++) {
				t = (substr(a, i, 1) == substr(b, j, 1)) ? 0 : 1
				best = d[(i - 1) SUBSEP j] + 1
				c = d[i SUBSEP (j - 1)] + 1; if (c < best) best = c
				c = d[(i - 1) SUBSEP (j - 1)] + t; if (c < best) best = c
				if (i > 1 && j > 1 && substr(a, i, 1) == substr(b, j - 1, 1) && substr(a, i - 1, 1) == substr(b, j, 1)) {
					c = d[(i - 2) SUBSEP (j - 2)] + 1
					if (c < best) best = c
				}
				d[i SUBSEP j] = best
			}
			return d[la SUBSEP lb]
		}
		BEGIN {
			minlen = length(want) - max
			maxlen = length(want) + max
			bestd = 99
			# The candidate array arrives in the environment and is split
			# here. A here-string adds a temp file and awk -v cannot carry a
			# newline; an environment value avoids both.
			count = split(ENVIRON["_terat_cand"], arr, "\n")
			for (idx = 1; idx <= count; idx++) {
				w = arr[idx]
				if (w == "" || w == want) continue
				n = length(w)
				# A one letter candidate is never a useful repair: `sl` was being
				# "corrected" to `l`. The old guard, kept.
				if (n < 2 || n < minlen || n > maxlen) continue
				# A typo keeps a real start or is a transposition/anagram.
				# Without that, a missing tool gets "fixed" into an unrelated
				# short binary: imsg send -> mg send (or mesg send).
				wan = anagram(want, w)
				p = length(want)
				if (p > 2) p = 2
				if (!wan && substr(want, 1, p) != substr(w, 1, p)) continue
				dist = ed(want, w)
				if (dist < bestd) { bestd = dist; best = w; continue }
				if (dist == bestd && best != "") {
					# Tie break, in order: anagram first (sl to ls), then shorter,
					# then lexicographic, so the answer never depends on hash order.
					ban = anagram(want, best)
					if (wan > ban) best = w
					else if (wan == ban && (n < length(best) || (n == length(best) && w < best))) best = w
				}
			}
			if (bestd <= max) print best
		}
	'
	return 0
}

# --- the rules -----------------------------------------------------------
# Each rule reads four globals and prints a replacement command line, or
# nothing:
#   _tc_cmd   the failed command line, as typed
#   _tc_head  its first word, with any directory stripped, so ./x becomes x
#   _tc_rc    its exit status
#   _tc_out   its output, lowercased
# Rules are tried in order and the first non-empty answer wins. Command-specific
# rules come before generic ones, which is also Warp's ordering.

_terat_rule_no_such_dir_mkdir() {
	[[ $_tc_head == mkdir ]] || return 1
	[[ $_tc_cmd == *' -p'* || $_tc_cmd == -p* ]] && return 1
	_terat_reply=${_tc_cmd/mkdir/mkdir -p}; return 0
}

_terat_rule_no_such_dir_cd() {
	[[ $_tc_head == cd ]] || return 1
	_terat_reply="mkdir -p ${_tc_cmd#cd } && $_tc_cmd"; return 0
}

_terat_rule_grep_needs_r() {
	[[ $_tc_head == grep ]] || return 1
	[[ $_tc_cmd == *' -r'* || $_tc_cmd == *' -R'* || $_tc_cmd == *--recursive* ]] && return 1
	[[ $_tc_out == *"is a directory"* ]] || return 1
	_terat_reply=${_tc_cmd/grep/grep -r}; return 0
}

_terat_rule_cat_is_dir() {
	[[ $_tc_head == cat ]] || return 1
	[[ $_tc_out == *"is a directory"* ]] || return 1
	_terat_reply="ls ${_tc_cmd#cat }"; return 0
}

_terat_rule_chmod_x() {
	[[ $_tc_cmd == "chmod "* ]] && return 1
	[[ $_tc_out == *"permission denied"* ]] || return 1
	_terat_reply="chmod +x ${_tc_cmd%% *}"; return 0
}

_terat_rule_git_push_upstream() {
	[[ $_tc_cmd == "git push" ]] || return 1
	[[ $_tc_out == *"no upstream branch"* ]] || return 1
	local br
	br=$(command git rev-parse --abbrev-ref HEAD 2>/dev/null) || return 1
	[[ -n $br && $br != HEAD ]] || return 1
	_terat_reply="git push --set-upstream origin $br"; return 0
}

_terat_rule_git_status_typo() {
	(( _tc_rc == 1 )) || return 1
	[[ $_tc_head == git ]] || return 1
	case $_tc_cmd in
		"git stat"|"git stauts"|"git stats"|"git sta") ;;
		*) return 1 ;;
	esac
	_terat_reply="git status"; return 0
}

_terat_rule_command_not_found() {
	# Keyed on the exit code alone. Measured: `gti status` puts nothing useful
	# into $TERAT_RAW, because zsh sends "command not found" to stderr, so the
	# typed name is what identifies the typo.
	(( _tc_rc == 127 )) || return 1
	local -a known
	known=( ${(k)commands} ${(k)aliases} ${(k)functions} ${(k)builtins} )
	known=( ${(u)known} )
	local want
	want=$(_terat_hint_closest "$_tc_head" "${known[@]}")
	[[ -n $want ]] || return 1
	_terat_reply=${_tc_cmd/#${_tc_head}/$want}; return 0
}

_terat_rules=(
	_terat_rule_no_such_dir_mkdir
	_terat_rule_no_such_dir_cd
	_terat_rule_grep_needs_r
	_terat_rule_cat_is_dir
	_terat_rule_chmod_x
	_terat_rule_git_push_upstream
	_terat_rule_git_status_typo
	_terat_rule_command_not_found
)

# --- showing and accepting it --------------------------------------------
# POSTDISPLAY set from precmd is thrown away by the prompt repaint that follows,
# and `zle reset-prompt` inside precmd does not save it either. Both were
# measured. A zle-line-init widget sets it from inside ZLE, before the first
# paint, and that survives. So precmd decides, zle-line-init shows.
_terat_hint_dbg() {
	[[ -n ${TERAT_CORRECT_LOG:-} ]] || return 0
	print -r -- "$*" >>"$TERAT_CORRECT_LOG"
}

_terat_hint_clear() {
	POSTDISPLAY=
	_terat_fix=''
}

# How the ghost looks. Same mechanism zsh-autosuggestions uses: POSTDISPLAY is
# drawn in the normal foreground unless a region_highlight range covers it, so
# without this the hint looks exactly like text already in the buffer.
#
# The default follows the user's own autosuggestions colour when it is set, so
# the two ghosts are indistinguishable instead of two different greys. On this
# machine ~/.zshrc:225 sets fg=#6c7086, so that is what gets used here too.
typeset -g _TERAT_HINT_STYLE=${_TERAT_HINT_STYLE:-${ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE:-fg=8}}

# region_highlight entries this file owns, so it never removes someone else's.
typeset -ga _terat_hint_region

_terat_hint_unpaint() {
	local r
	for r in "${_terat_hint_region[@]}"; do
		region_highlight=("${(@)region_highlight:#$r}")
	done
	_terat_hint_region=()
}

# Paints "$1" after the cursor as dimmed ghost text and marks it as ours.
_terat_hint_paint() {
	_terat_hint_unpaint
	POSTDISPLAY=$1
	[[ -n $1 ]] || return 0
	local span="$#BUFFER $(($#BUFFER + $#POSTDISPLAY)) $_TERAT_HINT_STYLE"
	region_highlight+=("$span")
	_terat_hint_region+=("$span")
}

_terat_hint_line_init() {
	if (( $+functions[_terat_hint_orig_line_init] )); then
		_terat_hint_orig_line_init
	fi
	if [[ -n $_terat_fix ]]; then
		_terat_hint_paint "[tab] $_terat_fix"
	else
		_terat_hint_unpaint
		POSTDISPLAY=
	fi
	zle -R
}

_terat_hint_tab() {
	if [[ -n $_terat_fix ]]; then
		BUFFER=$_terat_fix
		CURSOR=${#BUFFER}
		_terat_fix=''
		_terat_hint_unpaint
		POSTDISPLAY=
		zle -R
		return 0
	fi
	zle ${_terat_hint_prev_tab:-expand-or-complete}
}

_terat_hint_pre_redraw() {
	# Chain the previous line-pre-redraw hook first: syntax highlighting and
	# other plugins use this widget too. The old version replaced it.
	if (( $+functions[_terat_hint_orig_pre_redraw] )); then
		_terat_hint_orig_pre_redraw
	fi
	# Any edit invalidates the suggestion, so it never sits in front of text it
	# no longer matches. Same rule zsh-autosuggestions applies.
	[[ -n $_terat_fix ]] || return 0
	_terat_fix=''
	_terat_hint_unpaint
	POSTDISPLAY=
	zle -R
}

_terat_hint_install() {
	# zsh-autosuggestions also uses POSTDISPLAY and Tab. It is loaded from
	# ~/.zshrc:216 on this machine, so coexistence is not hypothetical and was
	# measured: the hint still appears and Tab still accepts it, because this
	# file is sourced after it and rebinds '^I' afterwards. Both can be loaded.
	# The one visible effect is that a correction replaces a history suggestion
	# on the empty line, which is the intent: a fresh failure is more useful
	# than a repeated command. Nothing is refused here; the check only warns if
	# the load order is reversed, which would leave Tab bound to autosuggest.
	if (( $+functions[_zsh_autosuggest_start] )); then
		typeset -g _terat_hint_saw_autosuggest=1
	fi

	# Remember whatever `^I` was bound to (terat's own @file completion,
	# autosuggestions, or the completion widget) and hand it back when no fix
	# is armed. Hard-coding expand-or-complete broke completion whenever this
	# extension was sourced after a widget that owned Tab.
	# bindkey's output goes through a temp file rather than a command
	# substitution: the substitution forks a shell (~1.2 ms), the file path with
	# builtin rm is ~0.3 ms once zsh/files is loaded, which _terat_rm does.
	local _tabfile=${TMPDIR:-/tmp}/.terat-hint-tab.$$
	: >"$_tabfile"
	bindkey '^I' >"$_tabfile" 2>/dev/null
	local _tabkey _prev _rest
	IFS=' ' read -r _tabkey _prev _rest <"$_tabfile"
	_terat_rm -f "$_tabfile"
	_prev=${_prev:-expand-or-complete}
	[[ $_prev == _terat_hint_tab ]] || typeset -g _terat_hint_prev_tab=$_prev
	zle -N _terat_hint_tab
	bindkey '^I' _terat_hint_tab

	# Chain to an existing line-init rather than replacing it, so another plugin
	# using the same widget keeps working.
	if (( $+functions[zle-line-init] )); then
		functions[_terat_hint_orig_line_init]="$functions[zle-line-init]"
	fi
	zle -N _terat_hint_line_init
	zle -N zle-line-init _terat_hint_line_init

	zle -N _terat_hint_pre_redraw
	_terat_hint_azhw=''
	# add-zle-hook-widget chains all line-pre-redraw hooks properly. Autoloading
	# it costs ~2 ms the first time (its function file is read and compiled), so
	# only load it when there is an existing pre-redraw hook to protect, which
	# is the syntax-highlighting case. With no hook to chain, bind directly: if
	# a plugin later loads add-zle-hook-widget, that helper captures the widget
	# that is already installed as its first hook. A later plugin that assigns
	# zle-line-pre-redraw itself would clobber the helper path too.
	# zle-line-pre-redraw is a widget, not necessarily a function: zle -N only
	# records it in the widget table. zsh/zleparameter exposes that table and
	# loads in microseconds.
	zmodload zsh/zleparameter 2>/dev/null
	if (( $+widgets[zle-line-pre-redraw] )); then
		if autoload -Uz add-zle-hook-widget 2>/dev/null &&
			add-zle-hook-widget line-pre-redraw _terat_hint_pre_redraw 2>/dev/null; then
			typeset -g _terat_hint_azhw=1
		else
			# Older shells without the helper: save and call the previous
			# function so syntax highlighting survives.
			functions[_terat_hint_orig_pre_redraw]="$functions[zle-line-pre-redraw]"
			zle -N zle-line-pre-redraw _terat_hint_pre_redraw
		fi
	else
		zle -N zle-line-pre-redraw _terat_hint_pre_redraw
	fi
}

# --- the hook ------------------------------------------------------------
# Decides only. Painting is zle-line-init's job, for the reason above.
_terat_hint_precmd() {
	_terat_fix=''
	(( TERAT_MODE )) && { _terat_hint_dbg "skip: ask mode"; return 0; }
	(( _terat_busy )) && { _terat_hint_dbg "skip: busy"; return 0; }

	local rc cmd
	_terat_hint_failed || { _terat_hint_dbg "skip: no failure"; return 0; }
	rc=$_terat_failed_rc
	cmd=$_terat_failed_cmd
	[[ -n $cmd ]] || return 0

	# 130 is Ctrl-C and 141 is SIGPIPE, which is what a closed pager gives you.
	# Warp counts both as success (refs.local/warp/crates/warp_core/src/
	# command.rs SUCCESSFUL_EXIT_CODES), so neither raises a hint here.
	(( rc == 130 || rc == 141 )) && { _terat_hint_dbg "skip: rc=$rc counts as success"; return 0; }

	local -a parts
	parts=(${(z)cmd})
	_tc_cmd=$cmd
	_tc_head=${parts[1]:t}
	_tc_rc=$rc
	# The function leaves its answer in REPLY, so this no longer pays a
	# subshell per prompt just to capture a string already in memory.
	_terat_hint_output 2>/dev/null
	_tc_out=${(L)REPLY}

	_terat_hint_dbg "failed rc=$rc cmd=[$cmd] head=[$_tc_head]"

	local fix rule
	for rule in "${_terat_rules[@]}"; do
		# Each rule used to run in `$(...)`: eight subshells on every failed
		# command even when the first rule was the only one that could match.
		_terat_reply=''
		"$rule" 2>/dev/null
		if [[ -n $_terat_reply ]]; then
			fix=$_terat_reply
			_terat_hint_dbg "  $rule -> [$fix]"
			break
		fi
	done

	if [[ -n $fix && $fix != "$cmd" ]]; then
		_terat_fix=$fix
		_terat_hint_dbg "fix=[$fix]"
	else
		_terat_hint_dbg "no rule matched"
	fi
	return 0
}

# Removes the extension from the running shell. Clearing _terat_fix or unsetting
# TERAT_CORRECT_LOG is not enough: precmd rebuilds the flag on the very next
# prompt. The hook, the flag and the Tab binding have to go together. Measured.
_terat_hint_uninstall() {
	precmd_functions=(${precmd_functions:#_terat_hint_precmd})
	_terat_fix=''
	_terat_hint_unpaint
	POSTDISPLAY=
	bindkey '^I' ${_terat_hint_prev_tab:-expand-or-complete}
	if [[ -n ${_terat_hint_azhw:-} ]]; then
		add-zle-hook-widget -d line-pre-redraw _terat_hint_pre_redraw 2>/dev/null
	elif (( $+functions[_terat_hint_orig_pre_redraw] )); then
		zle -N zle-line-pre-redraw _terat_hint_orig_pre_redraw
	else
		zle -D zle-line-pre-redraw 2>/dev/null
	fi
	_terat_hint_azhw=''
	zle -D _terat_hint_tab 2>/dev/null
	zle -D _terat_hint_line_init 2>/dev/null
	zle -D _terat_hint_pre_redraw 2>/dev/null
	print -r -- "terat-hints: removed from this shell"
}

# How many edits away a typed command may be from a real one. Two catches a
# transposition (gti), a single typo (lsit), and one extra or missing letter.
typeset -g _TERAT_TYPO_MAX=2

typeset -g _terat_fix=''
typeset -g _terat_hint_prev_tab='' _terat_hint_azhw=''
typeset -g _tc_cmd='' _tc_head='' _tc_rc=0 _tc_out=''
typeset -g _terat_reply='' _terat_failed_rc='' _terat_failed_cmd=''
precmd_functions+=(_terat_hint_precmd)
[[ -o interactive ]] && _terat_hint_install
