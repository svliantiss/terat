
typeset -g TERAT_MODE=0
typeset -g TERAT_SYMBOL=${TERAT_SYMBOL:-🟅}
typeset -g TERAT_GLYPH=${TERAT_GLYPH:-❯}

_terat_env=${${(%):-%x}:A:h}/.env
_terat_env_on=0
case ${TERAT_ENV_FILE:-} in
1 | on | yes | true) _terat_env_on=1 ;;
esac
if (( _terat_env_on )) && [[ -r $_terat_env ]]; then
	while IFS='=' read -r _terat_k _terat_v; do
		case $_terat_k in
		TERAT_OTLP | TERAT_OTLP_KEY) ;;
		*) continue ;;
		esac
		_terat_v=${_terat_v%$'\r'}
		_terat_v=${_terat_v#[\"\']}
		_terat_v=${_terat_v%[\"\']}
		[[ -n $_terat_v ]] || continue
		export "$_terat_k=$_terat_v"
	done <"$_terat_env"
	unset _terat_k _terat_v
fi
unset _terat_env _terat_env_on

typeset -g _terat_ask_bin=${_terat_ask_bin:-${${(%):-%x}:A:h}/terat}
[[ -x $_terat_ask_bin ]] || _terat_ask_bin=terat

typeset -g TERAT_THREAD=${TERAT_THREAD:-$HOME/.terat/thread.$$}
export TERAT_THREAD
# Old thread files are pruned only when a matching file exists. A glob with a
# glob qualifier is a builtin; the old `find -delete` was a process on every
# shell startup even when there was nothing to delete. The age is two days,
# which is what find -mtime +1 selected. The thread directory itself is made
# when the first command or question needs it (terat and _terat_cmd both check),
# so there is no mkdir -p process at activation either.
_terat_old=( "${TERAT_THREAD:h}"/thread.[0-9]*(N.mh+48) )
(( $#_terat_old )) && command rm -f -- "${_terat_old[@]}" 2>/dev/null
unset _terat_old

# The size of the capture file is read while capturing a command. `wc -c` was
# two processes and a subshell each time; zstat is a builtin, so this is the
# difference between ~3 ms and ~0 ms per command. The module is loaded on the
# first _terat_bytes call rather than on every shell startup.
typeset -g _terat_stat=0
# zsh/files makes rm and mkdir builtins, and zselect waits without a sleep
# child. Both modules are loaded on first need, so a shell that runs no
# commands pays neither the module load nor a process.
typeset -g _terat_zfiles=0
_terat_load_files() {
	(( _terat_zfiles )) && return 0
	zmodload -F zsh/files b:rm b:mkdir 2>/dev/null
	zmodload zsh/zselect 2>/dev/null
	_terat_zfiles=1
	return 0
}
_terat_rm() {
	(( _terat_zfiles )) || _terat_load_files
	if (( ${+builtins[rm]} )); then
		builtin rm "$@"
	else
		command rm "$@"
	fi
}
_terat_mkdir() {
	(( _terat_zfiles )) || _terat_load_files
	if (( ${+builtins[mkdir]} )); then
		builtin mkdir "$@"
	else
		command mkdir "$@"
	fi
}
_terat_nap() {
	(( _terat_zfiles )) || _terat_load_files
	if (( ${+builtins[zselect]} )); then
		zselect -t "$1" 2>/dev/null
	else
		sleep 0.02 2>/dev/null || sleep 1
	fi
}


_terat_cmd() {
	_terat_off=''
	[[ -n $TERAT_RAW && ! -e $TERAT_RAW ]] && _terat_raw
	[[ $1 == terat* || $1 == _terat* ]] && return
	# The directory can vanish under a running shell: `terat uninstall` removes
	# ~/.terat, and so does anything that clears it. Without this, every command
	# after that printed "_terat_cmd:5: no such file or directory" until the
	# terminal was closed, which reads as terat still being installed. The test
	# is a builtin, so it costs nothing when the directory is there.
	[[ -d ${TERAT_THREAD:h} ]] || _terat_mkdir -p "${TERAT_THREAD:h}" 2>/dev/null
	print -r -- "cmd: $1" >>"$TERAT_THREAD" 2>/dev/null
	_terat_pending=1
	_terat_last=$1
	if _terat_tui "$1"; then
		_terat_off=''
		_terat_pending=0
		return 0
	fi
	_terat_raw_ensure
	_terat_bytes
	_terat_off=$REPLY
	_terat_capture_on
}

_terat_tui() {
	local -a words=(${(z)1})
	local c=${words[1]:t}
	[[ $c == [a-z]* ]] || return 1
	local -a tuis=(
		pi vim vi nvim view less more most man top htop btop bt nano emacs
		fzf tmux screen zellij ssh mosh tig lazygit k9s watch dialog dialog1
		ncdu powertop glances irssi weechat mutt neomutt ranger nnn lf broot
	)
	(( $tuis[(Ie)$c] ))
}

_terat_pty() {
	setopt localoptions
	[[ -n ${commands[script]-} ]] || return 1
	local slv=$TERAT_RAW.slv pidf=$TERAT_RAW.pid
	_terat_rm -f "$slv" "$pidf"
	# -onlcr matters. This pty exists so the trace can record what a command
	# wrote, and it is fed the same bytes the real terminal gets. With onlcr on,
	# the kernel turns every \n into \r\n *here* as well, and the user's terminal
	# then turns that \r\n into a second line break -- so `! ls` printed every
	# line twice as tall (a blank line between each). The outer terminal already
	# does the newline expansion, so this one must not.
	local body="echo \$PPID >$pidf; tty >$slv; stty -echo -onlcr; exec sleep 2147483647"
	local -a cmd=(script -q /dev/null /bin/sh -c "$body")
	local i
	for i in 1 2; do
		{ "${cmd[@]}" </dev/null 2>/dev/null } | tee -a "$TERAT_RAW" >&$_terat_out_fd &!
		local job=$!
		_terat_wait_relay "$slv" "$pidf" && break
		kill $job 2>/dev/null
		cmd=(script -q -c "$body" /dev/null)
	done
	if [[ -s $slv && -s $pidf ]] && exec {_terat_tee_fd}<>"$(<$slv)"; then
		_terat_relay=$(<$pidf)
		_terat_slv=$(<$slv)
		_terat_size=''
		_terat_resize
		return 0
	fi
	[[ -s $pidf ]] && _terat_relay=$(<$pidf)
	kill ${_terat_relay:-$job} 2>/dev/null
	_terat_relay=0
	rm -f "$slv" "$pidf"
	return 1
}

# Wait for script to write the slave path and pid. zselect's smallest timeout
# is one hundredth of a second, so the old 10ms nap rounded the setup up to the
# next 10ms tick even when the files were ready in between. Poll with a zero
# timeout first (builtin, about 0.04ms a look), then fall back to the ordinary
# 10ms nap so a slow machine still gets a full second. Systems without zselect
# skip the busy part and keep the 10ms nap.
_terat_wait_relay() {
	_terat_load_files
	local i
	if (( ${+builtins[zselect]} )); then
		for i in {1..500}; do
			[[ -s $1 && -s $2 ]] && return 0
			_terat_nap 0
		done
	fi
	for i in {1..100}; do
		[[ -s $1 && -s $2 ]] && return 0
		_terat_nap 1
	done
	return 1
}

_terat_resize() {
	local s=$COLUMNS/$LINES
	[[ $s == $_terat_size || -z $_terat_slv ]] && return 0
	stty -f "$_terat_slv" rows $LINES cols $COLUMNS 2>/dev/null
	_terat_size=$s
}

_terat_raw() {
	TERAT_RAW=${TERAT_RAW-${TMPDIR:-/tmp}/terat.$$.raw}
	[[ -n $TERAT_RAW ]] || return 0
	export TERAT_RAW
	if (( _terat_tee_fd )); then
		[[ -e $TERAT_RAW ]] && return 0
		_terat_shutdown
	fi
	: >"$TERAT_RAW"
	exec {_terat_out_fd}>&1 {_terat_err_fd}>&2
	_terat_pty || exec {_terat_tee_fd}>> >(tee -a "$TERAT_RAW")
}

# Start the raw capture relay on first need instead of at source. It sets up a
# pty, a tee and a pid/slave wait (~40 ms on this machine), which every shell
# paid at terminal activation even if it never ran a command. An explicitly
# empty TERAT_RAW is the documented way to turn capture off.
_terat_raw_ensure() {
	(( _terat_tee_fd )) && return 0
	[[ -o interactive ]] || return 1
	(( ${+TERAT_RAW} )) && [[ -z $TERAT_RAW ]] && return 1
	_terat_raw
	return 0
}

_terat_capture_on() {
	(( _terat_tee_fd )) || return 0
	_terat_resize
	exec 1>&$_terat_tee_fd 2>&$_terat_tee_fd
}
_terat_capture_off() { (( _terat_out_fd )) && exec 1>&$_terat_out_fd 2>&$_terat_err_fd }

_terat_bytes() {
	REPLY=''
	[[ -n $TERAT_RAW && -e $TERAT_RAW ]] || return 0
	local st
	if (( ! _terat_stat )); then
		zmodload -F zsh/stat b:zstat 2>/dev/null
		_terat_stat=1
	fi
	if zstat -A st +size -- "$TERAT_RAW" 2>/dev/null; then
		REPLY=$st
	else
		# The module is loadable in stock zsh; if it is not, keep the answer
		# correct rather than the speed: one wc instead of wc|tr.
		REPLY=$(command wc -c <"$TERAT_RAW" 2>/dev/null)
	fi
	return 0
}

_terat_rc() {
	local rc=$?
	_terat_capture_off
	(( _terat_pending && rc )) && print -r -- "exit: $rc" >>"$TERAT_THREAD"
	(( _terat_pending )) && _terat_grab
	_terat_pending=0
}

_terat_strip() {
	setopt localoptions extendedglob
	REPLY=${1//$'\e'\[[0-9;?]#[a-zA-Z]/}
	REPLY=${REPLY//$'\e'\][^$'\a']#$'\a'/}
	REPLY=${REPLY//$'\x04'$'\b'$'\b'/}
	REPLY=${REPLY//$'\r'/}
}

_terat_grab() {
	[[ -s $TERAT_RAW && -n $_terat_off ]] || return 0
	_terat_bytes
	local now=$REPLY
	(( now > _terat_off )) || return 0
	local new=$((now - _terat_off)) cap=${TERAT_OUT:-40}
	# BSD tail -c +offset took ~200 ms just to emit a 5 MB slice, and splitting
	# all of its lines took seconds. Only the last cap lines are kept, so read a
	# bounded window from the end of the file first (tail -c N seeks instead of
	# +offset streaming). If that window has fewer than cap lines (very long
	# lines), fall back to the whole slice so the selection stays exact.
	local window=${TERAT_GRAB_BYTES:-65536} take=$new bounded=0 partial=0
	(( take > window )) && { take=$window; bounded=1; partial=1; }
	local out
	out=$(command tail -c "$take" "$TERAT_RAW" 2>/dev/null)
	local -a lines keep
	local l n
	while :; do
		lines=("${(@f)out}")
		# tail -c reads from the end, so a bounded window can start in the
		# middle of a line. Drop that fragment before keeping the tail; it is
		# not part of the output the user saw.
		(( partial && ${#lines} > 1 )) && lines=("${lines[@]:1}")
		keep=()
		for l in "${lines[@]}"; do
			[[ -n $l && $l != "$_terat_last" && -n ${l//[[:space:]]/} ]] && keep+=("$l")
		done
		n=${#keep}
		if (( bounded && n < cap )); then
			out=$(command tail -c "$new" "$TERAT_RAW" 2>/dev/null)
			bounded=0 partial=0
			continue
		fi
		break
	done
	(( n )) || return 0
	(( n > cap )) && keep=("${(@)keep[-cap,-1]}")
	out="${(F)keep}"
	_terat_strip "$out"
	out=$REPLY
	[[ -n $out ]] || return 0
	[[ -d ${TERAT_THREAD:h} ]] || _terat_mkdir -p "${TERAT_THREAD:h}" 2>/dev/null
	{
		print -r -- "out:"
		if (( n > cap )); then
			if (( bounded )); then
				print -r -- "  (last $cap lines)"
			else
				print -r -- "  (last $cap of $n lines)"
			fi
		fi
		for l in "${(@f)out}"; do
			[[ -n $l ]] && print -r -- "  $l"
		done
	} >>"$TERAT_THREAD" 2>/dev/null
}

# Write the output of a `!cmd` run to the thread. Like _terat_grab, read a
# bounded window from the end of the capture instead of streaming a large
# output from its offset. The bang path has no echoed-command or blank-line
# filter: it strips the whole window and keeps the last TERAT_OUT lines.
_terat_bang_grab() {
	local off=$1 now=$2 cap=${TERAT_OUT:-40}
	local new=$((now - off)) window=${TERAT_GRAB_BYTES:-65536}
	local take=$new bounded=0 partial=0
	(( take > window )) && { take=$window; bounded=1; partial=1; }
	local raw out l
	local -a lines
	local n=0
	while :; do
		raw=$(command tail -c "$take" "$TERAT_RAW" 2>/dev/null)
		lines=("${(@f)raw}")
		# The window can begin mid-line; drop that fragment before keeping a tail.
		(( partial && ${#lines} > 1 )) && lines=("${lines[@]:1}")
		out="${(F)lines}"
		_terat_strip "$out"
		out=$REPLY
		# $(<file) used to drop trailing newlines, then print added one back.
		while [[ $out == *$'\n' ]]; do out=${out%$'\n'}; done
		lines=("${(@f)out}")
		(( ${#lines} )) || lines=("")
		n=${#lines}
		if (( bounded && n < cap )); then
			take=$new bounded=0 partial=0
			continue
		fi
		break
	done
	[[ -n $raw || -n $out ]] || return 0
	{
		if (( n > cap )); then
			if (( bounded )); then
				print -r -- "out: (last $cap lines)"
			else
				print -r -- "out: (last $cap of $n lines)"
			fi
		else
			print -r -- "out:"
		fi
		(( n > cap )) && lines=("${(@)lines[-cap,-1]}")
		for l in "${lines[@]}"; do
			print -r -- "  $l"
		done
	} >>"$TERAT_THREAD" 2>/dev/null
}
typeset -g _terat_pending=0 _terat_off='' _terat_last=''
typeset -g _terat_out_fd=${_terat_out_fd:-0} _terat_err_fd=${_terat_err_fd:-0} _terat_tee_fd=${_terat_tee_fd:-0}
typeset -g _terat_relay=${_terat_relay:-0} _terat_slv=${_terat_slv:-} _terat_size=${_terat_size:-}


if (( ! ${+_terat_wrapped} )); then
	typeset -g _terat_wrapped=1
	if [[ -n ${commands[starship]-} && $PROMPT == *${commands[starship]}* ]]; then
		typeset -g _terat_bin=${commands[starship]}
		PROMPT=${PROMPT//${_terat_bin}/_terat_render}
		_terat_render() {
			# Outside ask mode nothing is substituted, so run the user's
			# starship straight to the terminal. Capturing it with $(...)
			# forked a subshell on every prompt for output that was printed
			# unchanged.
			if (( ! TERAT_MODE )); then
				"$_terat_bin" "$@" 2>/dev/null || print -rn -- '%~ '
				return 0
			fi
			local p
			p=$("$_terat_bin" "$@" 2>/dev/null) || p='%~ '
			p=${p//$TERAT_GLYPH/$TERAT_SYMBOL}
			print -rn -- "$p"
		}
		_terat_glyph() { : }
	else
		typeset -g _terat_plain=$PROMPT
		_terat_glyph() {
			PROMPT=$_terat_plain
			(( TERAT_MODE )) || return 0
			if [[ $PROMPT == *$TERAT_GLYPH* ]]; then
				PROMPT=${PROMPT//$TERAT_GLYPH/$TERAT_SYMBOL}
			else
				PROMPT="$TERAT_SYMBOL "
			fi
		}
	fi
fi

_terat_plugins() {
	if (( TERAT_MODE )); then
		_terat_hl=${(j: :)ZSH_HIGHLIGHT_HIGHLIGHTERS-}
		_terat_as=${(j: :)ZSH_AUTOSUGGEST_STRATEGY-}
		ZSH_HIGHLIGHT_HIGHLIGHTERS=()
		ZSH_AUTOSUGGEST_STRATEGY=()
		POSTDISPLAY=
		region_highlight=()
		unsetopt histexpand
	else
		[[ -n $_terat_hl ]] && ZSH_HIGHLIGHT_HIGHLIGHTERS=(${=_terat_hl})
		[[ -n $_terat_as ]] && ZSH_AUTOSUGGEST_STRATEGY=(${=_terat_as})
		(( _terat_expand )) && setopt histexpand
	fi
}
typeset -g _terat_busy=0
typeset -g _terat_hl _terat_as
# A direct assignment, not `$( [[ -o histexpand ]] && print 1 )`: the command
# substitution forked a subshell at every shell start for a one-character value.
typeset -g _terat_expand=
[[ -o histexpand ]] && _terat_expand=1

_terat_apply() {
	_terat_glyph
	_terat_plugins
	if (( TERAT_MODE )); then
		export TERAT_ON=1
		# Ask mode runs terat from the command line so zsh supervises it, and
		# terat has to know it is drawing under a prompt rather than starting at
		# column 1 of a fresh line. Exporting it here keeps the accepted line
		# looking like a plain `terat -- ...` instead of carrying a TERAT_TTY=1
		# prefix in front of every question.
		export TERAT_TTY=1
	else
		unset TERAT_ON
		unset TERAT_TTY
	fi
}

_terat_key() {
	TERAT_MODE=$(( ! TERAT_MODE ))
	_terat_apply
	zle reset-prompt
}

_terat_trace() {
	case ${TERAT_TRACE:-} in
	1) TERAT_TRACE=; print -r -- 'trace: off' ;;
	*) TERAT_TRACE=1; print -r -- 'trace: on' ;;
	esac
	export TERAT_TRACE
	zle reset-prompt
}
zle -N _terat_key

_terat_at() {
	emulate -L zsh
	# Two at signs are the way in. One @ is not a gesture at all: it is the
	# first character of `@ {prompt}`, which asks one question and leaves the
	# shell alone. Firing on the first @ made that impossible -- the line was
	# cleared and the mode switched on before the prompt could be typed or
	# pasted, so a paste of `@ why did the build fail?` lost its question.
	#
	# This is also the shape the README teaches and what other shells can do
	# with a two-byte sequence, so it stays the contract.
	LBUFFER+='@'
	if [[ $LBUFFER == '@@' || $LBUFFER == *[[:space:]]'@@' ]]; then
		BUFFER='@@'
		_terat_accept
	fi
}
zle -N _terat_at
bindkey '@' _terat_at

# Tab after `@` or `#` completes a file name, and the sigil stays in front.
#
# zsh's own completion cannot do this: the word is `@hello.txt`, so the `@` is
# part of the path it tries to match and nothing is found. Rather than fight the
# completion system, expand the fragment with a glob -- that is all a file
# completion is -- and leave the sigil alone.
#
# The previous Tab binding is remembered and used for every other word, so this
# changes nothing except a word that starts with `@` or `#`.
typeset -g _terat_tab_prev=
if [[ -z $_terat_tab_prev ]]; then
	# Reading bindkey through a temp file avoids the command-substitution fork
	# (~1.2 ms at startup). The file is removed with the builtin from zsh/files,
	# which _terat_rm loads on first use.
	local _terat_tabfile=${TMPDIR:-/tmp}/.terat-tab.$$
	: >"$_terat_tabfile"
	bindkey '^I' >"$_terat_tabfile" 2>/dev/null
	local _terat_tabkey _terat_tabprev _terat_tabrest
	IFS=' ' read -r _terat_tabkey _terat_tabprev _terat_tabrest <"$_terat_tabfile"
	_terat_rm -f "$_terat_tabfile"
	_terat_tab_prev=${_terat_tabprev:-expand-or-complete}
	[[ $_terat_tab_prev == _terat_tab ]] && _terat_tab_prev=expand-or-complete
fi

_terat_tab() {
	emulate -L zsh
	setopt localoptions nullglob
	local w=${LBUFFER##*[[:space:]]}
	if [[ $w == [@#]?* ]]; then
		local sig=${w[1]} frag=${w[2,-1]}
		local base=${LBUFFER[1,$(( ${#LBUFFER} - ${#w} ))]}
		local -a m=( ${~frag}*(N) )
		if (( ${#m} == 1 )); then
			local hit=${m[1]}
			[[ -d $hit ]] && hit+=/
			LBUFFER="$base$sig$hit"
			return 0
		elif (( ${#m} > 1 )); then
			# Extend to the longest common prefix; list the rest.
			local p=${m[1]} x
			for x in "${m[@]}"; do
				while [[ $x != ${p}* ]]; do
					p=${p[1,-2]}
				done
			done
			if (( ${#p} > ${#frag} )); then
				LBUFFER="$base$sig$p"
			else
				zle -M "${(j:  :)${m[@]:#}}"
			fi
			return 0
		fi
	fi
	zle ${_terat_tab_prev:-expand-or-complete}
}
zle -N _terat_tab
bindkey '^I' _terat_tab

_terat_newline() {
	(( TERAT_MODE )) && LBUFFER+=$'\n' || zle .accept-line
}
zle -N _terat_newline
bindkey '\e[13;2u' _terat_newline
bindkey '\e[27;2;13~' _terat_newline
bindkey '\e\r' _terat_newline
bindkey '^Xi' _terat_key
bindkey '^[i' _terat_key
bindkey '\e[105;6u' _terat_key
zle -N _terat_trace
bindkey '^Xt' _terat_trace

# End the line the typed text is on, without touching the prompt: it is already
# on screen exactly as zle laid it out, so this only moves below it. Ask mode no
# longer needs this -- _terat_run hands the question to zsh, which does its own
# line handling. It is kept for the `!cmd` path, which really does run a command
# from inside the widget and must get off the typed line before that command
# writes anything.
#
# What must never come back is the cursor arithmetic this used to do: stepping
# up over the prompt and reprinting it. Any miscount moved or resized the prompt
# and could erase it, and a prompt that wraps cannot be counted at all.
#
# There used to be a `_terat_line` helper here that printed a line for the `!cmd`
# path. It was the duplicate: `!cmd` printed the command a second time under the
# line zle was still displaying. The fix is to clear BUFFER and let the newline
# close the line, so the helper had no callers left and is gone.


_terat_accept() {
	emulate -L zsh
	local q=$BUFFER

	if [[ ${q//[[:space:]]/} == terat ]]; then
		unsetopt localoptions
		TERAT_MODE=$(( ! TERAT_MODE ))
		_terat_apply
		BUFFER=
		zle reset-prompt
		return
	fi

	# Outside the mode, a leading @ does one of three things, and which one is
	# decided by the line the user actually typed:
	#
	#   @@            enter the mode, ask nothing
	#   @@ {prompt}   enter the mode, then ask -- the mode persists afterwards
	#   @ {prompt}    ask this one question and stay a shell
	#
	# The single-at form is the one that makes copy and paste work: a line of
	# `@ why did the build fail?` can be pasted and Returned without the line
	# being cleared out from under it. Firing the mode on the first @ made that
	# impossible, and `@ ?` answered nothing because the question was gone
	# before the @ was even finished.
	#
	# A line of at signs and nothing else is not a question and not an error:
	# it clears. It used to fall through to the shell, which ran a command
	# called "@" and printed "command not found".
	#
	# Files are attached with #name, which is what Tab completes after a # and
	# what the CLI has always read.
	local lead=$q
	while [[ $lead == [[:space:]]* ]]; do
		lead=${lead#?}
	done
	if (( ! TERAT_MODE )) && [[ $lead == '@'* ]]; then
		local body=$lead ats=0
		while [[ $body == '@'* ]]; do
			body=${body#?}
			(( ats++ ))
		done
		while [[ $body == [[:space:]]* ]]; do
			body=${body#?}
		done
		if [[ -z ${${body//@/}//[[:space:]]/} ]]; then
			BUFFER=
			# `@@` and nothing else is the way in. A lone `@` is a stray
			# keystroke: clear it and leave the shell alone rather than
			# switching the prompt out from under the user.
			if (( ats >= 2 )); then
				unsetopt localoptions
				TERAT_MODE=1
				_terat_apply
			fi
			zle reset-prompt
			return
		fi
		if (( ats >= 2 )); then
			unsetopt localoptions
			TERAT_MODE=1
			_terat_apply
			BUFFER=
			_terat_ask "$body"
			return
		fi
		# One @: one question, and the shell stays a shell.
		BUFFER=
		_terat_ask "$body"
		return
	fi

	if (( ! TERAT_MODE )); then
		zle .accept-line
		return
	fi

	# A bare @ or @@ with nothing else on the line is a way out, not a question.
	# Strip every @ before testing: ${q#@} removes one, which is why typing @@ in
	# ask mode used to reach the agent as the question "@@" instead of leaving.
	if [[ $q == '@'* && -z ${${q//@/}//[[:space:]]/} ]]; then
		unsetopt localoptions
		TERAT_MODE=0
		_terat_apply
		BUFFER=
		zle reset-prompt
		return
	fi
	# Inside the mode a leading @ is still the gesture that opened it, never part
	# of the question: @@hello? and @hello? must both reach the agent as "hello?".
	# The @ is dropped together with the space after it, so `@ hello?` does not
	# arrive with a leading blank. This only strips; it never asks, because
	# `!cmd` below has to see the line first.
	if [[ $q == '@'* ]]; then
		while [[ $q == '@'* ]]; do
			q=${q#?}
		done
		while [[ $q == [[:space:]]* ]]; do
			q=${q#?}
		done
		[[ -n $q ]] || { zle reset-prompt; return }
	fi
	BUFFER=
	if [[ -z ${q//[[:space:]]/} ]]; then
		unsetopt localoptions
		TERAT_MODE=0
		_terat_apply
		zle .accept-line
		return
	fi

	if [[ $q == '!'* ]]; then
		local cmd=${q#!}
		if [[ -n ${cmd//[[:space:]]/} ]]; then
			# BUFFER still holds `! ls` and zle is still showing it, so printing
			# the line the way a real shell would duplicated it on screen:
			# `🟅 ! ls! ls`. Clearing BUFFER drops zle's copy without erasing what
			# is already on screen, and the newline closes the line so the command's
			# own output starts cleanly underneath. This is the same shape
			# _terat_run uses for a question, and for the same reason.
			BUFFER=
			print -s -- "$cmd"
			print -r -- ""
			print -r -- "cmd: $cmd" >>"$TERAT_THREAD"
			if _terat_tui "$cmd"; then
				local tio=$(stty -g </dev/tty 2>/dev/null)
				eval -- "$cmd"
				local rc=$?
				[ -n "$tio" ] && stty "$tio" </dev/tty 2>/dev/null
				_terat_pending=0 _terat_off=''
				_terat_apply
				zle reset-prompt 2>/dev/null
				return
			fi
			_terat_raw_ensure
			local off
			_terat_bytes
			off=${REPLY:-0}
			_terat_capture_on
			eval -- "$cmd"
			local rc=$?
			_terat_capture_off
			local i prev=-1 now
			for i in {1..40}; do
				_terat_bytes
				now=${REPLY:-0}
				[[ $now == $prev ]] && break
				prev=$now
				_terat_nap 2
			done
			if [[ -n $TERAT_RAW && -s $TERAT_RAW && $now -gt $off ]]; then
				_terat_bang_grab "$off" "$now"
			fi
			(( rc )) && print -r -- "exit: $rc" >>"$TERAT_THREAD"
			_terat_pending=0 _terat_off=''
			# The command's output went straight to the terminal, so the prompt
			# line has to be painted again underneath it. Without this the prompt
			# was simply gone: the next line started at column 0 with no `🟅`, and
			# the session read as if it had hung. The TUI branch above already does
			# this for the same reason.
			#
			# The newline before it is what keeps the output. reset-prompt repaints
			# from the start of the edited line and emits "erase to end of screen"
			# to do it, so whatever the command had left on the current line went
			# with it: `!ls` printed its listing and lost the last row. Printing the
			# newline first moves the prompt off that line, so the repaint has
			# nothing of the command's left to erase.
			#
			# `zle .accept-line` also fixes the erasing, but it makes zsh treat the
			# command as a partial line: it emits an extra CRLF and a `%` marker,
			# which the `bang-clean` gate catches as double spacing. A newline plus
			# reset-prompt does neither.
			print -r -- ""
			zle reset-prompt 2>/dev/null
		else
			zle reset-prompt
		fi
		return
	fi

	_terat_ask "$q"
}


_terat_words() {
	local -a words parts
	local w i n
	_terat_out=()
	words=( ${(Q)${(z)1}} )
	n=$#words
	i=1
	while (( i <= n )); do
		w=$words[i]
		(( i++ ))
		if [[ $w == [@#]?* ]]; then
			parts=( $w )
			while (( i <= n )) && ! _terat_named "${(j: :)parts}"; do
				parts+=( $words[i] )
				(( i++ ))
			done
			if (( $#parts > 1 )) && ! _terat_named "${(j: :)parts}"; then
				(( i -= $#parts - 1 ))
				parts=( $w )
			fi
			w=${(j: :)parts}
		fi
		_terat_out+=( $w )
	done
}

_terat_named() {
	[[ $1 == [@#]?* ]] || return 1
	local p=${1#[@#]}
	case $p in "~") p=$HOME ;; "~"/*) p=$HOME${p#\~} ;; esac
	[[ -e $p ]]
}

_terat_run() {
	_terat_words "$1"
	_terat_busy=0
	local bin=${_terat_ask_bin:-terat}
	if [[ ${bin:t} == terat && ${bin:A} == ${commands[terat]:A} ]] && (( $+commands[terat] )); then
		bin=terat
	fi

	# The line on screen already reads `🟅 Hlleo?`. That *is* the question, so it
	# stays exactly as typed: no `terat --`, no quoting, no redrawing. Everything
	# below happens after that line, never on top of it.
	#
	# What used to be here, and why it is gone:
	#   * BUFFER="terat -- 'Hlleo?'" + accept-line: zsh echoed an internal
	#     command and backslash-escaped the question (`Hlleo\?`). Ugly.
	#   * drawing from the widget and stepping the cursor back over the prompt:
	#     any miscount moved, resized or erased the prompt.
	#   * print then `zle reset-prompt`: reset-prompt repaints from the start of
	#     the line and wipes the lines just printed, so the answer vanished.
	#
	# The empty line is printed *before* BUFFER is touched. If it is not, the
	# child's first write lands on the question line and overwrites it, because
	# zle clears the edited line as soon as BUFFER changes.
	BUFFER=
	_terat_capture_off
	print -r -- ""

	# Ask mode leaves fd 1 on zsh's capture pty, so a child writing to stdout
	# would be recorded in the trace and never reach the screen -- the answer
	# then reappeared under the *next* prompt, which read like a lost answer.
	# _terat_capture_off above restores the real stdout first, so terat draws
	# straight onto the terminal. TERAT_TTY=1 stops terat adding its own leading
	# newline, which is already printed above.
	COLUMNS=$COLUMNS TERAT_TTY=1 "$bin" -- "${_terat_out[@]}"

	# Accepting the empty line is what makes zsh close the command and paint the
	# next prompt at its normal size and place. It is required on both paths.
	#
	# A one-shot `@ {prompt}` used to take `zle reset-prompt` here instead, and
	# that erased the answer: reset-prompt repaints the edited line from the
	# start, and with a real prompt -- starship's two-line prompt, which is what
	# people actually run -- the repaint covers the lines the answer was printed
	# on. The answer appeared and vanished within a second, which read as the ask
	# being lost. With a bare one-line prompt the repaint happened to land below
	# the answer, so it only showed up under the real prompt.
	#
	# accept-line is safe on the one-shot path too: it re-enters _terat_accept
	# with an empty buffer, and a non-mode shell takes the `zle .accept-line`
	# branch there and closes the line, which is what we want. In the mode it
	# takes the mode-off branch and repaints.
	zle .accept-line
	return 0
}

_terat_ask() {
	_terat_run "$1"
	return 0
}

zle -N accept-line _terat_accept

autoload -Uz add-zsh-hook
add-zsh-hook preexec _terat_cmd
# `source terat.zsh` in a running shell is a normal thing to want, and it must
# be safe. Assigning into precmd_functions directly (rather than going through
# add-zsh-hook) appended a second copy on every source, and a third, each one
# re-capturing the answer. Strip any existing copy first so sourcing is
# idempotent; add-zsh-hook does the same job for preexec above.
precmd_functions=(_terat_rc ${precmd_functions:#_terat_rc})
# The capture pty relay is started on first need by _terat_raw_ensure, not here.
# It costs about 40 ms to set up and an opened-and-closed shell never uses it.


_terat_shutdown() {
	(( _terat_tee_fd )) && exec {_terat_tee_fd}>&- 2>/dev/null
	_terat_tee_fd=0
	(( _terat_relay )) && kill $_terat_relay 2>/dev/null
	_terat_relay=0
	_terat_slv=''
}

_terat_owner=${_terat_owner:-$$}
_terat_clean() {
	(( $$ == _terat_owner )) || return 0
	_terat_shutdown
	[[ -n $TERAT_RAW ]] && _terat_rm -f "$TERAT_RAW" "$TERAT_RAW.slv" "$TERAT_RAW.pid"
}
add-zsh-hook zshexit _terat_clean

TRAPINT() {
	_terat_busy=0
	(( TERAT_MODE )) && { TERAT_MODE=0; _terat_apply }
	return 130
}
