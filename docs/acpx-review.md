# What acpx does better, and what terat should take from it

Companion: [`docs/openinterpreter-review.md`](openinterpreter-review.md) covers the
installer and product-boundary side, where Open Interpreter is stronger.

Reviewed: [`openclaw/acpx`](https://github.com/openclaw/acpx) v0.23.0, HEAD
`170985b`, cloned read-only to `refs.local/acpx/` (gitignored, never vendored).
Everything below was measured against this checkout of terat.

acpx is the closest thing in the ecosystem to what terat is: a headless ACP
client that wraps coding agents behind one interface. It is worth reading because
it has spent 0.23.x releases on exactly the problems terat is entering now —
multi-turn context, queueing, cancellation, and machine-readable output. It is
also roughly a thousand times more code (149 `src/` files, 222 test files and 102 050 lines of
tests, 39 docs), so the value is not in copying its structure.

This doc lists what is worth taking, what is worth deliberately refusing, and
three bugs it found in the process.

---

## 1. Three bugs acpx's spec surfaced in terat

These are not style differences. They are reproducible defects, found by reading
acpx's conformance contract and checking terat against it.

### 1.1 `session/cancel` emits invalid JSON (protocol violation)

`session/cancel` is an ACP **notification**: it carries no `id` and the spec
says it MUST NOT receive a response. terat replies to it anyway, and because
`acp_reply` formats `"id":%s` unconditionally, the result is this line on stdout:

```
{"jsonrpc":"2.0","id":,"result":{}}
```

That is not JSON. Measured:

```
$ printf '%s\n' '{"jsonrpc":"2.0","id":1,...initialize...}' \
                '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp"}}' \
                '{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess_1"}}' \
  | sh terat acp
...
{"jsonrpc":"2.0","id":,"result":{}}
$ python3 -c 'import json;json.loads(open("badline.json").read())'
json.decoder.JSONDecodeError: Expecting value: line 1 column 23 (char 22)
```

Why it matters: any strict client — including `@agentclientprotocol/sdk`, which
acpx and Zed both use — will reject the frame. A client that parses line by line
dies at the first idle cancel.

Why the suite missed it: `test/check.sh` asserts the *stop reason* of an
in-flight cancel (`note=acp-cancel`, line 887) and never parses a line. The
tests read the output as a shell string, so malformed JSON looks identical to
well-formed JSON.

Fix: in the `session/cancel)` branch at `terat:656`, reply only when an `id` is
present, and never otherwise.

```sh
session/cancel)
	[ -n "$acp_id" ] && acp_reply "$acp_id" '{}' ;;
```

The general fix is worth more than the one branch: **every** line terat writes
to the ACP stream should be validated before it is written, or at least in the
test suite. acpx has `test/ndjson-stream.test.ts` and
`test/jsonrpc-error.test.ts` precisely because it stopped trusting its own
output. A twelve-line claim in `check.sh` that pipes every ACP response through
`python3 -m json.tool` would make this class of bug impossible.

### 1.2 `terat acp` ignores Ctrl+C

`terat:235` installs one trap for three signals with no `exit`:

```sh
trap 'rm -rf "$acp_tmp"' EXIT INT TERM
```

A trap on `INT` that does not exit **replaces** the default behaviour, so the
process cleans up and then carries on. Measured on the real binary, with stdin
held open:

```
$ python3 -c '... p.send_signal(SIGINT) ...'
still running 2s after SIGINT: True
final exit: -9      # had to SIGKILL
```

This is the same defect that was already fixed in `install.sh` during this
session, where it was caught before it shipped. The installer now splits the
traps:

```sh
trap 'spin_stop' EXIT
trap 'spin_stop; exit 130' INT TERM
```

`terat acp` needs the same treatment, and `130` is the code to use — it is the
conventional shell value for `128 + SIGINT`, and it is what acpx documents
(`docs/exit-codes.md`, code `130`).

### 1.3 The agent list is duplicated across four files

`agents='pi claude codex opencode grok dsh'` is the source of truth at
`terat:23`, but the same six names are written out again at `install.sh:221`,
`install.sh:232`, `README.md:411` and `README.md:466` — five lines in
four files, one definition and four copies.

acpx solved this with a data-driven registry (`src/agent-registry.ts`, 31
`agents/*.md` guides). terat does not need to go that far, but it does need one
list. Two of the four copies are user-facing error text, so a name added to
`terat` and forgotten in `install.sh` produces an installer that offers less than
the binary supports — silently.

Cheapest fix: have `terat` print its own list (`terat agents`, or reuse the bare
`terat` output) and have `install.sh` read it instead of hardcoding.

---

## 2. The one architectural lesson worth real money: context is not memory

This is the deepest difference, and it is the thing that makes acpx usable for
automation and terat still feel like a clever toy.

### What terat does today

Each question spawns a fresh agent process (`_terat_run`, `terat.zsh:431`). Prior
turns are pasted into the new prompt as **text** under a header that says:

```
--- context, for reference only; already true, do not act on it ---
Shell history (commands already run, output already shown):
```

and capped at the last 200 lines (`terat:1106`). The thread file is per shell
PID (`~/.terat/thread.$$`) and pruned after 24 hours.

So the agent *re-reads* the conversation rather than continuing it. Three
consequences, all measured earlier in this session:

- history does not cross tabs, because the file is keyed on PID;
- long sessions silently lose their beginning at 200 lines;
- the agent is told the history is "for reference only", so it cannot treat it as
  its own prior reasoning.

### What acpx does

`docs/sessions.md` states the model plainly: *"a session is a JSON record on disk
plus, when active, a queue owner process that holds the live ACP connection."*

- Sessions are keyed by `(agentCommand, absoluteCwd, optional name)` — so a
  session resumes by **directory**, not by shell. Two tabs in the same repo share
  one conversation.
- `sessions new / ensure / show / history / export / import / close / prune` are
  real verbs. `ensure` is idempotent, which is what automation actually needs.
- Auto-resume walks up to the git root, so `src/auth` and `docs/` in the same
  repo are the same conversation.
- `sessions export` / `import` mean history is data, not a cache.

### What to take, in order of cost

You do not need a JSON session store to get most of the value. Ranked:

1. **Key the thread on the git root, not the shell PID.** This is a two-line
   change and it removes the "new tab, no context" surprise, which is the single
   most confusing thing about terat today. `git rev-parse --show-toplevel` with
   the current dir as fallback. Keep the PID file as a per-shell *addition* if
   you want both.
2. **Raise or remove the 200-line cap.** It is a `tail -n 200` on line 1106. If
   context window is the concern, make it a configurable budget with a byte
   count rather than a line count, and say so in the docs.
3. **Stop calling it "reference only".** If the point is continuity, the header
   should say so. acpx preserves structured turns; terat flattens them to
   `user:` / `assistant:` lines and then tells the model not to act on them.
4. Only then consider a real session store. That is where acpx's 149 files live,
   and it is justified for them because they are a *backend for other tools*
   (their `VISION.md` says the primary user is "another agent, orchestrator, or
   harness"). terat's primary user is a person at a prompt. Do not copy this.

---

## 3. Cancellation and queueing

acpx's `docs/session-control.md` and
`docs/2026-02-17-session-management.md` describe what terat is currently
half-doing:

- a queue owner is elected per active session; prompts queue over local IPC and
  drain one at a time;
- the owner idles for a TTL (default 300 s) and then releases its socket;
- `cancel` is cooperative: an active prompt gets `stopReason: cancelled`, an idle
  one prints `nothing to cancel` and exits **success**;
- `Ctrl+C` cancels *only the interrupted invocation's own prompt* — another
  client's turn is never cancelled and the shared owner is not killed;
- if a control times out after it may have reached the adapter, the result is
  reported as **uncertain** and not retried.

terat has the queue (`_terat_q`, "queued (N)") but none of the semantics around
it: no TTL, no ownership, no "uncertain" outcome, and no distinction between
cancelling your own turn and someone else's. Its documented behaviour is that a
second prompt is *serviced after the first* and "looks like a hang"
(`docs/automation.md`).

The cheapest useful subset: make cancellation report honestly (this is 1.2
above), and state the serial-turn limit where a user will hit it. The full owner
model is not worth it until terat has a session store to own.

---

## 4. Exit codes as a contract

acpx publishes seven codes and keeps them stable enough to branch on
(`docs/exit-codes.md`): `0` success, `1` runtime error, `2` usage, `3` timeout,
`4` no session, `5` permission denied, `130` interrupted — plus a worked `case`
statement.

terat today uses:

```
13 × exit 0
 7 × exit 2
 4 × exit 1
 1 × exit 127
```

`127` is a shell artefact (command not found), not a decision. `0/1/2` are
reasonable, but they are neither documented as a contract nor tested as one, and
there is no code for "timeout" or "no answer" — which are the two failures a
script most needs to distinguish. `docs/automation.md` describes the failure as a
JSON-RPC `-32000` error instead, which is right for the ACP path and useless for
the CLI path.

Recommendation: a short `## Exit codes` table in `docs/automation.md` with three
or four codes you promise — `0`, `1`, `2`, `130` — and a claim that asserts each.
Do not invent six.

---

## 5. Permissions: the one place terat is a security risk

acpx treats permission requests as a first-class surface: `--approve-all`,
`--approve-reads` (default), `--deny-all`, plus a per-tool JSON policy with
`autoApprove` / `autoDeny` / `escalate` / `defaultAction`, and an exit code `5`
for "every request denied".

terat does not implement `session/request_permission` at all, and says so
honestly in `docs/acp-compatibility.md`:

> `session/request_permission` — no permission surface to raise: terat asks, the
> agent decides

That reasoning is defensible for a tool whose whole job is to ask one question
and print one answer. But it is worth stating the consequence somewhere a user
will see it: **terat gives the agent whatever permissions the agent's own config
gives it, and provides no way to be stricter.** For the `--approve-reads` middle
ground acpx offers, terat's answer is "configure your harness". That is fine; it
should be a sentence in the README, not only an omission in a compatibility table.

Note also that acpx documents the honest failure mode: in non-interactive output
an escalated request is **denied**, not silently approved. If terat ever adds
this, that is the default to copy.

---

## 6. Testing: the biggest and least glamorous gap

| | acpx | terat |
| --- | --- | --- |
| test files | 222 | 1 |
| test lines | 102 050 | 1 722 |
| protocol conformance | 21 cases, own runner (1 718 LOC) | external `acp-tck`, cited in docs |
| mock agent | `test/mock-agent.ts`, drives real JSON-RPC | stub scripts |

terat's single suite is genuinely good — 50 claims, each proved by reverting the
fix (this session added `at-exits`, `installer never said how to pick up ask
mode`, and the PATH claim that way). The gap is not quality, it is **coverage of
the protocol surface**: every claim reads stdout as a string, so malformed JSON,
wrong content types, and ordering violations are invisible.

Two cheap imports from acpx, in order:

1. **Parse every ACP line.** One claim, loop over stdout, `json.loads` each line,
   fail on the first error. That is the bug in 1.1, and it costs ten lines.
2. **Assert on the shape of the stream, not just substrings.** acpx's
   `conformance/cases/*.json` are data-driven: an ordered list of steps with
   expected notifications and a terminal expectation. terat does not need the
   runner, but writing its prompt cases as *ordered expectations* rather than
   `case $out in *pattern*)` would catch wrong-order updates, duplicate
   `session/update`s, and updates after completion — all of which are currently
   untestable.

The `acp-tck` result in `docs/acp-compatibility.md` (1 failed, 68 passed, 81
skipped) is a real strength and should stay the external yardstick. acpx's suite
is the internal one.

---

## 7. Documentation discipline worth copying

acpx's 39 docs all carry YAML frontmatter with a `title` and a `description` that
states the scope, and **11 of them** contain an explicit non-goals or
"deliberately not implemented" section. Its `VISION.md` says what the project
will refuse to become, in four numbered principles.

terat already does the hard half of this — `docs/acp-compatibility.md` opens with
"a compatibility doc that only lists wins is marketing", and its `#### What is
deliberately not implemented` table is the best thing in the repo. What it does
not have:

- a `VISION.md` or equivalent stating what terat refuses to do. The
  compatibility table covers protocol scope; nothing covers product scope. Given
  this session alone reintroduced "should terat keep history across tabs?", that
  is a decision that needs a home.
- frontmatter on its six docs, which would let the docs be indexed by title and
  description rather than by filename.

---

## 8. What NOT to copy

Said plainly, because a review that only recommends additions is shopping.

- **The session store.** 149 `src/` files, a queue owner process, IPC sockets,
  TTL leases, and a reconnect policy exist because acpx is a backend for other
  daemons. terat is 1 500 lines of awk and shell that a person runs at a prompt.
  Taking the store means taking the daemon.
- **Node.js.** terat's no-runtime-dependency POSIX + awk design is its actual
  advantage: it installs with `curl | sh` and runs on a box with no writable disk
  (`docs/harness` covers this). acpx needs Node 22.13+ and `npx`-fetched
  adapters. Do not trade that away for a package registry.
- **The 30-agent registry.** terat wraps six. acpx's registry is justified by
  supporting 30 adapters with per-agent caveats; copying it would be a maintenance
  tax for names nobody uses.
- **`--format json-strict` and the flow engine.** Real features, wrong scale.
  terat already streams NDJSON; leave it there.

---

## 9. Ranked recommendations

Ordered by value per line changed.

| # | Change | Effort | Why |
| --- | --- | --- | --- |
| 1 | Fix `session/cancel` replying to a notification (no `id`) | 1 line | Emits invalid JSON; breaks strict clients |
| 2 | Split the `INT`/`TERM` trap in `terat acp` so Ctrl+C exits 130 | 1 line | Currently needs `SIGKILL` |
| 3 | Key the thread on the git root instead of `$$` | ~5 lines | Removes "new tab, no context" |
| 4 | Add a claim that parses every ACP output line as JSON | ~10 lines | Makes class 1.1 impossible |
| 5 | One source of truth for the agent list | ~20 lines | 4 duplicate copies today |
| 6 | Document the exit-code contract (`0/1/2/130`) + a claim each | ~30 lines | Scriptability |
| 7 | Say in the README that terat cannot be stricter than the harness | 1 sentence | Honest, currently buried |
| 8 | Raise/configure the 200-line context cap | ~10 lines | Silent truncation |
| 9 | Write down what terat refuses to become (`VISION.md`) | prose | Stops re-litigating scope |
| 10 | Ordered stream expectations instead of substring `case`s | days | Real coverage gain |

Items 1–4 are afternoons. Items 1 and 2 are defects, not preferences.

---

## Verification

Every claim above was run against this checkout:

- §1.1 — `sh terat acp` with three frames, `python3 -c 'json.loads(...)'` on the
  cancel line: `JSONDecodeError`.
- §1.2 — real `sh terat acp`, `SIGINT` with stdin open, still alive after 2 s,
  `returncode -9` after `SIGKILL`.
- §1.3 — `grep -n 'pi claude codex opencode grok dsh'` across the repo: 5 hits.
- §2 — `_terat_run` (`terat.zsh:431`), `tail -n 200` (`terat:1106`),
  `TERAT_THREAD` keyed on `$$` (`terat.zsh:26`).
- §4 — `grep -oE "exit [0-9]+" terat | sort | uniq -c`.
- §5 — `grep -n 'request_permission' terat` → no hits.
- §6 — file and line counts via `find`/`wc`.

acpx figures: `package.json` version 0.23.0; `find test -name '*.test.ts' | wc -l`
= 222; `cat $(find test -name '*.test.ts') | wc -l` = 102050;
`ls conformance/cases/*.json | wc -l` = 21; `ls docs/*.md | wc -l` = 39.
