#!/bin/sh
# Optional handoff for a reviewed terat worktree: commit explicit files, push
# only when --push is given, and write a portable PR request. It never merges
# or deploys. Terat task mode itself remains worktree-only/read-only by default.
#
# usage: terat-handoff.sh --workspace DIR --base BASE --title TITLE
#        [--branch BRANCH] [--files "FILE ..."] [--message MESSAGE]
#        [--version VERSION] [--body TEXT] [--request-file PATH]
#        [--push] [--dry-run]
set -eu

workspace='' base='' title='' branch='' files='' message='' version='' body='' request_file=''
push=0 dry=0
while [ $# -gt 0 ]; do
	case $1 in
	--workspace) [ $# -ge 2 ] || { printf 'terat-handoff: --workspace needs a value\n' >&2; exit 2; }; workspace=$2; shift 2 ;;
	--base) [ $# -ge 2 ] || { printf 'terat-handoff: --base needs a value\n' >&2; exit 2; }; base=$2; shift 2 ;;
	--title) [ $# -ge 2 ] || { printf 'terat-handoff: --title needs a value\n' >&2; exit 2; }; title=$2; shift 2 ;;
	--branch) [ $# -ge 2 ] || { printf 'terat-handoff: --branch needs a value\n' >&2; exit 2; }; branch=$2; shift 2 ;;
	--files) [ $# -ge 2 ] || { printf 'terat-handoff: --files needs a value\n' >&2; exit 2; }; files=$2; shift 2 ;;
	--message) [ $# -ge 2 ] || { printf 'terat-handoff: --message needs a value\n' >&2; exit 2; }; message=$2; shift 2 ;;
	--version) [ $# -ge 2 ] || { printf 'terat-handoff: --version needs a value\n' >&2; exit 2; }; version=$2; shift 2 ;;
	--body) [ $# -ge 2 ] || { printf 'terat-handoff: --body needs a value\n' >&2; exit 2; }; body=$2; shift 2 ;;
	--request-file) [ $# -ge 2 ] || { printf 'terat-handoff: --request-file needs a value\n' >&2; exit 2; }; request_file=$2; shift 2 ;;
	--push) push=1; shift ;;
	--dry-run) dry=1; shift ;;
	-h | --help) sed -n '2,10p' "$0"; exit 0 ;;
	*) printf 'terat-handoff: unknown option %s\n' "$1" >&2; exit 2 ;;
	esac
done
[ -n "$workspace" ] || { printf 'terat-handoff: --workspace is required\n' >&2; exit 2; }
[ -d "$workspace" ] || { printf 'terat-handoff: no workspace: %s\n' "$workspace" >&2; exit 2; }
git -C "$workspace" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
	{ printf 'terat-handoff: not a git worktree: %s\n' "$workspace" >&2; exit 2; }
[ -n "$base" ] || { printf 'terat-handoff: --base is required\n' >&2; exit 2; }
[ -n "$title" ] || { printf 'terat-handoff: --title is required\n' >&2; exit 2; }
current=$(git -C "$workspace" rev-parse --abbrev-ref HEAD)
[ -n "$branch" ] || branch=$current
[ "$branch" = "$current" ] || { printf 'terat-handoff: workspace is on %s, not %s\n' "$current" "$branch" >&2; exit 2; }
case $branch in main | master | staging | "") printf 'terat-handoff: refusing to commit/push branch %s\n' "$branch" >&2; exit 2 ;; esac
if [ "$dry" -eq 1 ]; then
	printf 'dry-run: workspace=%s branch=%s base=%s\n' "$workspace" "$branch" "$base"
	exit 0
fi
if [ -n "$files" ]; then
	# Files are a space-separated list of paths relative to the worktree.
	# shellcheck disable=SC2086
	set -- $files
	git -C "$workspace" add -- "$@"
	[ -n "$message" ] || { printf 'terat-handoff: --message is required with --files\n' >&2; exit 2; }
	if git -C "$workspace" diff --cached --quiet; then
		printf 'terat-handoff: no staged changes in %s\n' "$workspace" >&2
		exit 2
	fi
	author_name=${TERAT_GIT_AUTHOR_NAME:-terat worker}
	author_email=${TERAT_GIT_AUTHOR_EMAIL:-worker@terat.invalid}
	git -C "$workspace" -c user.name="$author_name" -c user.email="$author_email" \
		commit -m "$message" >/dev/null
	printf 'commit=%s\n' "$(git -C "$workspace" rev-parse --short HEAD)"
fi
if [ "$push" -eq 1 ]; then
	git -C "$workspace" push -u origin "$branch" >/dev/null
	printf 'pushed=%s\n' "$branch"
fi
request_file=${request_file:-${XDG_STATE_HOME:-$HOME/.local/state}/terat/pr-request.json}
mkdir -p "$(dirname "$request_file")"
umask 077
awk 'function e(s,t){t=s; gsub(/\\/,"\\\\",t); gsub(/"/,"\\\"",t); gsub(/\n/,"\\n",t); gsub(/\r/,"\\r",t); gsub(/\t/,"\\t",t); return t}
BEGIN {
	commit = ARGV[1]; task = ARGV[2]
	printf "{"
	if (commit != "") printf "\"commit\":\"%s\",", e(commit)
	printf "\"branch\":\"%s\",\"base\":\"%s\",\"version\":\"%s\",\"title\":\"%s\",\"body\":\"%s\",\"task_id\":\"%s\"}\n", e(ARGV[3]), e(ARGV[4]), e(ARGV[5]), e(ARGV[6]), e(ARGV[7]), e(task)
}' "$(git -C "$workspace" rev-parse --short HEAD 2>/dev/null || :)" \
	"${TERAT_TASK_ID:-}" "$branch" "$base" "$version" "$title" "$body" \
	>"$request_file"
printf 'pr_request=%s\nbranch=%s\n' "$request_file" "$branch"
