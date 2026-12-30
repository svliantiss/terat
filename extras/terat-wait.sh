#!/bin/sh
# Reference command for waiting on a terat ACP task from its task record.
# Cancellation itself is an ACP session/cancel notification on the connection
# that owns the turn; this script is for callers that already know the task id.
#
# usage: terat-wait.sh [--state-dir DIR] [--interval SEC] [--timeout SEC] TASK_ID
set -eu

state_dir=${TERAT_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/terat}
interval=1 timeout=0
while [ $# -gt 0 ]; do
	case $1 in
	--state-dir) [ $# -ge 2 ] || { printf 'terat-wait: --state-dir needs a value\n' >&2; exit 2; }; state_dir=$2; shift 2 ;;
	--interval) [ $# -ge 2 ] || { printf 'terat-wait: --interval needs a value\n' >&2; exit 2; }; interval=$2; shift 2 ;;
	--timeout) [ $# -ge 2 ] || { printf 'terat-wait: --timeout needs a value\n' >&2; exit 2; }; timeout=$2; shift 2 ;;
	-h | --help) sed -n '2,7p' "$0"; exit 0 ;;
	-*) printf 'terat-wait: unknown option %s\n' "$1" >&2; exit 2 ;;
	*) break ;;
	esac
done
[ $# -eq 1 ] || { printf 'usage: terat-wait.sh [--state-dir DIR] [--interval SEC] [--timeout SEC] TASK_ID\n' >&2; exit 2; }
task_id=$1
case $task_id in '' | *[!A-Za-z0-9_.-]*) printf 'terat-wait: bad task id\n' >&2; exit 2 ;; esac
start=$(date +%s 2>/dev/null || printf 0)
file=''
while :; do
	for candidate in "$state_dir"/sessions/*/tasks/"$task_id"/status; do
		if [ -f "$candidate" ]; then
			file=$candidate
			break
		fi
	done
	[ -n "$file" ] && break
	if [ "$timeout" -gt 0 ] && [ $(( $(date +%s) - start )) -ge "$timeout" ]; then
		printf 'terat-wait: task %s not found after %ss\n' "$task_id" "$timeout" >&2
		exit 1
	fi
	sleep "$interval"
done
dir=${file%/*}
while :; do
	status=$(cat "$file" 2>/dev/null || :)
	case $status in
	completed | failed | cancelled)
		printf 'task_id=%s\nstatus=%s\ntask_dir=%s\n' "$task_id" "$status" "$dir"
		if [ -f "$dir/usage.json" ]; then
			printf 'usage=%s\n' "$dir/usage.json"
		fi
		if [ "$status" = completed ]; then exit 0; fi
		exit 1 ;;
	esac
	if [ "$timeout" -gt 0 ] && [ $(( $(date +%s) - start )) -ge "$timeout" ]; then
		printf 'terat-wait: task %s still %s after %ss\n' "$task_id" "${status:-unknown}" "$timeout" >&2
		exit 1
	fi
	sleep "$interval"
done
