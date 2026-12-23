#!/bin/sh
set -eu

# The installer writes under HOME. Refuse a missing or relative HOME instead of
# silently targeting /.local/bin or a path relative to the cwd.
case ${HOME:-} in
'') printf 'HOME is not set; set HOME to an absolute directory\n' >&2; exit 1 ;;
/*) ;;
*) printf 'HOME must be an absolute path, not %s\n' "$HOME" >&2; exit 1 ;;
esac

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
	echo $((spin_cols - 4))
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
				spin_draw "\r\033[K$f $spin_label"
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
  ( •_•)   te(r)at - Terminal At / Terminal Rat
  / > @    Type @@ to add AI to your terminal

ART
}

die() { printf 'terat: %s\n' "$*" >&2; exit 1; }

get() { # <path relative to the release root>
	if [ -n "${TERAT_SRC_DIR:-}" ]; then
		cat "$TERAT_SRC_DIR/$1" 2>/dev/null || die "no $1 in $TERAT_SRC_DIR"
	elif command -v curl >/dev/null 2>&1; then
		curl -fsSL "$base/$1" || die "could not download $1"
	elif command -v wget >/dev/null 2>&1; then
		wget -qO- "$base/$1" || die "could not download $1"
	else
		die "needs curl or wget"
	fi
}

# The same fetch, but a missing file is not fatal. Used for the bundled
# extension, so installing from a release that predates it still installs terat
# instead of dying on a 404.
try_get() { # <path relative to the release root>
	if [ -n "${TERAT_SRC_DIR:-}" ]; then
		cat "$TERAT_SRC_DIR/$1" 2>/dev/null
	elif command -v curl >/dev/null 2>&1; then
		curl -fsSL "$base/$1" 2>/dev/null
	elif command -v wget >/dev/null 2>&1; then
		wget -qO- "$base/$1" 2>/dev/null
	else
		return 1
	fi
}

drop_rc() {
	[ -f "$zshrc" ] || return 0
	# Every line, and each one exactly: "source .../terat.zsh" is not a substring
	# of "source .../terat-hints.zsh", so the removals are independent and none can
	# leave another behind. terat-correct.zsh is the name the extension had before
	# it was called hints: a machine that installed the previous release still
	# sources it, and upgrading used to leave both files loaded at once, one of
	# them 427 lines of dead code bound to the same keys.
	for _drop in "source $bindir/terat.zsh" "source $bindir/terat-hints.zsh" \
		"source $bindir/terat-correct.zsh"; do
		grep -qF "$_drop" "$zshrc" || continue
		grep -vF "$_drop" "$zshrc" >"$zshrc.terat.tmp" || :
		# Write through the target: mv would replace a symlinked .zshrc with a
		# regular file and lose its mode.
		cat "$zshrc.terat.tmp" >"$zshrc" 2>/dev/null || :
		rm -f "$zshrc.terat.tmp"
	done
}

ghostty_conf=${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config
rex_conf=${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua
# Where terat keeps its own state. `terat set` writes the settings file, and
# every run records the conversation in $state_dir/thread.<pid>. Uninstall used
# to leave both behind: a user who removed terat found 300 of their own
# conversations still on disk, and a settings file with their endpoint in it.
# The names match the runtime exactly (terat:3 and terat:22) so an override in
# the environment takes the cleanup to the same place it sent the writes.
cfg_dir=${XDG_CONFIG_HOME:-$HOME/.config}/terat
state_dir=${TERAT_STATE:-${HOME:-.}/.terat}
cfg_file=${TERAT_CONFIG:-$cfg_dir/settings}
ghostty_key='keybind = ctrl+shift+i=text:\x1b[105;6u'
skill_manifest=${TERAT_SKILL_MANIFEST:-${XDG_STATE_HOME:-${HOME:-.}/.local/state}/terat/skills-installed}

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
	# Match the meaning, not one exact sentence. The wording of the comment has
	# changed over time and users edit it, so deleting only the current text left
	# orphaned comments behind explaining a keybind that no longer existed.
	grep -vF "$ghostty_key" "$ghostty_conf" |
		grep -viE '^[[:space:]]*#.*ctrl\+shift\+i' |
		grep -viE '^[[:space:]]*#.*ctrl\+i is the tab byte' >"$ghostty_conf.terat.tmp" || :
	cat "$ghostty_conf.terat.tmp" >"$ghostty_conf" 2>/dev/null || :
	rm -f "$ghostty_conf.terat.tmp"
	# The block was appended with a leading blank line, so removing it leaves one
	# (or more) behind at the end of the file.
	while [ -s "$ghostty_conf" ] && [ -z "$(tail -n 1 "$ghostty_conf")" ]; do
		sed -e '$d' "$ghostty_conf" >"$ghostty_conf.terat.tmp" || break
		cat "$ghostty_conf.terat.tmp" >"$ghostty_conf" 2>/dev/null || break
		rm -f "$ghostty_conf.terat.tmp"
	done
	rm -f "$ghostty_conf.terat.tmp"
}

# A dofile() on a path that does not exist is fatal in Rex, and it is fatal
# loudly: the whole init.lua stops where it failed, so every action defined
# AFTER that line disappears and the resume rules are disarmed. Removing
# terat.lua while leaving the line behind therefore does not degrade Rex, it
# breaks it -- the user loses their own bindings and gets an error they never
# asked for. Comment the line out (not delete: the intent was theirs) but only
# when the file it names is actually gone, so a dofile pointing at a checkout
# that still exists is left alone.
drop_rex() {
	[ -f "$rex_conf" ] || return 0
	grep -q 'terat\.lua' "$rex_conf" || return 0
	_terat_changed=
	: >"$rex_conf.terat.tmp"
	while IFS= read -r _line || [ -n "$_line" ]; do
		case $_line in
		# A line that is already commented out is left exactly as it is. Without
		# this, install/uninstall cycles stacked a new `-- ` on every pass
		# (`-- -- -- dofile(...)`): the guard above only asked whether the path
		# still existed, and a commented line named the same path. Nothing broke,
		# but the file grew something that looks like damage.
		[[:space:]]--*dofile*terat\.lua* | --*dofile*terat\.lua*)
			printf '%s\n' "$_line" >>"$rex_conf.terat.tmp" ;;
		*dofile*terat\.lua*)
			# Pull the path out of the arguments between dofile( and the last ).
			_res=${_line#*dofile(}
			_res=${_res%)*}
			# Only the two shapes the README and this installer print:
			#   os.getenv("HOME") .. "/.local/bin/terat.lua"
			#   "/absolute/path/terat.lua"
			case $_res in
			*'os.getenv("HOME")'*)
				_res=${_res##*..}
				_res=${_res#*\"}
				_res=${_res%\"*}
				_res=$HOME$_res
				;;
			*)
				_res=${_res#*\"}
				_res=${_res%\"*}
				;;
			esac
			if [ -e "$_res" ]; then
				printf '%s\n' "$_line" >>"$rex_conf.terat.tmp"
			else
				printf -- '-- %s\n' "$_line" >>"$rex_conf.terat.tmp"
				_terat_changed=1
			fi
			;;
		*) printf '%s\n' "$_line" >>"$rex_conf.terat.tmp" ;;
		esac
	done <"$rex_conf"
	if [ -n "$_terat_changed" ]; then
		cat "$rex_conf.terat.tmp" >"$rex_conf" 2>/dev/null || :
		rm -f "$rex_conf.terat.tmp"
		say "commented out the Rex dofile: its terat.lua is gone, and a dofile on a missing path stops all of Rex"
	else
		rm -f "$rex_conf.terat.tmp"
	fi
	unset _terat_changed _line _res
}

skill_hash() {
	cksum <"$1" 2>/dev/null | awk '{print $1 ":" $2}'
}
skill_manifest_line() {
	[ -f "$skill_manifest" ] || return 0
	awk -F '\t' -v p="$1" '$1 == p { line = $0 } END { if (line != "") print line }' \
		"$skill_manifest" 2>/dev/null || :
}
skill_manifest_put() {
	# $1 path, $2 installed hash, $3 backup or -, $4 placed (1/0)
	mkdir -p "${skill_manifest%/*}" 2>/dev/null || :
	skill_mtmp=$skill_manifest.tmp.$$
	if [ -f "$skill_manifest" ]; then
		awk -F '\t' -v p="$1" '$1 != p' "$skill_manifest" >"$skill_mtmp" 2>/dev/null || :
	else
		: >"$skill_mtmp"
	fi
	printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >>"$skill_mtmp"
	mv "$skill_mtmp" "$skill_manifest" 2>/dev/null || rm -f "$skill_mtmp" 2>/dev/null
}
uninstall_skills() {
	# Remove only files the installer actually placed and still owns. A
	# modified skill is kept; backups are never deleted.
	[ -f "$skill_manifest" ] || return 0
	while IFS='	' read -r _sk_path _sk_hash _sk_backup _sk_placed || [ -n "${_sk_path:-}" ]; do
		[ -n "${_sk_path:-}" ] || continue
		[ "${_sk_placed:-}" = 1 ] || continue
		if [ ! -e "$_sk_path" ]; then
			:
		elif [ "$(skill_hash "$_sk_path")" = "$_sk_hash" ]; then
			rm -f "$_sk_path" 2>/dev/null
			rmdir "${_sk_path%/*}" 2>/dev/null || :
			say "removed skill $_sk_path"
			if [ -n "${_sk_backup:-}" ] && [ "$_sk_backup" != '-' ] &&
				[ -e "$_sk_backup" ]; then
				say "kept backup $_sk_backup"
			fi
		else
			say "kept modified skill $_sk_path"
		fi
	done <"$skill_manifest"
	rm -f "$skill_manifest" 2>/dev/null
	return 0
}
install_skills() {
	[ -s "$tmp/skills/terat/SKILL.md" ] || {
		say "terat skill is not in this release; skipping it"
		return 0
	}
	_sk_src_hash=$(skill_hash "$tmp/skills/terat/SKILL.md")
	skill_targets=''
	if [ -n "${TERAT_SKILL_DIR:-}" ]; then
		_old_ifs=$IFS
		IFS=:
		for _sk_root in $TERAT_SKILL_DIR; do
			IFS=$_old_ifs
			[ -n "$_sk_root" ] || continue
			case $_sk_root in
			/*) ;;
			*) _sk_root=$(pwd)/$_sk_root ;;
			esac
			skill_targets="$skill_targets$_sk_root
"
			IFS=:
		done
		IFS=$_old_ifs
	else
		# Known user-skill roots. DSH on macOS uses Application Support; the
		# XDG forms cover other installs. pi/claude/codex are installed only
		# when their own config directory exists.
		for _sk_root in \
			"$HOME/Library/Application Support/gnts.dev/harness/skills" \
			"$HOME/.config/gnts.dev/harness/skills" \
			"$HOME/.local/share/gnts.dev/harness/skills"; do
			case $_sk_root in
			*Application\ Support*) _sk_base=${_sk_root%/skills} ;;
			*) _sk_base=${_sk_root%/skills} ;;
			esac
			if [ -d "$_sk_root" ] || [ -d "$_sk_base" ]; then
				skill_targets="$skill_targets$_sk_root
"
			fi
		done
		for _sk_root in "$HOME/.pi/agent/skills" "$HOME/.claude/skills" "$HOME/.codex/skills"; do
			_sk_base=${_sk_root%/skills}
			if [ -d "$_sk_root" ] || [ -d "$_sk_base" ]; then
				skill_targets="$skill_targets$_sk_root
"
			fi
		done
		if [ -z "$skill_targets" ]; then
			skill_targets="${XDG_DATA_HOME:-$HOME/.local/share}/terat/skills
"
		fi
	fi
	_installed_any=0
	while IFS= read -r _sk_root; do
		[ -n "$_sk_root" ] || continue
		_sk_target_dir=$_sk_root/terat
		_sk_target=$_sk_target_dir/SKILL.md
		if [ ! -d "$_sk_target_dir" ]; then
			mkdir -p "$_sk_target_dir" 2>/dev/null || {
				say "could not create skill directory $_sk_target_dir"
				continue
			}
		fi
		_sk_old=$(skill_manifest_line "$_sk_target")
		_sk_old_hash=$(printf '%s' "$_sk_old" | awk -F '\t' '{print $2}')
		_sk_old_backup=$(printf '%s' "$_sk_old" | awk -F '\t' '{print $3}')
		if [ -f "$_sk_target" ]; then
			_sk_cur=$(skill_hash "$_sk_target")
			if [ "$_sk_cur" = "$_sk_src_hash" ]; then
				if [ -n "$_sk_old_hash" ]; then
					[ -n "$_sk_old_backup" ] || _sk_old_backup=-
					skill_manifest_put "$_sk_target" "$_sk_cur" "$_sk_old_backup" 1
				else
					say "terat skill already present at $_sk_target"
				fi
				_installed_any=1
				continue
			fi
			if [ -n "$_sk_old_hash" ] && [ "$_sk_cur" = "$_sk_old_hash" ]; then
				_sk_backup=${_sk_old_backup:--}
			else
				_sk_backup="$_sk_target.terat-backup"
				if [ -e "$_sk_backup" ]; then
					_sk_backup="$_sk_target.terat-backup.$(date +%Y%m%d%H%M%S)"
				fi
				_sk_n=1
				while [ -e "$_sk_backup" ]; do
					_sk_backup="$_sk_target.terat-backup.$(date +%Y%m%d%H%M%S).$_sk_n"
					_sk_n=$((_sk_n + 1))
				done
				cp -p "$_sk_target" "$_sk_backup" 2>/dev/null || {
					say "could not back up $_sk_target; skill not replaced"
					continue
				}
				say "backed up existing skill to $_sk_backup"
			fi
		else
			_sk_backup='-'
		fi
		cp "$tmp/skills/terat/SKILL.md" "$_sk_target" 2>/dev/null || {
			say "could not install skill to $_sk_target"
			continue
		}
		chmod 644 "$_sk_target" 2>/dev/null || :
		skill_manifest_put "$_sk_target" "$(skill_hash "$_sk_target")" "$_sk_backup" 1
		say "installed terat skill to $_sk_target"
		_installed_any=1
	done <<EOF
$skill_targets
EOF
	if [ "$_installed_any" = 0 ]; then
		say "no terat skill was installed; set TERAT_SKILL_DIR to a skills root"
	fi
}

purge=0
for arg in "${1:-}" "${2:-}" "${3:-}" "${0:-}"; do
	[ "$arg" = "--purge" ] && purge=1
done
for arg in "${1:-}" "${0:-}"; do
	if [ "$arg" = "--uninstall" ]; then
		drop_rc
		drop_keybind
		rm -f "$bindir/terat" "$bindir/terat.zsh" "$bindir/terat.lua" \
			"$bindir/terat-trace.awk" "$bindir/terat-trace.js" \
			"$bindir/terat-hints.zsh" "$bindir/terat-correct.zsh"
		drop_rex
		uninstall_skills
		# The conversations and the settings are the user's, not the program's.
		# Uninstall keeps both by default and says where they are; --purge is the
		# explicit request to delete them. Neither path ever rm -rf's a parent: an
		# override like TERAT_CONFIG=/tmp/settings used to take /tmp with it.
		threads=0
		if [ -d "$state_dir" ]; then
			for f in "$state_dir"/thread.*; do
				[ -f "$f" ] && threads=$((threads + 1))
			done
		fi
		if [ "$purge" = 1 ]; then
			rm -f "$cfg_file" 2>/dev/null
			rmdir "${cfg_file%/*}" 2>/dev/null
			if [ "$threads" -gt 0 ]; then
				rm -f "$state_dir"/thread.* 2>/dev/null
				rmdir "$state_dir" 2>/dev/null
				say "removed $threads saved conversation(s) from $state_dir"
			fi
			[ -e "$cfg_file" ] || say "removed the settings file $cfg_file"
		else
			[ -e "$cfg_file" ] && say "kept the settings file $cfg_file"
			[ "$threads" -gt 0 ] &&
				say "kept $threads saved conversation(s) in $state_dir"
			if [ -e "$cfg_file" ] || [ "$threads" -gt 0 ]; then
				say "to remove them too: terat uninstall --purge"
			fi
		fi
		say "removed terat from $bindir"
		exit 0
	fi
done

tmp=$(mktemp -d 2>/dev/null || mktemp -d -t terat)
trap 'spin_stop; rm -rf "$tmp"' EXIT
trap 'spin_stop; rm -rf "$tmp"; exit 130' INT TERM

spin_start 'downloading terat'
get terat >"$tmp/terat" || exit 1
spin_start 'downloading terat.zsh'
get terat.zsh >"$tmp/terat.zsh" || exit 1
spin_start 'downloading terat.lua'
get terat.lua >"$tmp/terat.lua" || exit 1
spin_start 'downloading tracers'
# Optional: `get` would exit the installer on a 404 inside the function, and
# `|| :` cannot catch an `exit`. try_get is the non-fatal fetch.
try_get terat-trace.awk >"$tmp/terat-trace.awk" 2>/dev/null || :
try_get terat-trace.js >"$tmp/terat-trace.js" 2>/dev/null || :
spin_stop

# The terat hints extension ships by default: after a failed command it
# leaves a one-Tab hint on the prompt line, which is the part of terat people
# ask about before they have seen it work. TERAT_NO_HINTS=1 leaves it out for
# anyone who does not want another line in their .zshrc.
want_hints=1
[ -n "${TERAT_NO_HINTS:-}" ] && want_hints=''
if [ -n "$want_hints" ]; then
	spin_start 'downloading terat hints'
	try_get extras/terat-hints.zsh >"$tmp/terat-hints.zsh" 2>/dev/null || want_hints=''
	if [ -n "$want_hints" ]; then
		# A truncated or error page must not be installed and then sourced.
		grep -q '_terat_hint_precmd' "$tmp/terat-hints.zsh" 2>/dev/null || want_hints=''
	fi
	spin_stop
	# Say so rather than skipping in silence: this is on by default, so a
	# release without it should not look like a normal install.
	[ -n "$want_hints" ] || say "terat hints are not in this release; skipping them"
fi

spin_start 'downloading terat skill'
mkdir -p "$tmp/skills/terat" 2>/dev/null || :
try_get skills/terat/SKILL.md >"$tmp/skills/terat/SKILL.md" 2>/dev/null || :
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
if [ -s "$tmp/terat-trace.js" ] && grep -qE 'TERAT_TRACE_ID|traceparent' "$tmp/terat-trace.js"; then
	chmod 644 "$tmp/terat-trace.js"
	mv "$tmp/terat-trace.js" "$bindir/terat-trace.js"
fi
if [ -n "$want_hints" ] && [ -s "$tmp/terat-hints.zsh" ]; then
	chmod 644 "$tmp/terat-hints.zsh"
	mv "$tmp/terat-hints.zsh" "$bindir/terat-hints.zsh"
fi
spin_stop
install_skills
# The extension was called terat-correct.zsh before it was called hints. An
# upgrade left that file in place, sourced by a .zshrc line this installer used
# to ignore, so two copies loaded every prompt. Removing it is the other half of
# the rename; the .zshrc line is dropped further down.
#
# After spin_stop, not before: saying it while the spinner is still drawing glued
# the message onto the frame, so the drawn line was 95 columns in a 30 column
# pane and wrapped. The suite caught it in a narrow pty.
if [ -f "$bindir/terat-correct.zsh" ]; then
	rm -f "$bindir/terat-correct.zsh"
	say "removed $bindir/terat-correct.zsh, the old name for the hints extension"
fi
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
	# Loaded after terat.zsh, and therefore after any autosuggestions line that
	# was already in the file. That order is required: the extension paints its
	# hint over the same prompt region, so loading it first lets
	# zsh-autosuggestions paint over it and the hint never appears.
	# An upgrade from the release that called it terat-correct.zsh leaves that
	# line behind, and it would load a second copy of the extension. The file is
	# gone by now, so the line is dead either way: take it out here.
	if [ -f "$zshrc" ] && grep -qF "source $bindir/terat-correct.zsh" "$zshrc"; then
		grep -vF "source $bindir/terat-correct.zsh" "$zshrc" >"$zshrc.terat.tmp" || :
		cat "$zshrc.terat.tmp" >"$zshrc" 2>/dev/null || :
		rm -f "$zshrc.terat.tmp"
		say "removed the old terat-correct.zsh line from $zshrc"
	fi
	if [ -s "$bindir/terat-hints.zsh" ]; then
		if [ -f "$zshrc" ] && grep -qF "source $bindir/terat-hints.zsh" "$zshrc"; then
			:
		else
			printf 'source %s\n' "$bindir/terat-hints.zsh" >>"$zshrc"
			say "terat hints added to $zshrc"
		fi
	fi
else
	say "zsh is not installed: terat works, but ask mode needs it"
fi

add_keybind

rat
"$bindir/terat" --version

# This installer runs as a child of the shell that started it, so it cannot
# bind a key in that shell: sourcing terat.zsh in a child leaves the parent's
# keymap untouched (measured -- `bindkey @` stays `self-insert` afterwards).
# Typing @ there lands on the shell as a command called "@" and looks like a
# broken install, so say the one thing that fixes it and nothing else.
#
# Measured, because it decides what can be promised: a child cannot replace its
# parent. `sh -c 'exec zsh'` starts a shell inside a shell and drops back to the
# old one. `install.sh && exec zsh` does replace it, because the && runs in the
# parent -- ZSH_SUBSHELL=0 afterwards. That is why the restart lives in the
# install command in the README and not in here.
if [ -n "$at_added" ]; then
	say ""
	say "ask mode is live in your NEXT shell, not this one: run  exec zsh"
fi

# Look for agents the way terat does, not the way this shell happens to see them.
# terat prepends $HOME/.local/bin, /opt/homebrew/bin and /usr/local/bin to its own
# PATH before resolving an agent (terat:851). This check used the raw PATH, so a
# curl | sh run -- which often inherits a bare PATH with none of those -- reported
# "no agent found" on a machine that had all six installed. The installer then
# contradicted itself by printing "terat 1.0.0" two lines earlier.
#
# The widened PATH is deliberately restored afterwards: the "is $bindir on PATH"
# note below must describe the shell the user will get, not this search. Leaving
# it in place made the installer go silent about a bindir it had just added
# itself, which is the opposite of the note's purpose.
_terat_path=$PATH
for _p in "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
	case ":$PATH:" in
	*":$_p:"*) ;;
	*) [ -d "$_p" ] && PATH=$PATH:$_p ;;
	esac
done
found=''
for a in pi claude codex opencode grok zerostack dsh fast-acp; do
	command -v "$a" >/dev/null 2>&1 && found="$found $a"
done
PATH=$_terat_path
export PATH
unset _p _terat_path
if [ -n "$found" ]; then
	say "agents:$found  (one key, eight agents: terat set key)"
	case " $found " in
	*' pi '*) ;;
	*) say "pi is the default and is not installed: use terat claude 'q', or pick one with terat set agent" ;;
	esac
else
	say "no agent found: install one of pi claude codex opencode grok zerostack dsh fast-acp; terat has no key of its own"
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
	case $bindir in
	"$HOME"/*) say "not on PATH; add it:  echo 'export PATH=\"\$HOME/${bindir#"$HOME"/}:\$PATH\"' >> ~/.zshrc" ;;
	*) say "not on PATH; add it:  echo 'export PATH=\"$bindir:\$PATH\"' >> ~/.zshrc" ;;
	esac
fi
_other_terat=$(command -v terat 2>/dev/null || :)
if [ -n "$_other_terat" ] && [ "$_other_terat" != "$bindir/terat" ]; then
	say "note: another terat is on PATH at $_other_terat; plain terat may still run that copy"
	say "note: run $_other_terat from that path (with sudo if it is root-owned) to update it, or put $bindir first on PATH"
fi

if [ -d "${XDG_CONFIG_HOME:-$HOME/.config}/rex" ]; then
	say "Rex: for Cmd+Shift+I there, add to its init.lua: dofile(\"$bindir/terat.lua\")"
fi
