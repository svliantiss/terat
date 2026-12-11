# A tunnel extension: `terat tunnel`

The idea: a command set terat can inject so that one short command turns a local
port into a public HTTPS URL you can open on a phone, paste into a flow, or hand
to a webhook. Free, no account, and gone when you are done.

The answer is **yes, and it is almost entirely someone else's program**. That is
the point. There is no tunnel code to write, only a wrapper that is careful about
the four things that actually go wrong.

## What already works, measured

`cloudflared` is at `/opt/homebrew/bin/cloudflared` on this machine. Its "quick
tunnel" mode needs no account, no certificate, no login, and no
`~/.cloudflared` directory at all. Measured, from an empty `HOME`:

```sh
HOME=/tmp/cfhome PATH=/opt/homebrew/bin:$PATH \
  cloudflared tunnel --url http://127.0.0.1:18080
```

That prints a random hostname:

    https://advertise-dolls-tools-palm.trycloudflare.com

And it is genuinely public. Fetching that URL from here returned **HTTP 200, 7021
bytes, 0.9s**, with the body matching what the origin served, so the bytes left
the machine and came back through Cloudflare. That is the whole feature already.
Nothing needs to be invented.

Three properties follow, and all three are measured rather than assumed:

* **The hostname is random and new every run.** Three runs gave
  `advertise-dolls-tools-palm`, `presently-levels-frederick-consists`,
  `century-colour-rider-maintaining`. There is no way to ask for a chosen name
  without an account and a real tunnel.
* **Warm-up is real, and it is not always short.** The fastest measured run had
  its URL at 5.6 seconds and its first HTTP 200 at 8.6 seconds. Other runs took
  over 120 seconds and never answered at all. A fetch at 6 seconds returned
  `HTTP 000`, which looks like a broken tunnel and is not.

  The 120 second failures were self-inflicted and the cause is worth knowing:
  **thirteen quick tunnels created in about fifteen minutes get throttled.**
  Cloudflare still handed out a hostname and `cloudflared` still logged
  `Registered tunnel connection`, but the hostname was never published in DNS,
  so every fetch died at connect time (`time_total` 0.03s, nothing connected).
  After a 75 second pause, the same command gave `HTTP 200` and 7880 bytes on the
  first try. So a slow tunnel is usually a shared or impatient IP, not broken
  configuration.
* **It dies with the process.** Killing `cloudflared` turned the public URL into
  **HTTP 530**. No daemon survives, which is the same property the remote doc
  argues for.

## Why this is an "injected command set" and not code

terat's job here is four lines of judgement:

1. refuse if the port is not listening, so nobody gets a URL to nothing
2. start `cloudflared`, wait for the URL to appear in its output
3. wait until it actually answers, not just until it prints
4. print the URL, keep running, and clean up on Ctrl-C

Everything else, including TLS, DNS, the edge, and the certificate for
`*.trycloudflare.com`, belongs to `cloudflared`. A wrapper that reimplements any
of it would be worse and would break when Cloudflare changes something.

## Where it plugs in, and the collision it causes

terat already dispatches subcommands with a `case` at `terat:111`. `set`,
`config`, `agents`, `models` and `attach` live there, and each one already
shadows a word you might have wanted to ask about. `terat set` says
`terat: set what?` and never reaches the agent. So a `tunnel)` arm is the same
precedent, not a new one:

```sh
tunnel)
	shift
	# ... see the sequence below
	exit 0 ;;
```

The honest cost: **`terat tunnel` currently asks the agent about tunnels.**
Measured, `terat tunnel` with a stub agent prints
`I am the agent, answering: tunnel`. Adding the arm takes that away, and the
escape hatch is the one the help text already documents:

```sh
terat -- tunnel    # a prompt that begins with a word terat owns
```

That worked before the change and must still work after, so it belongs in the
suite. If that trade is not wanted, the alternative is a second word
(`terat expose`) or an extension binary (`terat-tunnel`), and both are worse: one
invents vocabulary nobody will guess, the other breaks the one-file install.

## The sequence, in sh

The whole implementation, with the parts that matter commented. This is the shape
the doc proposes, not code that ships today.

```sh
tunnel)
	shift
	port=${1:-8080}
	case $port in
	[0-9]*) ;;
	*) printf 'terat: tunnel needs a port, as in: terat tunnel 3000\n' >&2; exit 2 ;;
	esac

	# 1. Refuse a port with nothing behind it. Without this the user gets a
	# public URL that answers 502 and blames Cloudflare.
	#
	# Note the explicit if, not `command -v lsof && lsof ... || {...}`. That
	# shorter form was wrong and was measured wrong: with lsof missing, the
	# && fails, the || runs, and the user is told "nothing is listening on
	# port N" when the truth is that the check could not run at all. Two
	# different problems must not share one message.
	if command -v lsof >/dev/null 2>&1; then
		lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1 || {
			printf 'terat: nothing is listening on port %s\n' "$port" >&2
			printf 'terat: start the thing you want to share, then run this again\n' >&2
			exit 2
		}
	fi

	command -v cloudflared >/dev/null 2>&1 || {
		printf 'terat: cloudflared is not installed\n' >&2
		printf 'terat: brew install cloudflared\n' >&2
		exit 2
	}

	tmp=${TMPDIR:-/tmp}/terat-tunnel.$$
	trap 'kill $tpid 2>/dev/null; rm -f "$tmp"' EXIT INT TERM
	cloudflared tunnel --url "http://127.0.0.1:$port" >"$tmp" 2>&1 &
	tpid=$!

	# 2. The URL is only printed to the log, so read it from there. awk, not
	# grep -o, because grep -o is not in POSIX and the whole point is to stay
	# inside sh and awk.
	url=''
	i=0
	while [ $i -lt 120 ]; do
		url=$(awk '/trycloudflare\.com/ {
			for (j = 1; j <= NF; j++)
				if ($j ~ /^https:\/\//) { print $j; exit }
		}' "$tmp" 2>/dev/null)
		[ -n "$url" ] && break
		sleep 0.5
		i=$((i + 1))
	done
	[ -n "$url" ] || {
		printf 'terat: cloudflared did not report a URL\n' >&2
		sed 's/^/  /' "$tmp" | tail -5 >&2
		exit 1
	}

	printf 'terat: %s\n' "$url"

	# 3. Wait until it ANSWERS. It printed at 5.6s and answered at 8.6s on the
	# fastest run, so announcing the URL on the print alone hands out a dead
	# link. Some runs never answer at all, which is why the timeout below must
	# say so instead of claiming success.
	i=0
	while [ $i -lt 60 ]; do
		code=$(curl -s -o /dev/null -w '%{http_code}' -m 5 "$url" 2>/dev/null)
		case $code in
		2* | 3* | 4*) break ;;   # any real HTTP answer means the path is up
		esac
		sleep 1
		i=$((i + 1))
	done
	# Say which outcome it was. The first draft printed "ready" even when the
	# loop had timed out with no answer, which is the exact lie this whole
	# section exists to prevent.
	case ${code:-} in
	000 | '')
		printf 'terat: %s is up but has not answered yet. Ctrl-C to close.\n' "$url"
		printf 'terat: if it never answers, wait a minute and run it again\n' >&2 ;;
	*)
		printf 'terat: ready (HTTP %s). Ctrl-C to close it.\n' "$code" ;;
	esac

	wait "$tpid"
	exit 0 ;;
```

Roughly **45 lines**, one `case` arm, no new file, no new dependency beyond a
tool the user already chose to install.

## What it must not do

Written down because these are the four ways this feature usually goes wrong.

* **It must not kill tunnels it did not start.** This document was written after
  the author did exactly that: cleaning up test processes with
  `pkill -f 'cloudflared tunnel'` also killed `dev.cfa.psh-local`, a supervised
  tunnel serving `http://127.0.0.1:4321`. `dev.cfa.psh-local` has
  `KeepAlive` set, so launchd restarted it about 11 seconds later, it
  re-registered a connection, and `launchctl list` reported `last_exit=0`
  afterwards. The mistake was still real, and a less supervised tunnel would
  simply have stayed down.
  **Kill `$tpid`, never a pattern.** There is no safe `pkill` for a shared tool
  name.
* **It must not print the URL before it answers, and must not claim "ready"
  when it is not.** See the 5.6s against 8.6s measurement and the throttled runs
  that never answered. A dead link that looks alive is worse than a slow one, and
  a tool that says "ready" on a timeout teaches people to distrust it.
* **It must not offer a stable hostname it cannot give.** A chosen name needs an
  account, a real tunnel and a DNS record. `trycloudflare.com` names are random
  every run, by design. Say so instead of letting someone build a webhook on a
  URL that expires.
* **It must not pretend to be private.** A quick tunnel has **no Access policy**:
  anyone with the URL reaches the port. For a dev server that is the intent. For
  anything with a secret in it, the answer is a named tunnel with a policy, which
  is a different feature and needs an account.

## The security paragraph that matters

A quick tunnel publishes whatever is on that port to anyone who has the link, and
the link is short, pronounceable and guessable in principle. So:

* Share a **dev server, a prototype, a file you were going to paste anyway**.
* Do not share an admin panel, a database driver, or anything that trusts the
  network because "it is only on localhost". The tunnel makes it not localhost.
* The URL is unguessable in practice because it is three random words, but it is
  not a secret in a cryptographic sense, and it appears in `cloudflared`'s output,
  logs, and your terminal scrollback. Treat it as public.
* It ends when the process ends. That is a security feature and the main reason
  to prefer this over a long-lived named tunnel for a quick test.

## The failure that looks like a bug and is not

Worth its own heading, because it cost the most time when writing this and it
will cost the next person the same.

When quick tunnels are created faster than Cloudflare likes, the command still
succeeds in every visible way:

* a hostname is printed
* `Registered tunnel connection` appears in the log
* the process stays alive
* the local origin still answers

And yet every fetch fails, at connect time, in about 30 milliseconds. The
hostname was simply never published in DNS. Measured directly: `dig @1.1.1.1`
returned empty while the tunnel was up and registered. After a pause of about a
minute, the same command answered `HTTP 200` on the first attempt.

So the rule for anyone debugging this:

1. Check `dig @1.1.1.1 <hostname>`. Empty means Cloudflare has not published it,
   and the problem is upstream, not your origin and not `cloudflared`.
2. If it is empty and the tunnel is up, **wait**. Do not restart, do not change
   the port, do not reinstall anything.
3. `HTTP 530` is different: that means the name resolves but no connector is
   attached, which is what a dead or killed `cloudflared` looks like.

## Effort

| Piece | Lines | Notes |
| --- | --- | --- |
| `tunnel)` case, port check, `lsof` guard | ~15 | one arm, two clear errors |
| URL extraction, `awk` not `grep -o` | ~10 | POSIX constraint |
| readiness poll and honest outcome | ~12 | the 8.6s lesson, and the timeout case |
| trap, cleanup, `wait` | ~6 | kills `$tpid` only |
| `--help` / usage line | ~4 | |
| suite gate: port guard and prompt escape | ~20 | no network needed |
| docs: README row | ~8 | |
| **total** | **~75** | no new file, no new runtime |

The two gates worth writing are the ones that can fail without a network:

1. `terat tunnel 1` on a closed port must exit non-zero and say **nothing is
   listening**, not print a URL.
2. `terat -- tunnel` must still reach the agent, proving the subcommand did not
   swallow the prompt.

A third gate, guarded on `command -v cloudflared` so it skips rather than fails,
can assert that the URL regex extracts a hostname from a recorded log line. That
one needs no network either.

## If a stable hostname is ever wanted

Then it is not this feature and not free:

1. A named tunnel with a certificate (`cloudflared tunnel login`, then
   `cloudflared tunnel create`), so the hostname is chosen rather than random.
2. A DNS record for that name, which needs the cert or an API token.
3. A Cloudflare Access policy if it is not meant to be world-readable.

On this machine that work already has a home, `~/Projects/cfa`, with `cf.sh up`,
`verify.sh` and a register. A terat extension should not duplicate it. The honest
division is: `terat tunnel` for the disposable random case, the cfa scripts for
the named and verified case.

## If the goal is a mobile app or a flow

Then the thing to hand it is the URL, and the thing to remember is that the URL
changes every run. Two ways to deal with that:

* Re-run the command and copy the new URL. Fine for a manual test.
* Point the app at a **named** tunnel hostname, which is stable, and run the
  connector as a supervised service so it survives reboots. That is the cfa
  pattern already in use on this machine, and it is the right answer when
  something automated depends on the address.

A webhook registered against a `trycloudflare.com` host will work until the
process stops. That is worth saying out loud before someone builds a demo on it.
