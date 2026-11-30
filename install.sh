#!/bin/sh
set -eu

base=${TERAT_BASE_URL:-https://raw.githubusercontent.com/svliantiss/terat/main}
bindir=${TERAT_BIN:-$HOME/.local/bin}
zshrc=${ZDOTDIR:-$HOME}/.zshrc

say() { printf '%s\n' "$*"; }

# A download is five silent round trips, which reads as a hang. The spinner draws
# only when stderr is a terminal, so `... | sh >log` and captured output stay
# byte-for-byte what they were. It reuses terat's own frames.
spin_fd=''
[ -t 2 ] && spin_fd=2
spin_pid=''
spin_file=''
spin_draw() {
	[ -n "$spin_fd" ] || return 0
	printf '%b' "$1" >&"$spin_fd" 2>/dev/null || :
}
spin_stop() {
	[ -n "$spin_pid" ] || return 0
	# The loop watches for this file disappearing and stops on its own, so the
	# sleep inside it cannot draw one more frame after the work has finished.
	rm -f "$spin_file"
	# Kill as well as signal: the loop may be inside `sleep`, and until that child
	# is gone it can still draw one more frame over the restored cursor.
	kill "$spin_pid" 2>/dev/null || :
	wait "$spin_pid" 2>/dev/null || :
	spin_pid=''
	spin_draw '\r\033[K\033[?25h'
}
# How wide the pane is, minus what the frame needs, so a label can be trimmed.
spin_width() {
	spin_cols=''
	if [ -n "${COLUMNS:-}" ]; then
		spin_cols=$COLUMNS
	elif spin_cols=$(stty size <&2 2>/dev/null); then
		spin_cols=${spin_cols#* }
	fi
	case $spin_cols in
	'' | *[!0-9]*) spin_cols=80 ;;
	esac
	[ "$spin_cols" -gt 24 ] || spin_cols=24
	echo $((spin_cols - 6))
}
spin_start() {
	[ -n "$spin_fd" ] || return 0
	spin_stop
	spin_file=${TMPDIR:-/tmp}/terat-spin.$$
	: >"$spin_file"
	spin_draw '\033[?25l'
	# A label longer than the pane wraps, and \r\033[K only erases the row the
	# cursor is on, so the wrapped tail stays behind and pushes the prompt up.
	# Trim to fit instead: the path in "installing to ..." is the usual offender.
	spin_label=$1
	spin_max=$(spin_width)
	if [ "${#spin_label}" -gt "$spin_max" ]; then
		spin_label=$(printf '%s' "$spin_label" | cut -c1-"$spin_max")
	fi
	(
		case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
		*[Uu][Tt][Ff]*8*) frames='⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏' ;;
		*) frames='- \\ | /' ;;
		esac
		set -f
		while [ -e "$spin_file" ]; do
			for f in $frames; do
				[ -e "$spin_file" ] || break
				spin_draw "\r\033[K  $f  $spin_label"
				sleep 0.1 2>/dev/null || sleep 1
			done
		done
	) &
	spin_pid=$!
}
trap 'spin_stop' EXIT
# A trap on INT replaces the default, so it must exit too: otherwise Ctrl+C only
# stops the spinner and the installer carries on installing.
trap 'spin_stop; exit 130' INT TERM

rat() {
	[ -t 1 ] || return 0
	cat <<'ART'
   (\_/)
  ( •_•)   te(r)at — Terminal At / Terminal Rat
  / > @    Type @@ -> it fires immediately (no Enter, no daemon)

ART
}

die() { printf 'terat: %s\n' "$*" >&2; exit 1; }

get() {
	if [ -n "${TERAT_SRC_DIR:-}" ]; then
		cat "$TERAT_SRC_DIR/$2" 2>/dev/null || die "no $2 in $TERAT_SRC_DIR"
	elif command -v curl >/dev/null 2>&1; then
		curl -fsSL "$1/$2" || die "could not download $2"
	elif command -v wget >/dev/null 2>&1; then
		wget -qO- "$1/$2" || die "could not download $2"
	else
		die "needs curl or wget"
	fi
}

drop_rc() {
	[ -f "$zshrc" ] || return 0
	if grep -qF "source $bindir/terat.zsh" "$zshrc"; then
		grep -vF "source $bindir/terat.zsh" "$zshrc" >"$zshrc.terat.tmp" || :
		mv "$zshrc.terat.tmp" "$zshrc"
	fi
}

ghostty_conf=${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config
ghostty_key='keybind = ctrl+shift+i=text:\x1b[105;6u'

add_keybind() {
	[ -f "$ghostty_conf" ] || return 0
	grep -qF "$ghostty_key" "$ghostty_conf" && return 0
	{
		printf '\n# terat: ctrl+shift+i asks in this terminal. Ghostty does not send it\n'
		printf '# by default: Ctrl+I is the TAB byte, so the modifier is lost first.\n'
		printf '%s\n' "$ghostty_key"
	} >>"$ghostty_conf"
	say "ctrl+shift+i added to $ghostty_conf"
}

drop_keybind() {
	[ -f "$ghostty_conf" ] || return 0
	grep -qF "$ghostty_key" "$ghostty_conf" || return 0
	grep -vF "$ghostty_key" "$ghostty_conf" |
		grep -vF '# terat: ctrl+shift+i asks in this terminal' |
		grep -vF '# by default: Ctrl+I is the TAB byte' >"$ghostty_conf.terat.tmp" || :
	mv "$ghostty_conf.terat.tmp" "$ghostty_conf"
}

for arg in "${1:-}" "${0:-}"; do
	if [ "$arg" = "--uninstall" ]; then
		drop_rc
		drop_keybind
		rm -f "$bindir/terat" "$bindir/terat.zsh" "$bindir/terat.lua" \
			"$bindir/terat-trace.awk" "$bindir/terat-trace.js"
		say "removed terat from $bindir"
		exit 0
	fi
done

tmp=$(mktemp -d 2>/dev/null || mktemp -d -t terat)
trap 'rm -rf "$tmp"' EXIT
trap 'spin_stop; rm -rf "$tmp"; exit 130' INT TERM

spin_start 'downloading terat'
get "$base" terat >"$tmp/terat" || exit 1
spin_start 'downloading terat.zsh'
get "$base" terat.zsh >"$tmp/terat.zsh" || exit 1
spin_start 'downloading terat.lua'
get "$base" terat.lua >"$tmp/terat.lua" || exit 1
spin_start 'downloading tracers'
get "$base" terat-trace.awk >"$tmp/terat-trace.awk" 2>/dev/null || :
get "$base" terat-trace.js >"$tmp/terat-trace.js" 2>/dev/null || :
spin_stop

spin_start 'checking the download'
head -n 1 "$tmp/terat" | grep -q '^#!/bin/sh' ||
	die "the download is not terat; check $base"
grep -q '_terat_accept' "$tmp/terat.zsh" ||
	die "the download is not terat.zsh; check $base"
grep -q 'rex.action' "$tmp/terat.lua" ||
	die "the download is not terat.lua; check $base"

spin_stop
spin_start "installing"
mkdir -p "$bindir" || die "cannot create $bindir"
chmod 755 "$tmp/terat" "$tmp/terat.zsh"
mv "$tmp/terat" "$bindir/terat"
mv "$tmp/terat.zsh" "$bindir/terat.zsh"
mv "$tmp/terat.lua" "$bindir/terat.lua"
if [ -s "$tmp/terat-trace.awk" ] && grep -qF 'TERAT_TRACE_Q' "$tmp/terat-trace.awk"; then
	chmod 644 "$tmp/terat-trace.awk"
	mv "$tmp/terat-trace.awk" "$bindir/terat-trace.awk"
fi
if [ -s "$tmp/terat-trace.js" ]; then
	chmod 644 "$tmp/terat-trace.js"
	mv "$tmp/terat-trace.js" "$bindir/terat-trace.js"
fi

spin_stop
"$bindir/terat" --version >/dev/null 2>&1 ||
	die "$bindir/terat will not run"

at_added=''
if command -v zsh >/dev/null 2>&1; then
	if [ -f "$zshrc" ] && grep -qF "source $bindir/terat.zsh" "$zshrc"; then
		:
	else
		printf 'source %s\n' "$bindir/terat.zsh" >>"$zshrc"
		at_added=1
		say "ask mode added to $zshrc"
	fi
else
	say "zsh is not installed: terat works, but ask mode needs it"
fi

add_keybind

rat
"$bindir/terat" --version

# This installer runs as a child of the shell that started it, so it cannot
# bind a key in that shell: the new line in .zshrc is only read at startup.
# Typing @@ there answers "command not found" and looks broken. Say so, and
# name the one command that fixes it, rather than leaving people to guess.
if [ -n "$at_added" ]; then
	say ""
	say "ask mode is not live in THIS shell yet; it is read at startup."
	say "to use @@ right now, run:  exec zsh"
	say "or open a new tab."
fi

found=''
for a in pi claude codex opencode grok dsh; do
	command -v "$a" >/dev/null 2>&1 && found="$found $a"
done
if [ -n "$found" ]; then
	say "agents found:$found"
	say "no key to set: each agent holds its own"
	case " $found " in
	*' pi '*) ;;
	*) say "note: pi answers by default and is not installed; use terat claude 'q' or set one with terat set agent" ;;
	esac
else
	say "no agent found. terat wraps one of: pi claude codex opencode grok dsh"
	say "install one and it answers; terat has no key of its own"
fi

# Reflect the shell the user will actually get, not this child process: a
# .zshrc that already exports $bindir means there is nothing to tell them.
on_path=''
case ":${PATH}:" in
*":$bindir:"*) on_path=1 ;;
esac
if [ -z "$on_path" ] && [ -f "$zshrc" ] && grep -qF "$bindir" "$zshrc" &&
	grep -qE "^[[:space:]]*export[[:space:]]+PATH" "$zshrc"; then
	on_path=1
fi
if [ -z "$on_path" ]; then
	say "note: $bindir is not on PATH; add it with"
	case $bindir in
	"$HOME"/*) say "  echo 'export PATH=\"\$HOME/${bindir#"$HOME"/}:\$PATH\"' >> ~/.zshrc" ;;
	*) say "  echo 'export PATH=\"$bindir:\$PATH\"' >> ~/.zshrc" ;;
	esac
fi

if [ -d "${XDG_CONFIG_HOME:-$HOME/.config}/rex" ]; then
	say "Rex is installed. For Cmd+Shift+I there, add to its init.lua:"
	say "  dofile(\"$bindir/terat.lua\")"
fi
