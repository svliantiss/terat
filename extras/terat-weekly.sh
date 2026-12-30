#!/bin/sh
# One scheduled terat worker invocation with a crash-aware lock and dated JSON
# report. It uses the companion `delegate` adapter when available (task id,
# fresh worktree, exact usage); otherwise it falls back to `terat exec --json`.
#
# usage: terat-weekly.sh [--repo DIR] [--agent NAME] [--node NAME]
#        [--task-file FILE] [--report-dir DIR] [--exec] [--] TASK
set -eu

repo=. agent='' node='' task_file='' report_dir='' prompt='' force_exec=0
while [ $# -gt 0 ]; do
	case $1 in
	--repo) [ $# -ge 2 ] || { printf 'terat-weekly: --repo needs a value\n' >&2; exit 2; }; repo=$2; shift 2 ;;
	--agent) [ $# -ge 2 ] || { printf 'terat-weekly: --agent needs a value\n' >&2; exit 2; }; agent=$2; shift 2 ;;
	--node) [ $# -ge 2 ] || { printf 'terat-weekly: --node needs a value\n' >&2; exit 2; }; node=$2; shift 2 ;;
	--task-file) [ $# -ge 2 ] || { printf 'terat-weekly: --task-file needs a value\n' >&2; exit 2; }; task_file=$2; shift 2 ;;
	--report-dir) [ $# -ge 2 ] || { printf 'terat-weekly: --report-dir needs a value\n' >&2; exit 2; }; report_dir=$2; shift 2 ;;
	--exec) force_exec=1; shift ;;
	--) shift; break ;;
	-h | --help) sed -n '2,10p' "$0"; exit 0 ;;
	-*) printf 'terat-weekly: unknown option %s\n' "$1" >&2; exit 2 ;;
	*) break ;;
	esac
done
if [ -n "$task_file" ]; then
	[ -r "$task_file" ] || { printf 'terat-weekly: cannot read task file: %s\n' "$task_file" >&2; exit 2; }
	prompt=$(cat "$task_file")
fi
if [ $# -gt 0 ]; then
	prompt=$*
fi
[ -n "$prompt" ] || { printf 'terat-weekly: task is empty\n' >&2; exit 2; }
[ -d "$repo" ] || { printf 'terat-weekly: no repo directory: %s\n' "$repo" >&2; exit 2; }
repo=$(cd "$repo" && pwd)

report_dir=${report_dir:-${TERAT_WEEKLY_REPORT_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/terat-weekly/reports}}
lock_dir=${TERAT_WEEKLY_LOCK_DIR:-${TMPDIR:-/tmp}}
lock=$lock_dir/terat-weekly.lock
umask 077
mkdir -p "$report_dir"
release_lock() {
	rm -f "$lock/pid" 2>/dev/null || :
	rmdir "$lock" 2>/dev/null || :
}
if mkdir "$lock" 2>/dev/null; then
	printf '%s\n' "$$" >"$lock/pid"
else
	old=$(cat "$lock/pid" 2>/dev/null || :)
	if [ -n "$old" ] && kill -0 "$old" 2>/dev/null; then
		printf 'terat-weekly: already running (pid %s)\n' "$old" >&2
		exit 0
	fi
	# A lock left by a dead process after a crash or reboot is reclaimable.
	release_lock
	mkdir "$lock" 2>/dev/null || { printf 'terat-weekly: another run started\n' >&2; exit 0; }
	printf '%s\n' "$$" >"$lock/pid"
fi
trap 'release_lock' EXIT INT TERM

stamp=$(date -u +%Y%m%dT%H%M%SZ)
report=$report_dir/terat-weekly-"$stamp".json
errfile=$report_dir/terat-weekly-"$stamp".err
delegate_bin=${DELEGATE_BIN:-}
if [ "$force_exec" -eq 0 ] && [ -z "$delegate_bin" ] && command -v delegate >/dev/null 2>&1; then
	delegate_bin=$(command -v delegate)
fi
rc=0
if [ "$force_exec" -eq 0 ] && [ -n "$delegate_bin" ] && [ -x "$delegate_bin" ]; then
	set -- "$delegate_bin" --harness scheduler
	if [ -n "$node" ]; then set -- "$@" --node "$node"; fi
	if [ -n "$agent" ]; then set -- "$@" --agent "$agent"; fi
	set -- "$@" --repo "$repo"
	printf '%s' "$prompt" | "$@" >"$report" 2>"$errfile" || rc=$?
else
	if [ -n "$agent" ]; then
		TERAT_TURN_TIMEOUT=${TERAT_TURN_TIMEOUT:-900} terat exec --json --agent "$agent" -C "$repo" "$prompt" >"$report" 2>"$errfile" || rc=$?
	else
		TERAT_TURN_TIMEOUT=${TERAT_TURN_TIMEOUT:-900} terat exec --json -C "$repo" "$prompt" >"$report" 2>"$errfile" || rc=$?
	fi
fi
cp "$report" "$report_dir/latest.json" 2>/dev/null || :
cp "$errfile" "$report_dir/latest.err" 2>/dev/null || :
printf 'report=%s\nexit_code=%s\n' "$report" "$rc"
exit "$rc"
