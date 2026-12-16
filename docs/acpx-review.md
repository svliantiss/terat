# What acpx does better, and what terat should take from it

Second pass. The first version of this doc was written from acpx's documentation;
this one is written from its source, and it ran terat against acpx's actual
conformance case files. Where the first pass was wrong or shallow, it says so.

Reviewed: [`openclaw/acpx`](https://github.com/openclaw/acpx) v0.23.0, HEAD
`170985b`, cloned read-only to `refs.local/acpx/` (gitignored, never vendored).
43 907 lines of `src/`.

Companion: [`docs/openinterpreter-review.md`](openinterpreter-review.md).

---

## 0. Corrections to the first pass

Three things the documentation pass got wrong or missed:

| First pass said | Actually |
| --- | --- |
| "the suite is where context is asserted" | the suite has **no** claim that parses an ACP frame as JSON, which is why §2.1 survived |
| "acpx tests its own NDJSON parser" | it does — and that parser **intentionally discards an unterminated final line**, a decision terat made by accident (§2.2) |
| "terat's tests are the weak point" | the tests are fine; `test/check.sh` **cannot fail CI** at all (§4.1) |

---

## 1. terat passed acpx's conformance suite — with one real bug

This is the finding that changes the tone of the review. I wrote a runner for
acpx's data-driven cases (`conformance/cases/*.json`) and drove `sh terat acp`
through the ten applicable ones.

### Result: 10/10, after two runner fixes and one genuine defect

```
ok   001-initialize-handshake      ok   009-cancel-idle-session
ok   002-session-new               ok   013-prompt-echo-empty
ok   003-prompt-single-turn        ok   015-invalid-params-cwd-null
ok   006-invalid-params            ok   011-invalid-prompt-session-type
ok   008-unknown-session           ok   010-prompt-multi-turn
```

terat handles the handshake, session/new, multi-turn prompts, `session/update`
streaming (2 updates on a single turn, 4 on a double), unknown sessions
(`-32002`), and idle cancel correctly. That is a better result than this doc's
first pass implied.

Two "failures" were my runner's fault, not terat's:

- The cases assume the handshake happened already; my runner skipped it. Fixed by
  sending `initialize` first.
- Case 015 sends `cwd: null` and **expects an error**; my runner counted the error
  as a failure. terat answers `-32602 "session/new needs a cwd"`, which is exactly
  what `expect_error.codes: [-32602, -32600, -32000]` and
  `message_any: ["invalid","params","cwd"]` ask for.

### 1.1 The one genuine defect: a type-confused `cwd` is silently accepted

Case 006 is the interesting one. It sends `cwd: 12345`:

```json
{ "action": "new_session", "cwd": 12345,
  "expect_error": { "codes": [-32602, -32600, -32000], "message_any": ["invalid","params","cwd"] } }
```

terat accepts it and creates a session:

```
$ ... '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":12345}}'
{"jsonrpc":"2.0","id":2,"result":{"sessionId":"sess_1","configOptions":...
```

Worse, the turn then runs in the **wrong directory**. Measured with an agent that
prints its working directory:

```
session/new cwd=12345  ->  agent_pwd = /Users/svl/Projects/terat
```

i.e. terat's own cwd. The cause is one line at `terat:586`:

```sh
cd "$acp_where" 2>/dev/null || cd .
```

A numeric `cwd` is a valid JSON scalar, so `acp_get cwd` returns `12345`, the
`cd` fails, and `|| cd .` silently substitutes the current directory. The client
that asked for a session somewhere else gets one here, with `stopReason:
end_turn` and no indication anything went wrong.

By contrast `cwd: {"a":1}` **is** rejected (`-32602`), because `acp_get` returns
empty for an object and the "needs a cwd" branch fires. So the check exists — it
just does not distinguish *absent* from *not a string*.

Fix, roughly: validate that `cwd` is an absolute string before use, and refuse
rather than fall back.

```sh
case $acp_where in
/*) ;;
*) acp_error "$acp_id" -32602 'session/new needs an absolute cwd'; continue ;;
esac
```

and drop the `|| cd .` so a bad path is an error rather than a silent relocation.

---

## 2. Protocol defects the conformance cases do not cover

acpx's profile is deliberately minimal (`spec/v1.md` "Non-goals (v1): full
coverage of unstable ACP methods"). These four are outside it, and three are terat
bugs.

### 2.1 `session/cancel` emits invalid JSON — protocol violation

`session/cancel` is a **notification**: no `id`, and the spec says it MUST NOT
receive a response. terat replies anyway, and `acp_reply` formats `"id":%s`
unconditionally:

```
{"jsonrpc":"2.0","id":,"result":{}}
$ python3 -c 'import json; json.loads(...)'
json.decoder.JSONDecodeError: Expecting value: line 1 column 23 (char 22)
```

Source: `terat:656-657`, `acp_reply` at `terat:398`. A strict client dies on the
frame.

**Fixed 2026-12-16.** `acp_reply` now returns without printing when the id is
empty, so a notification gets no frame; the suite sends a cancel notification
with no running turn and asserts that no `"id":,` line is produced.

Open Interpreter's Rust ACP server gets this right *by construction*, which is
the proof it is a bug and not a design choice — it registers cancel through
`on_receive_notification`, whose closure returns `Ok(())` and has no channel to
write a response (`codex-rs/acp-server/src/lib.rs:411`).

Fix: `[ -n "$acp_id" ] && acp_reply "$acp_id" '{}'`.

### 2.2 A frame with no trailing newline is dropped

```
$ printf '{"jsonrpc":"2.0","id":1,...}' | sh terat acp      # no \n
bytes out: 0
$ printf '{"jsonrpc":"2.0","id":1,...}\n' | sh terat acp
{"jsonrpc":"2.0","id":1,"result":{...}}
```

Cause: `terat:429` uses `IFS= read -r acp_line`, which returns non-zero at EOF
*after* populating the variable, so the loop body never runs. Verified in
isolation:

```
$ printf 'LASTLINE' | while IFS= read -r l; do echo "got [$l]"; done
(loop exited, nothing processed)
$ printf 'LASTLINE\n' | while IFS= read -r l; do echo "got [$l]"; done
got [LASTLINE]
```

**acpx has the same behaviour, deliberately.** `ndjson-stream.ts` buffers a
partial line into `fragments` and never flushes it on `done`, and their test is
*named* for it:

```
test("fragment assembly preserves UTF-8, empty chunks, multiple lines,
      and discarded final suffixes", ...)
  + '{"jsonrpc":"2.0","id":3,"result":"unterminated"}'
  assert.deepEqual(await readAll(stream.readable), messages);   // 2, not 3
```

So this is defensible. But it should be *decided*, not inherited from a shell
quirk: either flush the fragment on EOF (`while ... || [ -n "$acp_line" ]`) or
document that the last line must be newline-terminated. acpx chose; terat
happened.

### 2.3 JSON-RPC batch requests drop all but the first element

```
$ printf '[{"id":1,...initialize},{"id":2,"method":"session/new",...}]\n' | sh terat acp
response lines: 1        # one response for a two-element batch
```

`acp_get_id`/`acp_get method` use `awk` `match()` on the whole line, which finds
the first occurrence of `"id"` — the first element's. A batch is therefore
truncated with no error. acpx's client does not send batches and ACP does not
require them, so this is low priority, but it is silent data loss, and JSON-RPC
2.0 defines array batches. Worth either supporting or rejecting explicitly with
`-32600`.

### 2.4 Per-turn overhead grows with agent duration

Measured with agents that sleep a fixed time and do nothing else:

| agent sleeps | total | terat overhead |
| --- | --- | --- |
| 0 s (instant) | 390 ms | ~390 ms |
| 1 s | 1 668 ms | 668 ms |
| 5 s | 6 102 ms | 1 102 ms |

The overhead is not constant, because `terat:597-618` polls: each 0.1 s tick runs
`rm`, forks a subshell for the `read`, then `kill`, `wait`. Fifty iterations for a
five-second agent. It is not fatal — a real agent takes tens of seconds — but it
means the poll loop is a measurable part of short turns, and `docs/automation.md`
quotes 2.30 s / 4.60 s for two turns that a faster loop would shorten.

acpx's equivalent has a `settled` guard so the timeout and the completion cannot
both fire, `child.unref()`, and destroys both streams
(`src/acp/client-process.ts:11-60`). terat has no equivalent single-owner
discipline; the `kill`/`wait`/`rm` sequencing in the poll loop is where a stale
`line.$$` could be read twice.

---

## 3. The architectural gap, with the schema to prove it

terat's context model, measured earlier in this project: a fresh agent process per
question, prior turns pasted as text, header reading *"for reference only"*,
`tail -n 200`, keyed on `$$`, pruned after 24 h.

acpx's `SessionRecord` (`src/types.ts:459`) is 30 fields. The ones terat has no
concept of:

```ts
lastSeq: number;                      // monotonic ordering across reconnects
eventLog: SessionEventLog;            // what actually happened, not a summary
messages: SessionMessage[];           // structured turns
cumulative_token_usage: SessionTokenUsage;   // cost accounting
cumulative_cost?: SessionUsageCost;
request_token_usage: Record<string, SessionTokenUsage>;
lastAgentExitCode?: number | null;    // why the agent died
lastAgentExitSignal?: NodeJS.Signals | null;
protocolVersion?: number;
agentCapabilities?: AgentCapabilities;
importedFrom?: SessionImportedFrom;   // export/import lineage
```

Two of those are worth more than the rest combined, and neither requires a session
store:

1. **`lastAgentExitCode` / `lastAgentExitSignal`.** When terat's harness dies,
   `docs/automation.md` collapses it into `-32000` with the exit code inside a
   message string ("the agent's own exit status is carried in that message"). A
   client cannot branch on that without parsing prose. acpx keeps it as data.
2. **`cumulative_token_usage` / `cumulative_cost`.** terat has no idea what a
   conversation has cost. For a tool whose pitch is "ask one question", a running
   total per shell is a small change with obvious value.

### The versioning lesson worth stealing outright

`src/acp/builtin-command-migration.ts` exists because a saved session records the
*command string* it was created with, and acpx pins adapter package ranges:

```ts
export const LEGACY_AGENT_COMMANDS: Readonly<Record<string, readonly string[]>> = {
  pi: ["npx pi-acp", "npx pi-acp@^0.0.22", "npx pi-acp@^0.0.26", ...],
  claude: [ ... 23 entries, including two npm scopes ... ],
  codex: [ ... 8 entries, across a package rename ... ],
};
```

with a comment above the registry that says the quiet part:

> Changing a range changes the built-in command saved in session records: add the
> previous command to `LEGACY_AGENT_COMMANDS` ... or those sessions drop out of
> agent-scoped lookup.

terat has exactly this exposure and no mitigation. `agents='pi claude codex
opencode grok dsh'` (`terat:23`) names six CLIs whose flags drift independently.
`docs/harnesses.md` already tracks what each needs; nothing tracks *what it used
to need*. When `codex` renames a flag, every saved `TERAT_CMD`, every
`~/.terat/thread.*`, and every note in the docs silently stops matching.

The cheap version is not a 40-line table. It is: **record the resolved argv, not
just the agent name**, in whatever terat persists — which is nothing today, which
is why the problem has not bitten yet and will the day it stores anything.

---

## 4. Testing: two specific, cheap imports

### 4.1 terat's suite cannot fail CI — this is the real defect

`test/check.sh:3`:

```sh
fail() { echo "  FAIL $*"; echo RESULT=FAIL; exit 0; }
```

`exit 0`. Proven by deliberately breaking the agent list:

```
$ sed -i '' 's/^agents=.*/agents=BROKEN/' terat
$ TERAT_TEST_HOME=/tmp/tf2 sh test/check.sh; echo "exit code: $?"
  FAIL acp did not accept an advertised model: ...
RESULT=FAIL
exit code: 0
```

`RESULT=FAIL` with a zero exit status. `test/run.sh` greps `RESULT=PASS` so the
Docker matrix is fine, but any ordinary CI — and any `set -e` script wrapping the
suite — treats a broken build as success. One character fixes it.

Related: the three syntax gates hardcode a path instead of the checkout:

```sh
sh -n ~/Projects/terat/terat || fail "sh -n terat"
zsh -n ~/Projects/terat/terat.zsh || fail "zsh -n terat.zsh"
awk -f ~/Projects/terat/terat-trace.awk /dev/null || fail "awk parse"
```

They should be `$D/...`. On this machine it works because the repo is at that
path; in a container the tilde resolves to `/home/testuser/Projects/terat`, which
does not exist, and the `|| fail` fires. Loud, not silent — but it means the
gates test the wrong tree whenever the suite runs anywhere but the author's Mac.

### 4.2 Parse the protocol output

The bug in §2.1 survived because every claim compares stdout as a string. Ten
lines would have caught it:

```sh
printf '%s\n' "$acp_out" | python3 -c '
import sys, json
for line in sys.stdin:
    line = line.strip()
    if line: json.loads(line)
' || fail "acp emitted a line that is not JSON"
```

acpx's equivalent discipline is a suite of its own:
`test/ndjson-stream.test.ts`, `test/jsonrpc-error.test.ts`,
`test/broken-pipe.test.ts`, and a 1 718-line conformance runner with 21 cases.

### 4.3 terat's Docker matrix is better than this review first said

`test/run.sh` builds seven distros (debian, ubuntu, fedora, alpine, amazon,
bullseye for zsh 5.8, arch under emulation), each with zsh + tmux, running
`/check.sh` against read-only mounts, and treats a failed image build as `SKIP`
with the build log printed. That is more platform coverage than acpx has, and it
directly serves terat's "runs on a box with no writable disk" claim.

The gap is that it is **not wired to anything**. No `.github/` directory exists in
the repo at all (`ls -a | grep -i github` → nothing). acpx has CI, and Open
Interpreter has 29 workflows. A matrix that only runs when someone remembers is a
script, not a gate.

---

## 5. Where terat is right and acpx is the outlier

- **Honest capabilities.** terat advertises `loadSession:false`,
  `sessionCapabilities:{}`. Open Interpreter's server advertises none either
  (`grep -n "loadSession\|sessionCapabilities" codex-rs/acp-server/src/lib.rs` → 0
  hits). acpx's spec calls this the correct posture: "an agent that claims less is
  tested on less".
- **Stable exit codes.** acpx publishes seven (`docs/exit-codes.md`) and terat uses
  `0/1/2/127`. terat's are worse documented but not worse chosen; `127` is a shell
  artefact, not a decision. Adding `130` for interrupts (which §2.2's trap fix
  needs anyway) closes the gap that matters.
- **No session store.** acpx's store is justified because its `VISION.md` says the
  primary user is "another agent, orchestrator, or harness". terat's user is a
  person at a prompt. Do not copy the store; copy `lastAgentExitCode`.

---

## 6. Ranked recommendations

| # | Change | Effort | Why |
| --- | --- | --- | --- |
| 1 | `fail()` must `exit 1` | 1 char | `RESULT=FAIL` currently exits 0; CI cannot catch anything |
| 2 | Reject a non-string/non-absolute `cwd` instead of `cd .` | ~4 lines | Session silently runs in the wrong directory |
| 3 | **done** — Do not reply to `session/cancel` without an `id` | 1 line | Emits invalid JSON |
| 4 | Split the `INT`/`TERM` trap in `terat acp`, exit 130 | 1 line | Ctrl+C currently needs `SIGKILL` |
| 5 | Parse every ACP output line as JSON in the suite | ~10 lines | Makes #3 impossible to regress |
| 6 | Use `$D` in the three syntax gates | 3 lines | They test the author's path, not the checkout |
| 7 | Report the agent's exit code/signal as data, not prose | ~10 lines | acpx's `lastAgentExitCode` |
| 8 | Key the thread on the git root, not `$$` | ~5 lines | Context does not cross tabs today |
| 9 | Decide the unterminated-final-line behaviour | ~3 lines | acpx decided; terat inherited it |
| 10 | Wire `test/run.sh` into CI | ~20 lines | The matrix exists and never runs |

Items 1–6 are afternoons. Item 1 is the difference between a suite and a
decoration.

---

## Verification

- §1 — custom runner at `/tmp/conf/run.py` over
  `refs.local/acpx/conformance/cases/*.json`; `TERAT_CMD=/tmp/conf/ans.sh python3
  /tmp/conf/run.py "sh ./terat acp"`. Terat's answer to case 015 quoted from a
  direct `sh terat acp` run; case 006 reproduced by hand.
- §1.1 — `session/new {"cwd":12345}` → session created; the agent's `pwd`
  reported `/Users/svl/Projects/terat`; `cwd:{"a":1}` → `-32602`. Source
  `terat:586`.
- §2.1 — `sh terat acp` with `session/cancel`, `json.loads` on the last line.
- §2.2 — the two `printf | while read` demonstrations are literal shell runs;
  acpx's behaviour is `test/ndjson-stream.test.ts:181`.
- §2.3 — batch array, `wc -l` on the response = 1.
- §2.4 — three timed runs, table copied from output.
- §3 — `src/types.ts:459-492`; `builtin-command-migration.ts:7-45`.
- §4.1 — `sed -n '3p' test/check.sh`; the broken-agent run with its exit code.
- §4.3 — `test/run.sh` read in full; `ls -a | grep -i github` → nothing.

acpx figures: `cat $(find src -name '*.ts') | wc -l` = 43907;
`find test -name '*.test.ts' | wc -l` = 222; `cat $(find test -name '*.test.ts')
| wc -l` = 102050; `ls conformance/cases/*.json | wc -l` = 21;
`wc -l conformance/runner/*.ts` = 1718; `ls docs/*.md | wc -l` = 39.
