# Bottlenecks and feature routes for terat and fast-acp

Measured on 2026-12-21 on the macOS arm64 machine, against the selected local
router endpoint, with the model then configured there
(`deepseek-v4.1-flash-ultrafast`) unless a row says otherwise. Raw rows are in
the gitignored `research.local/bench/results-2026-12-21/`. The conclusions about
what is cheap and what is not do not depend on the exact day's model speed; the
individual millisecond numbers do.

A newer microsecond-timed direct-versus-terat comparison with fast-acp, pi and
zerostack is in `docs/speed.md` (2026-12-22). Its absolute floors are lower
because that harness does not pay for two `date` forks per sample; the
real-model conclusions below are unchanged.

## Short answer

**zsh is not the general bottleneck.** A one-shot `terat 'question'` never
starts zsh. It runs `terat`, which forks the harness. The measured harness floor
on an instant endpoint is about 5 ms for fast-acp alone and 27-29 ms through
terat with a microsecond timer (9 ms and 28 ms in the older date-timed run).
zsh is only the interactive ask mode: a new terminal pays about 19 ms to source
`terat.zsh` (bare zsh is about 8 ms), and the first normal command after that
paid 31 ms for source plus relay in the last paired measurement. That is a
fixed terminal-start cost, not a per-question one, and it is lost in a real
answer of seconds. `docs/speed.md` has the earlier waterfall and the fourth,
fifth and sixth passes that led here.

**There is no harness-level reason for zerostack to be faster, and fresh
medians mostly go the other way.** Directly on one question, fast-acp won all
three tasks in a fresh n=5 run: text 3.05 s vs 3.56 s, create 3.70 s vs 4.25 s,
edit 7.02 s vs 10.70 s. Through terat, fast-acp won create (3.51 s vs 5.10 s)
and edit (6.98 s vs 10.06 s), and lost the text cell (3.39 s vs 2.88 s). That
text cell and individual create/edit rows are where a person can genuinely see
zerostack finish first.

Two things explain those wins, and one of them was a real gap on our side:

1. **zerostack retries a transient HTTP 500; fast-acp did not.** A probe server
   that answers 500 once and 200 the second time made zerostack answer `OK`
   (its log: `retryable error on first stream item (attempt 1/3) ... Retry`)
   while fast-acp exited 1 with `http 500: boom`. A user comparing a successful
   zerostack run with a failed fast-acp run sees zerostack "faster" because
   fast-acp did not finish at all. This was the concrete completeness gap and
   it is now fixed in fast-acp: the same probe answers `OK` in 212 ms including
   the 200 ms pause. The retry is limited to 500/502/503/504 before streaming;
   it is not a retry of the whole terat task.
2. **Model round trips and router variance dominate, and one extra turn costs
   seconds.** fast-acp's 1.8 to 3.5 s model calls account for about 99% of the
   wall time in each fast-acp row; tool time was 0 to 44 ms in the direct rows
   (62 ms in one through-terat row).
   zerostack can finish an individual task sooner when fast-acp takes an extra
   turn (a text run that calls the shell despite being asked for one word, or
   an edit that verifies after writing), or when the router gives zerostack the
   faster response that second. Its structured `write`/`edit` tools can avoid
   a failed shell quotation in principle, though no failed command appeared in
   these rows; its larger prompt and tool schema (13 tools, 13.3K characters of
   system text) are a disadvantage in prefill, not an advantage. In the fresh
   direct run zerostack failed 2 of 5 edit tasks; fast-acp failed 0 of 5. So
   "zerostack is faster" is true of some runs and not true of the medians.

The general bottleneck is therefore **the number of model round trips and the
latency/token volume of those round trips**, with a second, discrete cost when
the router returns a 500. The wrapper is irrelevant by comparison. The features
below split into one that changes effective speed (HTTP retry, now done), one
that changes perceived speed (streaming), and three that mostly change
completeness or isolation (sessions, worktrees, hooks).

## What was measured

### Harness floor against an instant endpoint, 20 runs each

| path | median | includes |
| --- | ---: | --- |
| fast-acp, direct | 9 ms | process, one HTTP round trip to the fake endpoint |
| terat + fast-acp | 28 ms | terat shell, private run directory, fork |
| zerostack, direct | 55 ms | process, client setup, one read |
| terat + zerostack | 79 ms | terat shell plus zerostack |

No model is involved, and zsh is not launched in any of these four rows. The
terat wrapper adds about 19 ms to either harness. Earlier `docs/speed.md`
measurements put fast-acp at 5.07 ms and terat plus fast-acp at 28.5 ms; the
machine load moves the first number, the wrapper gap stays in the same range.

### Real tasks, direct, five runs each, same prompt and endpoint

| task | fast-acp median | zerostack median | fast-acp failures | zerostack failures | fast-acp turns | fast-acp prompt tokens |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| text | **3,050 ms** | 3,560 ms | 0/5 | 0/5 | 1.0 | 671 |
| create | **3,698 ms** | 4,254 ms | 0/5 | 0/5 | 2.0 | 775 |
| edit | **7,019 ms** | 10,699 ms | 0/5 | **2/5** | 2.0 | 764 |

The spread was much larger than the medians: fast-acp text rows ranged from
1,528 to 5,711 ms, create from 2,662 to 17,148 ms, and edit from 2,642 to
15,309 ms. In the edit row where zerostack won (12,427 ms against 15,309 ms),
fast-acp took 4 turns. In the create row where zerostack won (4,102 ms against
17,148 ms), fast-acp's two model calls alone took 17,114 ms. Those are router
and turn-count wins, not wrapper wins.

In three representative fast-acp rows, wall time minus `request_ms` was 12 ms
(text, 1,528 - 1,516), 33 ms (create, 3,211 - 3,178), and 32 ms (edit,
7,019 - 6,987). Tool time was 0 to 44 ms in the direct rows, and 62 ms in the
slowest through-terat row. So more than 99% of those runs was waiting for the
model.

### Real tasks through terat, five runs each, same conditions

| task | fast-acp median | zerostack median | fast-acp failures | zerostack failures | fast-acp turns | fast-acp prompt tokens |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| text | 3,388 ms | **2,880 ms** | 0/5 | 0/5 | 1.0 | 704 |
| create | **3,506 ms** | 5,104 ms | 0/5 | 0/5 | 2.0 | 821 |
| edit | **6,979 ms** | 10,061 ms | 0/5 | 0/5 | 3.0 | 888 |

The text cell is the exception worth keeping. Two of the five fast-acp text
runs took two turns (one answered `OK` after a tool call, and paid a second
model round trip); the others took one. zerostack does not expose turn counts
in this run. The per-turn model time still dominates: fast-acp's create and
edit beat zerostack by 1.6 s and 3.1 s despite the extra terat context tokens
(821 and 888 prompt tokens, against 704 for text).

Through terat, fast-acp edit took a median of 3 turns while direct took 2, so
the terat context itself can cause an extra round trip for some tasks. That is
a prompt/model-behaviour effect, not a shell-speed effect; do not "fix" it by
removing zsh.

### What each harness actually sends

Captured through the local recording proxy with the same endpoint and model:

| | fast-acp | zerostack |
| --- | ---: | ---: |
| system prompt | 1,342 chars | 13,340 chars |
| tools | 1 (`sh`), 222 chars of schema | 13 tools, 9,484 chars of schema |
| `stream` | true | true |
| `max_tokens` | absent | 16384 |
| prompt tokens, text question | 671 | not exposed in its output |

Both stream. The zerostack request is several times larger before the question
is appended, so the claim "zerostack is faster because it sends less" is false.
If its large prompt is cached by the provider, prefill may be cheap; that is a
cache effect, not a harness-size effect. Its default configuration can also
start an Exa MCP server in node, documented elsewhere as about 1.4 s of node
boot. The direct runs above disabled Exa; the through-terat rows used the
installed configuration, so any Exa boot there would only have hurt zerostack.
The measured direct zerostack is the fast configuration, not the out-of-box one.

### The HTTP 500 difference, measured

A temporary server on port 8997 returned HTTP 500 to the first POST and a
streamed `OK` to the second:

| client | result |
| --- | --- |
| fast-acp before this change | exit 1, `Error: http 500: boom`, no stdout |
| zerostack | exit 0, stdout `OK`; warning names attempt 1/3 and retries |
| fast-acp after this change | exit 0, stdout `OK` in 212 ms including the 200 ms backoff |

fast-acp now retries 500/502/503/504 up to two times (three attempts total),
with 200 ms then 400 ms waits, before any response body has been read. It does
not retry 4xx, a timeout, a failure after streaming starts, or a tool result:
those may mean the request was understood or local side effects already
happened. The change is in `fast-acp/src/main.rs` (`complete_stream`), with
`test/flaky.py` and `test/smoke.sh`. Setting the retry count to zero makes the
new smoke check fail with an empty answer, so the check can fail.

This is the only feature in the list whose absence changed *time to success*
for a normal question: a retry can pause briefly and finish, while a
non-retrying fast-acp forces the user to run the whole question again.

### Streaming and session facts already in the trees

- fast-acp `-p` streams SSE and writes line/partial/turn/final records when
  `FAST_ACP_FRAMES` is set; terat on a tty renders those committed lines before
  the harness exits (`docs/speed.md`, third pass). Non-tty output is still
  printed at the end, which is the correct thing for a pipe.
- fast-acp in ACP mode streams `agent_message_chunk` updates itself.
- `terat acp` does not forward those updates: the previous measurement with a
  stub that printed `one`, waited, then `two`, then `three` showed one
  `agent_message_chunk` containing all three at 2.35 s and no chunk at 0.08 s
  (`docs/automation.md`). The ACP caller gets no progressive text.
- fast-acp's ACP `session/new` always returns the same id, `fast-acp-1`, and
  ignores `cwd`. A probe with two prompts in one session dumped two requests:
  the second contained only the system message and the new user text, with no
  first turn. So a second prompt in a fast-acp ACP session currently has no
  conversation history and no session-bound working directory.
- terat's ACP server does key sessions independently and honours `cwd`; turns
  now run asynchronously per session, so different sessions can overlap while a
  busy session refuses another prompt. Its conversation state is the per-session
  thread file, not a database.

## The waterfall, angle by angle

| angle | measured size | can it explain zerostack being faster? |
| --- | --- | --- |
| interactive zsh source | 18.9 ms for `terat.zsh`, 8.1 ms for bare zsh; 31 ms source+relay | No. One-shot never starts zsh; at most about 20 ms once per terminal, against seconds per question. |
| process and wrapper | fast-acp ~5 ms direct, ~24 ms through terat; pi ~269/~325 ms (its own boot is ~189 ms); zerostack ~53/~80 ms (2026-12-22, microsecond timer) | No. fast-acp is lighter at both layers; pi is dominated by its own startup, not terat. |
| HTTP setup and connection | one client per process; one reused connection across ACP prompts | No. Both use one endpoint call per turn; a new connection is milliseconds, not seconds. |
| prompt and tool schema | fast-acp 1.3 KB system + 1 tool; zerostack 13.3 KB system + 13 tools | No. zerostack is heavier. It can win only if caching makes the prefix cheap and its tools save a turn. |
| model wait, first token and full reply | 1.5 to 3.5 s per call in these rows, with a long tail to 17 s | **Yes, the main term.** Router/load/model variance, not our code. |
| number of turns | 1 to 4 in the fast-acp rows; each extra turn costs a whole model call | **Yes, the controllable term.** Text with a needless tool call, edit verification, model verbosity. terat context can add a turn; the stop cue already removed one. |
| tool execution | 0 to 62 ms in the direct fast-acp rows; network tools can be seconds | Usually no; yes for a task whose tool is downloading or running something slow. Not a harness floor. |
| HTTP 5xx and retries | zero on a clean run; a failed attempt costs a whole retry or a new user run | **Yes.** zerostack retried 3 attempts; fast-acp retried 0 until now. Fixed. |
| streaming | does not change the final completion time; changes time to first visible text | No for total time. ACP through terat has a real visibility gap; direct fast-acp and CLI already stream. |
| failures and selection | zerostack failed 2/5 edit runs directly; fast-acp 0/5 | **Yes, as a measurement trap.** Comparing only successful runs, or dropping a failed fast-acp run from a table, makes zerostack look faster. |
| zerostack defaults | Exa MCP node boot, about 1.4 s at startup, when enabled | It makes zerostack slower, not faster. The direct benchmark disabled it. |
| sessions, worktrees, hooks | not exercised by a one-shot question | No for single-question speed; session history can save a turn on follow-ups, and worktrees enable parallel flows. |
| benchmark order and n | n=3 or n=5, interleaved, same endpoint; different runs reversed individual cells | **Yes.** Router mood is multi-second; a single cell is not a baseline. |

The honest answer to "is it zsh?" is no. The honest answer to "what is the
bottleneck?" is the model round trips (count, prefill and completion), plus
router failures that are now partly hidden by retry. The only way to keep
winning is to keep the number of round trips and their tokens down, and to
avoid comparing a failed run with a successful one.

## Feature routes, in the order their impact justifies

The rule for each route: keep it primitive, keep it out of the clean one-shot
hot path, and make its claimed benefit falsifiable. The old design notes still
hold: no daemon, no session database, no plugin loader, no config file, no
repository layer in fast-acp. "We have size left" is permission to add a small
mechanism, not a reason to add it on every call.

### 1. HTTP 500 retry: done, keep

- Where: fast-acp `complete_stream`; terat should not retry a whole agent turn.
- Shape: two retries for 500/502/503/504 before streaming, fixed 200 ms then
  400 ms waits, the existing request timeout as the ceiling, no retry after
  output or for 4xx/timeouts.
- Speed: no extra work on a successful request (one loop iteration). On a
  transient 500 it adds 200 or 600 ms and reaches success; a permanent 500
  still fails with `http 500` after the waits. Retrying the whole terat command
  would be slower and unsafe because a tool may already have written a file;
  retrying the model call before any tool result is not.
- Completeness: retries the same failure zerostack retried; its log names
  attempt 1/3, while fast-acp allows two retries after the first attempt.
- Test state: 29 unit tests pass, 11 smoke checks pass twice; the new retry
  check was proven to fail by setting retries to 0. The same 500-then-200 probe
  now answers in 212 ms.
- Risk: duplicate provider billing if the provider processed a request and
  still returned 500; bounded to two extra calls. No local side effect is
  duplicated, because tools run only after a complete streamed response.

### 2. Streaming in `terat acp`: small, perceived only, do next

- What is missing: a client driving `terat acp` sees the answer in one chunk at
  the end, even when the underlying fast-acp streams. The tty CLI already
  renders the same frames.
- Primitive route: only when the selected ACP agent is fast-acp, give it a
  frames file in the per-session temporary directory, poll that file while the
  child runs, and emit each complete `L` line as an `agent_message_chunk` for
  that session. Keep `P` partials hidden, retract/ignore tool-turn output, and
  send the final answer exactly once. For other agents, keep the current
  atomic behaviour; do not try to guess their preamble structure.
- Impact: total wall time does not change. First visible text can arrive at the
  first complete answer line instead of after the whole turn, which is the
  point of ACP for an editor. It is a visibility win, not a speed win.
- Cost and risk: roughly 30 to 60 shell lines plus a stub test that checks a
  chunk arrives before the child exits; the hard parts are partial lines,
  per-session isolation and not duplicating the final chunk. Do not stream
  reasoning or tool preamble as answer text.
- Verdict: yes for completeness; schedule after the retry fix, before the
  larger feature work.

### 3. Sessions for fast-acp ACP, and named threads for terat: correctness first

- What exists: terat CLI has a persistent thread file per shell (`TERAT_THREAD`
  overrides it), and terat ACP has per-session history in temporary thread
  files and honours `cwd`. fast-acp ACP currently has neither history nor a
  session cwd, so a second prompt in one session starts over and a worktree
  passed in `session/new` is ignored. Its second request was measured with only
  the system message and the new question.
- Primitive route for fast-acp: an in-memory map of session id to working
  directory and message list. `session/new` allocates a distinct id, validates
  and stores an absolute existing `cwd`; each prompt appends the user message
  and keeps the assistant/tool messages for the next prompt. No disk, no
  `session/load`, no daemon, no cross-process resume; still one turn at a time
  and one process per concurrent flow. One-shot `-p` stays stateless.
- Primitive route for terat: `TERAT_THREAD` is already the named-session
  primitive. Add a tiny alias/lookup only if a caller needs names across
  processes; do not build a session database or a client/server.
- Impact: no gain on a first question. Follow-ups can avoid the caller
  resending context and can save a turn, but history also grows the prompt, so
  a long session can get slower per turn. Completeness is high for editors and
  for ACP clients that expect agent-owned memory.
- Cost and risk: about 40 to 60 Rust lines, one new ACP test that sends two
  prompts and inspects the second request for the first exchange, and a check
  that two sessions do not share messages. Memory growth needs a simple cap or
  documented expectation; history must not leak between sessions.
- Verdict: yes for ACP completeness, especially as a prerequisite for using
  worktrees cleanly. Not a speed feature for the first prompt. This changes the
  old "no session history" line in fast-acp's goals only for in-memory ACP
  conversation; the no-persistence, no-history-on-disk part stays.

### 4. Worktrees: a client/session mapping, not harness code

- What exists: nothing in fast-acp or terat CLI; ACP clients can send a
  workspace in `session/new`; terat honours it, fast-acp currently ignores it.
- Primitive route: create the worktree with the normal `git worktree add
  ../project-<name> -b <name>` command, run the agent with that directory as
  its working directory (for ACP, pass it as the session `cwd`; for terat CLI,
  `cd` there and set `TERAT_THREAD`), and remove it with `git worktree remove`
  when done. A tiny optional terat wrapper or documented shell function is
  enough. fast-acp should only learn to honour a session `cwd`; it should not
  learn git.
- Impact: no speed change for one question. It enables parallel questions
  without shared files, and that is what can reduce total wall clock by
  concurrency. It also makes an agent's edits isolated and reviewable. The git
  command itself is a small one-time cost, milliseconds to a checkout, never a
  meaningful part of a multi-second model turn.
- Cost and risk: zero in the harness if it stays a wrapper; one `cwd` field per
  ACP session if done in fast-acp. Keep branch/worktree naming and cleanup
  explicit; never auto-delete a dirty worktree. No daemon or worktree registry.
- Verdict: yes as an external workflow, and honour session `cwd` in fast-acp;
  no git implementation inside fast-acp. Lower priority than retry, streaming
  and session memory for the actual hot path.

### 5. Hooks: optional boundary calls, never per-token work

- What exists: terat has internal zsh hook points (`preexec`, `precmd`,
  `zle-line-init`, `zle-line-pre-redraw`, `zshexit`) but no public event API;
  pi and zerostack expose tool/lifecycle hooks. fast-acp has no hooks.
- Primitive route, terat: call an optional shell function that already exists
  at named points, as suggested in `docs/extensions.md` (`(( $+functions[
  _terat_on_action] )) && _terat_on_action ...`), or one answer-boundary
  command, rather than discovering and executing plugin files. A user who does
  not define the function pays one function-existence test and no process.
  Extend at action/spinner/precmd boundaries, not on every token.
- Primitive route, fast-acp: only if a concrete audit or policy use appears,
  one optional pre/post-tool command with the command and outcome on stdin,
  fail-closed. It would run at most once per tool call, costing a shell spawn
  (about 3 to 5 ms) against a model call of seconds. Do not add it for speed,
  and do not let it silently replace the existing containment policy.
- Impact: default zero for terat; a configured hook costs a small shell
  invocation per event. Completeness and automation value, not question speed.
  Hooks execute arbitrary code, so they need explicit opt-in, no secret
  spreading, and a test that an unset hook changes nothing. No plugin loader.
- Verdict: terat named function hooks are cheap enough to add when a consumer
  exists. fast-acp hooks are last; the single `sh` tool plus policy already
  covers the current use cases, and ACP clients can observe turn boundaries.

## Route review table

| route | first-question speed | time-to-success under failure | completeness | size and risk | call |
| --- | --- | --- | --- | --- | --- |
| HTTP 5xx retry | no change on success | **high**: one 500 does not fail the run | high; matches zerostack | about 30 Rust lines, new smoke check | **done now** |
| ACP streaming through terat | total unchanged; first visible text much earlier | none | high for editors | 30 to 60 shell lines; partial/duplicate handling | **next** |
| fast-acp session memory and `cwd` | none on first question; follow-ups may save a turn | none | high; fixes multi-turn ACP and worktrees | 40 to 60 Rust lines; memory growth | **next after streaming** |
| worktrees | none single; enables parallel flows | none | high for isolated edits | zero to small; safe cleanup rules | client/terat helper, not harness |
| hooks | none default; small if configured | none | medium, for extensions | small shell code; arbitrary-code risk | last, only with a consumer |

The one-line conclusion: **keep the harness small because the model is the
bottleneck, not because milliseconds do not matter; add the retry that changes
success, stream where the client expects progress, make ACP sessions actually
remember their turn and workspace, and leave worktrees and hooks at the edge
where they cannot slow the clean question path.**

## Do not do

- Do not retry a whole `terat` question around the process. A failed model call
  is not the only failure; the agent may already have changed files. Retry only
  the model HTTP request before any tool result, as fast-acp now does.
- Do not spawn a hook (or a shell) on every token, spinner tick, or prompt
  build. Optional functions at boundaries are cheap; per-event processes add up
  and can break streaming.
- Do not put git worktree logic in fast-acp. Session `cwd` is the interface;
  git is the client's job.
- Do not add a session database, daemon, or registry to make sessions or
  worktrees work. Per-process memory and the thread file already cover the
  primitives; `docs/remote.md` and the older feature plan say why.
- Do not enlarge the system prompt or tool schema to chase feature parity
  without measuring turns. zerostack sends 13 tools and 13.3K characters and is
  not faster than fast-acp's one tool; more schema is not free.
- Do not compare a failed run from one harness with a successful run from the
  other. Time to success and failure counts belong in every table.

## Reproduce and provenance

- Harness floor: fake endpoint, 20 runs per path, 2026-12-21; fast-acp
  `target/release/fast-acp` and terat checkout, zerostack 1.8.7.
- Real tasks: `research.local/bench/model-tasks.sh` with alternating
  `direct-new,direct-zs` and then `terat-new,terat-zs`, five runs each of text,
  create and edit, checked on disk; raw rows copied to the gitignored results
  directory above.
- Request shapes: `fast-acp/docs/rec_proxy.py` against the same endpoint.
- Retry probe: the stateful 500-then-200 server is saved in the gitignored
  results directory as `http500-probe.py`; its result is in
  `http500-probe.txt`. The permanent 500 path is the existing `test/bad.py`;
  the transient path is `fast-acp/test/flaky.py`.
- ACP session evidence: two prompts in one fast-acp ACP session using
  `test/acp.py` with `FAKE_MODEL_DUMP`; the second body had only `system` and
  `user`, no first exchange. `cwd` is ignored at the `NewSessionRequest`
  handler.
- ACP streaming evidence: the stub measurement in `docs/automation.md`; the
  fast-acp direct stream is in `fast-acp/docs/issues.md` and the terat tty path
  is in `docs/speed.md`.
- Test state after the retry change: fast-acp `cargo test --release` 29 passed;
  `sh test/smoke.sh` 11 checks, `RESULT=PASS` twice; retry disabled on purpose
  made `500 retried once` fail, then restored.
