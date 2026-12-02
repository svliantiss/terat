
typeset -g TERAT_MODE=0
typeset -g TERAT_SYMBOL=${TERAT_SYMBOL:-🟅}
typeset -g TERAT_GLYPH=${TERAT_GLYPH:-❯}

_terat_env=${${(%):-%x}:A:h}/.env
if [[ -r $_terat_env ]]; then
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
unset _terat_env

typeset -g _terat_ask_bin=${_terat_ask_bin:-${${(%):-%x}:A:h}/terat}
[[ -x $_terat_ask_bin ]] || _terat_ask_bin=terat

typeset -g TERAT_THREAD=${TERAT_THREAD:-$HOME/.terat/thread.$$}
export TERAT_THREAD
mkdir -p "${TERAT_THREAD:h}" 2>/dev/null
find "${TERAT_THREAD:h}" -name 'thread.[0-9]*' -mtime +1 -delete 2>/dev/null


_terat_cmd() {
	_terat_off=''
	[[ -n $TERAT_RAW && ! -e $TERAT_RAW ]] && _terat_raw
	_terat_off=$(_terat_bytes)
	[[ $1 == terat* || $1 == _terat* ]] && return
	print -r -- "cmd: $1" >>"$TERAT_THREAD"
	_terat_pending=1
	_terat_last=$1
	if _terat_tui "$1"; then
		_terat_off=''
		_terat_pending=0
		return 0
	fi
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
	rm -f "$slv" "$pidf"
	local body="echo \$PPID >$pidf; tty >$slv; stty -echo; exec sleep 2147483647"
	local -a cmd=(script -q /dev/null /bin/sh -c "$body")
	local i
	for i in 1 2; do
		{ "${cmd[@]}" </dev/null 2>/dev/null } | tee -a "$TERAT_RAW" >&$_terat_out_fd &!
		local job=$!
		for i in {1..50}; do [[ -s $slv && -s $pidf ]] && break; sleep 0.02; done
		[[ -s $slv && -s $pidf ]] && break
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

_terat_capture_on() {
	(( _terat_tee_fd )) || return 0
	_terat_resize
	exec 1>&$_terat_tee_fd 2>&$_terat_tee_fd
}
_terat_capture_off() { (( _terat_out_fd )) && exec 1>&$_terat_out_fd 2>&$_terat_err_fd }

_terat_bytes() {
	[[ -n $TERAT_RAW && -e $TERAT_RAW ]] && wc -c <"$TERAT_RAW" 2>/dev/null | tr -d ' '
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
	local now=$(_terat_bytes)
	(( now > _terat_off )) || return 0
	local out=$(
		tail -c +$((_terat_off + 1)) "$TERAT_RAW" 2>/dev/null |
			grep -avxF -- "$_terat_last" | sed '/^[[:space:]]*$/d'
	)
	_terat_strip "$out"
	out=$REPLY
	[[ -n $out ]] || return 0
	local cap=${TERAT_OUT:-40} n=$(print -r -- "$out" | wc -l | tr -d ' ')
	print -r -- "out:" >>"$TERAT_THREAD"
	(( n > cap )) && print -r -- "  (last $cap of $n lines)" >>"$TERAT_THREAD"
	print -r -- "$out" | tail -n "$cap" | sed 's/^/  /' >>"$TERAT_THREAD"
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
			local p
			p=$("$_terat_bin" "$@" 2>/dev/null) || p='%~ '
			(( TERAT_MODE )) && p=${p//$TERAT_GLYPH/$TERAT_SYMBOL}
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
typeset -g _terat_expand=$([[ -o histexpand ]] && print 1)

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
	LBUFFER+='@'
	if [[ $LBUFFER == '@@' || $LBUFFER == *[[:space:]]'@@' ]]; then
		BUFFER='@@'
		_terat_accept
	fi
}
zle -N _terat_at
bindkey '@' _terat_at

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
_terat_line() {
	print -r -- "$1"
}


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

	if (( ! TERAT_MODE )) && [[ $q == '@@'* ]]; then
		unsetopt localoptions
		TERAT_MODE=1
		_terat_apply
		BUFFER=
		if [[ -z ${${q#@@}//[[:space:]]/} ]]; then
			zle reset-prompt
			return
		fi
		_terat_words "${q#@@}"
		if _terat_named "$_terat_out[1]"; then
			_terat_ask "${q#@}"
		else
			_terat_ask "${${q#@@}# }"
		fi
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
			print -s -- "$cmd"
			_terat_line "$q"
			print -r -- "cmd: $cmd" >>"$TERAT_THREAD"
			local out=$TERAT_THREAD.out
			: >"$out"
			if _terat_tui "$cmd"; then
				local tio=$(stty -g </dev/tty 2>/dev/null)
				eval -- "$cmd"
				local rc=$?
				[ -n "$tio" ] && stty "$tio" </dev/tty 2>/dev/null
				rm -f "$out"
				_terat_pending=0 _terat_off=''
				_terat_apply
				zle reset-prompt 2>/dev/null
				return
			fi
			local off=$(_terat_bytes)
			_terat_capture_on
			eval -- "$cmd"
			local rc=$?
			_terat_capture_off
			off=${off:-0}
			local i prev=-1 now
			for i in {1..40}; do
				now=$(_terat_bytes)
				[[ $now == $prev ]] && break
				prev=$now
				sleep 0.02
			done
			if [[ -n $TERAT_RAW && -s $TERAT_RAW && $now -gt $off ]]; then
				tail -c +$((off + 1)) "$TERAT_RAW" >"$out" 2>/dev/null
				_terat_strip "$(<$out)"
				print -r -- "$REPLY" >"$out"
			fi
			if [[ -s $out ]]; then
				local cap=${TERAT_OUT:-40} n=$(wc -l <"$out" | tr -d ' ')
				(( n > cap )) && print -r -- "out: (last $cap of $n lines)" \
					>>"$TERAT_THREAD" || print -r -- "out:" >>"$TERAT_THREAD"
				tail -n "$cap" "$out" | sed 's/^/  /' >>"$TERAT_THREAD"
			fi
			rm -f "$out"
			(( rc )) && print -r -- "exit: $rc" >>"$TERAT_THREAD"
			_terat_pending=0 _terat_off=''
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
	# Hand the question to zsh as a command line and let zsh run it.
	#
	# zsh then does exactly what it does for `ls` or `tree`: breaks the line
	# after the text already on screen, runs the command, and paints the next
	# prompt itself. terat's spinner and answer appear under the question, and
	# the prompt comes back at its native size and place.
	#
	# Every earlier attempt drew from inside the widget and each one produced a
	# visible defect, so none of these should be revived:
	#   * stepping the cursor up over the prompt and reprinting it -- any
	#     miscount moved or resized the prompt, and a wrapped prompt cannot be
	#     counted at all, so the prompt jumped, changed shape, or vanished;
	#   * capturing the answer asynchronously (zle -F) and placing it by hand,
	#     with the same miscount;
	#   * printing the answer then `zle reset-prompt`, which erases the lines
	#     just printed, so the answer disappeared;
	#   * `zle -I` after the answer, which leaves one empty line under it -- the
	#     difference that made ask mode look unlike a real command;
	#   * blanking PROMPT while busy, which left the prompt missing entirely.
	# Letting zsh accept the line is what makes Return indistinguishable from
	# running a normal command.
	_terat_busy=0
	local bin=${_terat_ask_bin:-terat}
	# Show `terat -- question` only when that is what the binary actually is:
	# the installed copy on PATH. Anything else -- a checkout being tested, or an
	# explicit _terat_ask_bin stub -- keeps its path, because replacing it with
	# the name would run the wrong program.
	# `*(/)#terat` needs extendedglob, which is not set here, so match the name
	# plainly and let the resolved-path comparison do the real work.
	if [[ ${bin:t} == terat && ${bin:A} == ${commands[terat]:A} ]] && (( $+commands[terat] )); then
		bin=terat
	fi
	# Built word by word, not with ${(q)array[@]} inside the quotes: that form
	# escapes every space, so `what is broken` arrived as a single argument. It
	# still read correctly on screen, which is why it looked fine -- but terat
	# decides what is an @file by testing arguments one at a time, and one
	# argument containing a whole question cannot be a path. Quoting each word
	# separately keeps plain words plain (`-- what is broken`) and still keeps a
	# word with a space in it (an @file path) a single argument.
	local w
	BUFFER="${(q)bin} --"
	for w in "${_terat_out[@]}"; do
		# Quote only words that need it. ${(q)} is correct but escapes glob
		# characters with backslashes, so a question ending in `?` arrived on
		# screen as `Hlleo\?` and read like a bug. Single-quoting just those
		# words keeps them one argument and shows `'Hlleo?'` instead.
		if [[ $w == *[^A-Za-z0-9._/@:+,-]* ]]; then
			BUFFER+=" ${(qq)w}"
		else
			BUFFER+=" $w"
		fi
	done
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
precmd_functions=(_terat_rc $precmd_functions)
[[ -o interactive ]] && _terat_raw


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
	[[ -n $TERAT_RAW ]] && rm -f "$TERAT_RAW" "$TERAT_RAW.slv" "$TERAT_RAW.pid"
}
add-zsh-hook zshexit _terat_clean

TRAPINT() {
	_terat_busy=0
	(( TERAT_MODE )) && { TERAT_MODE=0; _terat_apply }
	return 130
}
