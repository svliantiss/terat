#!/bin/sh
# What does an agent cost inside terat?
#
# terat's own overhead is small and fixed (about 78ms, 22 process spawns). The
# thing that varies between agents is the agent: a Rust binary that boots in
# milliseconds against a node one that takes hundreds. This measures the whole
# turn, so the comparison includes both.
#
#   test/bench-agents.sh zerostack pi claude
#   TERAT_BENCH_RUNS=9 test/bench-agents.sh zerostack
#
# It reads the endpoint the same way terat does (TERAT_URL/TERAT_KEY/TERAT_MODEL,
# then ~/.config/terat/settings). To remove the model from the measurement, point
# it at a local server that answers instantly: then the number is terat plus the
# agent, with no network and no bill.
#
#   TERAT_URL=http://127.0.0.1:8931/v1 TERAT_KEY=sk-probe TERAT_MODEL=fake \
#       test/bench-agents.sh zerostack
#
# A median of a few runs is the number to compare. A single run is not, and this
# repo has the scars: timings taken one after another have reported a 2x
# regression that was thermal drift.

set -eu

here=$(cd "${0%/*}/.." && pwd)
terat=$here/terat
runs=${TERAT_BENCH_RUNS:-5}
prompt=${TERAT_BENCH_PROMPT:-reply with the single word ok}

[ -f "$terat" ] || { printf 'bench: no terat at %s\n' "$terat" >&2; exit 1; }
[ "$#" -gt 0 ] || { printf 'usage: %s <agent>...\n' "${0##*/}" >&2; exit 2; }

now_ms() {
	_n=$(date +%s%N 2>/dev/null)
	case $_n in
	'' | *[!0-9]*) _n=$(date +%s) && _n=$((_n * 1000)) ;;
	*) _n=$((_n / 1000000)) ;;
	esac
	printf '%s' "$_n"
}

# Median of a sorted column, plus the minimum: the minimum is the closest the
# machine got to the real cost, the median is what a user actually experiences.
stats() {
	sort -n "$1" | awk '
		NR == 1 { first = $1 }
		{ a[NR] = $1 }
		END { printf "%d %d", a[int((NR + 1) / 2)], first }'
}

# Saved before any `set --` below, which would otherwise rewrite the agent list.
agents_all=$*
tmp=${TMPDIR:-/tmp}/terat-bench.$$
trap 'rm -f "$tmp" "$tmp".v "$tmp".s' EXIT

printf '  %-12s %8s %8s %8s\n' agent median min runs
printf '  %-12s %8s %8s %8s\n' ---------- -------- -------- --------

for agent in "$@"; do
	: >"$tmp"
	i=0
	while [ "$i" -lt "$runs" ]; do
		t0=$(now_ms)
		if ! sh "$terat" "$agent" "$prompt" </dev/null >/dev/null 2>&1; then
			rm -f "$tmp"
			printf '  %-12s %s\n' "$agent" "failed (run it by hand to see why)"
			continue 2
		fi
		t1=$(now_ms)
		printf '%s\n' $((t1 - t0)) >>"$tmp"
		i=$((i + 1))
	done
	set -- $(stats "$tmp")
	printf '  %-12s %6sms %6sms %8s\n' "$agent" "$1" "$2" "$runs"
done

# Cold start, for context: the floor every turn pays before the model is asked
# anything. Compared separately because it does not involve terat.
printf '\n  cold start of the agent binary itself:\n'
for agent in $agents_all; do
	bin=$(command -v "$agent" 2>/dev/null) || continue
	[ -n "$bin" ] || continue
	: >"$tmp"
	i=0
	while [ "$i" -lt "$runs" ]; do
		t0=$(now_ms)
		"$bin" --version >/dev/null 2>&1 || :
		t1=$(now_ms)
		printf '%s\n' $((t1 - t0)) >>"$tmp"
		i=$((i + 1))
	done
	set -- $(stats "$tmp")
	printf '  %-12s %6sms %6sms\n' "$agent" "$1" "$2"
done
