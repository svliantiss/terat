#!/bin/sh
# What does one agent turn cost with and without terat?
#
# For fast-acp, pi and zerostack this runs the agent directly and through terat
# in the same loop, alternating their order to keep drift from picking a winner.
# It uses the same endpoint, prompt, empty working directory and empty terat
# thread for both paths. Through-terat includes terat's generated config and
# context; direct uses an equivalent prebuilt config so the difference is the
# wrapper a user actually pays for.
#
#   test/bench-agents.sh fast-acp pi zerostack
#   TERAT_BENCH_RUNS=9 test/bench-agents.sh fast-acp pi zerostack
#
# It reads the endpoint the same way terat does (TERAT_URL/TERAT_KEY/TERAT_MODEL,
# then ~/.config/terat/settings). Run it against the real configured endpoint for
# what a user waits for, including model time; use enough runs because model
# latency varies. Point it at an instant local endpoint to isolate process and
# wrapper cost; no network and no bill:
#
#   TERAT_URL=http://127.0.0.1:8934/v1 TERAT_KEY=sk-probe TERAT_MODEL=fake \
#       test/bench-agents.sh fast-acp pi zerostack
#
# The fake model in the fast-acp tree (examples/fake_model) answers this in a
# few milliseconds. A real model's seconds dwarf both wrapper and startup; with
# a real endpoint the "share" and medians include that model wait. Each row uses
# its own binary and prebuilt direct config:
#   fast-acp  FAST_ACP_BASE_URL/KEY/MODEL/ALLOW
#   pi        PI_CODING_AGENT_DIR with the same provider/model
#   zerostack ZS_CONFIG_DIR with Exa MCP off, as terat writes it
#
# A median of a few interleaved runs is the number to compare, not one run. This
# repo has the scars: timings taken one after another reported a 2x regression
# that was thermal drift. bash 5's EPOCHREALTIME avoids paying for `date` twice
# per run; on a shell without it the script falls back to date and says so.

set -eu

# Re-exec into a bash that has EPOCHREALTIME when invoked as sh on a machine
# where bash is newer than /bin/sh (macOS). The script stays valid POSIX sh.
if [ -z "${EPOCHREALTIME:-}" ] && command -v bash >/dev/null 2>&1; then
	if bash -c '[ -n "${EPOCHREALTIME:-}" ]' 2>/dev/null; then
		exec bash "$0" "$@"
	fi
fi

here=$(cd "${0%/*}/.." && pwd)
terat=$here/terat
runs=${TERAT_BENCH_RUNS:-5}
prompt=${TERAT_BENCH_PROMPT:-reply with the single word ok}

[ -f "$terat" ] || { printf 'bench: no terat at %s\n' "$terat" >&2; exit 1; }
[ "$#" -gt 0 ] || { printf 'usage: %s <agent>...\n' "${0##*/}" >&2; exit 2; }
case $runs in '' | *[!0-9]* | 0) printf 'bench: TERAT_BENCH_RUNS must be positive\n' >&2; exit 2 ;; esac

agents_all=$*
fast_bin=$(command -v fast-acp 2>/dev/null) || fast_bin=''
pi_bin=$(command -v pi 2>/dev/null) || pi_bin=''
zs_bin=$(command -v zerostack 2>/dev/null) || zs_bin=''

# Read the endpoint once, without printing the key. Environment values win, as
# they do in terat; an empty environment value falls back to the settings file.
url=${TERAT_URL:-}
key=${TERAT_KEY:-}
model=${TERAT_MODEL:-}
cfg=${TERAT_CONFIG:-${XDG_CONFIG_HOME:-${HOME:-.}/.config}/terat/settings}
if [ -f "$cfg" ]; then
	cr=$(printf '\r')
	while IFS= read -r line || [ -n "$line" ]; do
		line=${line%"$cr"}
		case $line in
		url=*) [ -n "$url" ] || url=${line#url=} ;;
		key=*) [ -n "$key" ] || key=${line#key=} ;;
		model=*) [ -n "$model" ] || model=${line#model=} ;;
		esac
	done <"$cfg"
fi
TERAT_URL=$url TERAT_KEY=$key TERAT_MODEL=$model
export TERAT_URL TERAT_KEY TERAT_MODEL

tmp=$(mktemp -d "${TMPDIR:-/tmp}/terat-bench.XXXXXX" 2>/dev/null) || {
	tmp=${TMPDIR:-/tmp}/terat-bench.$$
	(umask 077; mkdir "$tmp") || exit 1
}
trap 'rm -rf "$tmp"' EXIT
umask 077
mkdir -p "$tmp/work" "$tmp/direct/pi" "$tmp/direct/zs"
thread=$tmp/thread
results=$tmp/results
cold=$tmp/cold
: >"$thread"
: >"$results"
: >"$cold"

direct_ok=0
if [ -n "$url" ] && [ -n "$model" ]; then
	direct_ok=1
	# Write the direct configs under umask 077, with values read from the
	# environment by awk so the key never appears in an argv.
	( TERAT_BENCH_URL=$url TERAT_BENCH_KEY=$key TERAT_BENCH_MODEL=$model \
		TERAT_BENCH_DIR=$tmp/direct awk '
		function jstr(s, out, i, c) {
			out = ""
			for (i = 1; i <= length(s); i++) {
				c = substr(s, i, 1)
				if (c == "\\") out = out "\\\\"
				else if (c == "\"") out = out "\\\""
				else if (c == "\t") out = out "\\t"
				else if (c == "\r") out = out "\\r"
				else if (c == "\n") out = out "\\n"
				else out = out c
			}
			return "\"" out "\""
		}
		function tstr(s, out, i, c) {
			out = ""
			for (i = 1; i <= length(s); i++) {
				c = substr(s, i, 1)
				if (c == "\\") out = out "\\\\"
				else if (c == "\"") out = out "\\\""
				else if (c == "\t") out = out "\\t"
				else if (c == "\n") out = out "\\n"
				else out = out c
			}
			return "\"" out "\""
		}
		BEGIN {
			d = ENVIRON["TERAT_BENCH_DIR"]
			u = jstr(ENVIRON["TERAT_BENCH_URL"])
			k = jstr(ENVIRON["TERAT_BENCH_KEY"])
			m = jstr(ENVIRON["TERAT_BENCH_MODEL"])
			printf "{\"providers\":{\"terat\":{\"baseUrl\":%s,\"api\":\"openai-completions\",\"apiKey\":%s,\"models\":[{\"id\":%s,\"input\":[\"text\",\"image\"]}]}}}\n", u, k, m > (d "/pi/models.json")
			printf "{\"defaultProvider\":\"terat\",\"defaultModel\":%s}\n", m > (d "/pi/settings.json")
			printf "provider = \"terat\"\nmodel = %s\nenable-exa-mcp = false\n\n[custom_providers.terat]\nprovider_type = \"openai\"\napi_style = \"completions\"\nbase_url = %s\napi_key_env = \"TERAT_KEY\"\n", tstr(ENVIRON["TERAT_BENCH_MODEL"]), tstr(ENVIRON["TERAT_BENCH_URL"]) > (d "/zs/config.toml")
		}
	' ) || { printf 'bench: could not write the direct agent configs\n' >&2; exit 1; }
else
	printf 'bench: no endpoint URL/model in TERAT_URL/KEY/MODEL or %s; direct rows will be skipped\n' "$cfg" >&2
fi

if [ -n "${EPOCHREALTIME:-}" ]; then
	now_us_set() {
		case $EPOCHREALTIME in
		*.*) _s=${EPOCHREALTIME%.*}; _f=${EPOCHREALTIME#*.} ;;
		*) _s=$EPOCHREALTIME; _f=0 ;;
		esac
		while [ "${#_f}" -lt 6 ]; do _f=${_f}0; done
		now_us=$((_s * 1000000 + 1$_f - 1000000))
	}
else
	now_us_set() {
		_n=$(date +%s%N 2>/dev/null)
		case $_n in
		'' | *[!0-9]*) _n=$(date +%s); now_us=$((_n * 1000000)) ;;
		*) now_us=$((_n / 1000)) ;;
		esac
	}
	printf 'bench: no EPOCHREALTIME; timing includes two date spawns per run\n' >&2
fi

run_direct() {
	case $1 in
	fast-acp) ;;
	pi) ;;
	zerostack) ;;
	*) return 2 ;;
	esac
	case $1 in
	fast-acp) [ -n "$fast_bin" ] || return 1 ;;
	pi) [ -n "$pi_bin" ] || return 1 ;;
	zerostack) [ -n "$zs_bin" ] || return 1 ;;
	esac
	now_us_set
	t0=$now_us
	case $1 in
	fast-acp)
		FAST_ACP_BASE_URL=$url FAST_ACP_API_KEY=$key FAST_ACP_MODEL=$model FAST_ACP_ALLOW=1 \
			"$fast_bin" -p "$prompt" </dev/null >/dev/null 2>&1 ;;
	pi)
		PI_CODING_AGENT_DIR=$tmp/direct/pi "$pi_bin" -p --mode json --model "$model" -- "$prompt" \
			</dev/null >/dev/null 2>&1 ;;
	zerostack)
		ZS_CONFIG_DIR=$tmp/direct/zs TERAT_KEY=$key "$zs_bin" -p "$prompt" \
			</dev/null >/dev/null 2>&1 ;;
	esac
	_rc=$?
	now_us_set
	us=$((now_us - t0))
	[ "$_rc" -eq 0 ]
}

run_terat() {
	: >"$thread"
	now_us_set
	t0=$now_us
	TERAT_THREAD=$thread TERAT_TRACE=off TERAT_ENV_FILE=0 \
		sh "$terat" "$1" "$prompt" </dev/null >/dev/null 2>&1
	_rc=$?
	now_us_set
	us=$((now_us - t0))
	[ "$_rc" -eq 0 ]
}

record() {
	printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$us" >>"$results"
}

cd "$tmp/work"

# Warm both paths once so the first timed run is not paying page-cache or
# endpoint-startup cost. A failure stops here instead of silently dropping a row.
for agent in "$@"; do
	if ! run_terat "$agent"; then
		printf 'bench: %s through terat failed (run it by hand to see why)\n' "$agent" >&2
		exit 1
	fi
	case $agent in
	fast-acp | pi | zerostack)
		if [ "$direct_ok" = 1 ]; then
			if ! run_direct "$agent"; then
				printf 'bench: %s directly failed (run it by hand to see why)\n' "$agent" >&2
				exit 1
			fi
		fi ;;
	esac
done

i=0
while [ "$i" -lt "$runs" ]; do
	for agent in "$@"; do
		if [ $((i % 2)) -eq 0 ]; then
			case $agent in
			fast-acp | pi | zerostack)
				if [ "$direct_ok" = 1 ]; then
					if ! run_direct "$agent"; then
						printf 'bench: %s directly failed mid-run\n' "$agent" >&2
						exit 1
					fi
					record "$agent" direct "$i"
				fi ;;
			esac
			if ! run_terat "$agent"; then
				printf 'bench: %s through terat failed mid-run\n' "$agent" >&2
				exit 1
			fi
			record "$agent" terat "$i"
		else
			if ! run_terat "$agent"; then
				printf 'bench: %s through terat failed mid-run\n' "$agent" >&2
				exit 1
			fi
			record "$agent" terat "$i"
			case $agent in
			fast-acp | pi | zerostack)
				if [ "$direct_ok" = 1 ]; then
					if ! run_direct "$agent"; then
						printf 'bench: %s directly failed mid-run\n' "$agent" >&2
						exit 1
					fi
					record "$agent" direct "$i"
				fi ;;
			esac
		fi
	done
	i=$((i + 1))
done

printf '  %d interleaved runs per path; empty thread and working directory; endpoint as configured.\n' "$runs"
printf '  %-12s %10s %10s %10s %10s %9s %7s\n' agent direct-ms direct-min terat-ms terat-min added share
printf '  %-12s %10s %10s %10s %10s %9s %7s\n' ---------- ---------- ---------- ---------- ---------- ---------- -------
awk -F '\t' -v order="$agents_all" -v runs="$runs" '
	function sort(a, n, i, j, t) {
		for (i = 1; i <= n; i++)
			for (j = i + 1; j <= n; j++)
				if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
	}
	{ k = $1 SUBSEP $2; a[k, ++n[k]] = $4; if ($2 == "direct") rd[$1, $3] = $4; else rt[$1, $3] = $4 }
	END {
		m = split(order, list, " ")
		for (i = 1; i <= m; i++) {
			agent = list[i]
			kd = agent SUBSEP "direct"; kt = agent SUBSEP "terat"
			nd = n[kd] + 0; nt = n[kt] + 0
			dm = "-"; dmin = "-"; tm = "-"; tmin = "-"; add = "-"; share = "-"
			if (nd > 0) {
				for (j = 1; j <= nd; j++) d[j] = a[kd, j]
				sort(d, nd); dm = sprintf("%.2f", d[int((nd + 1) / 2)] / 1000); dmin = sprintf("%.2f", d[1] / 1000)
			}
			if (nt > 0) {
				for (j = 1; j <= nt; j++) t[j] = a[kt, j]
				sort(t, nt); tm = sprintf("%.2f", t[int((nt + 1) / 2)] / 1000); tmin = sprintf("%.2f", t[1] / 1000)
			}
			if (nd > 0 && nt > 0) {
				# Pair each round so drift and model-latency spikes mostly cancel.
				np = 0
				for (r = 1; r <= runs; r++) {
					if (((agent SUBSEP r) in rd) && ((agent SUBSEP r) in rt))
						diff[++np] = rt[agent, r] - rd[agent, r]
				}
				if (np > 0) {
					sort(diff, np)
					delta = diff[int((np + 1) / 2)] / 1000
					add = sprintf("%+.2f", delta)
					if (t[int((nt + 1) / 2)] > 0) share = sprintf("%.0f%%", 100 * delta / (t[int((nt + 1) / 2)] / 1000))
				}
			}
			printf "  %-12s %10s %10s %10s %10s %9s %7s\n", agent, dm, dmin, tm, tmin, add, share
		}
	}' "$results"
printf '\n  added = median of per-round (through-terat - direct); share = added / terat median.\n'
printf '  Model/network wait is included for both paths and varies between requests: with\n'
printf '  a real endpoint compare medians over enough runs and read the min as the least\n'
printf '  noisy sample. With an instant fake endpoint the columns isolate fixed overhead.\n'

# Cold start, for context: the floor every turn pays before the model is asked
# anything. Compared separately because it does not involve terat.
printf '\n  cold start of the agent binary itself (--version):\n'
for agent in "$@"; do
	bin=$(command -v "$agent" 2>/dev/null) || continue
	[ -n "$bin" ] || continue
	i=0
	while [ "$i" -lt "$runs" ]; do
		now_us_set
		t0=$now_us
		"$bin" --version </dev/null >/dev/null 2>&1 || :
		now_us_set
		printf '%s\t%s\n' "$agent" $((now_us - t0)) >>"$cold"
		i=$((i + 1))
	done
done
if [ -s "$cold" ]; then
	awk -F '\t' -v order="$agents_all" '
		function sort(a, n, i, j, t) {
			for (i = 1; i <= n; i++)
				for (j = i + 1; j <= n; j++)
					if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
		}
		{ k = $1; a[k, ++n[k]] = $2 }
		END {
			printf "  %-12s %9s %9s\n", "agent", "cold-ms", "cold-min"
			m = split(order, list, " ")
			for (i = 1; i <= m; i++) {
				agent = list[i]; cnt = n[agent] + 0
				if (cnt == 0) continue
				for (j = 1; j <= cnt; j++) v[j] = a[agent, j]
				sort(v, cnt)
				printf "  %-12s %9.2f %9.2f\n", agent, v[int((cnt + 1) / 2)] / 1000, v[1] / 1000
			}
		}' "$cold"
fi
