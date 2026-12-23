# localix-cli and Freehand: what they are, and where terat fits

Read on 2026-12-22 and tested on 2026-12-23. These are full **agent harnesses**:
each owns the loop, the model call, the tools and the session. Terat is a
different layer: it wraps
whichever harness you already have, gives it terminal ergonomics and speaks ACP
to editors. That difference matters before any feature table: a harness can be
better or worse than another harness, but it is not a drop-in replacement for a
wrapper, and terat is not a competitor in the Freehand benchmark unless
terat + some harness is the thing being benchmarked.

Sources: [localix-cli](https://github.com/localixai/localix-cli) (README, `docs/tools.md`,
`docs/modes.md`, `ARCHITECTURE.md`, 0.12.0 at the time of reading) and
[Freehand](https://github.com/microsoft/FreeHand) (README, `docs/usage.md`,
`docs/acp.md`, `docs/security.md`, `src/freehand/prompt.md`,
[project page](https://microsoft.github.io/FreeHand/), paper
[arXiv:2612.02442](https://arxiv.org/abs/2612.02442), alpha 0.1.6 at the
time of reading). Also compared: [hax](https://usehax.dev/) 0.8.0
([GitHub](https://github.com/OleksandrChekhovskyi/hax)) and the
[ACP Rust SDK](https://github.com/agentclientprotocol/rust-sdk).
The project claims in the feature sections below are theirs; the last section
records our local measurements of llx 0.14.1, Freehand 0.1.6, hax 0.8.0 and
terat 1.1.0.

## At a glance

| | localix `llx` | Freehand | terat |
| --- | --- | --- | --- |
| Kind | Full coding-agent harness | Full coding-agent harness | Wrapper, terminal ask mode and ACP bridge |
| Runtime and install | One Rust binary, 3.8 MB, no daemon | Python 3.12 through `uv`; installer installs `uv`; optional desktop/web | One `sh` + `awk` script and a zsh file; no Python/Node/build; needs an installed agent |
| Model loop and tools | Own loop; `bash`, `apply_patch`, `ask`, `agents`, `jobs`, optional `result` with `--schema` | Own loop; one `bash` tool, model sets timeouts, model edits its own transcript | None; the selected harness provides the loop, tools and policy |
| Prompt/context philosophy | Prescriptive enough to be a complete product: tools, modes, context, skills, plugins; recent designs spend effort on cache and context | "Bitter lesson": ~200-word descriptive prompt, no workflow; one bash tool; model manages its own context and sees a meter | Injects question plus cwd listing, shell history, screen output and attachments into the harness prompt; no meter, no context-editing model, no compaction |
| Safety | OS sandbox by default (Seatbelt / Landlock), rules and approval modes; `plan`/`bypass`; keys kept out of commands; container/CI guidance | No sandbox and no approval prompt by design; trust only controls whether project instructions load; container/VM recommended for untrusted code | No sandbox of its own; inherits whatever the wrapped harness does; should be documented as such, not sold as a sandbox |
| Interfaces | Terminal TUI, ACP v1/v2, GitHub Action / `llx exec` with JSON events and exit codes, plugins, parallel agents/jobs | Terminal, browser UI, desktop app (beta), ACP v1 with streaming and session load, sessions/fork/undo, MCP, skills | One-shot prompt, zsh ask mode with prefill and history, ACP v1 server; async per-session turns, worktrees and client-side session chaining; no desktop/web |
| ACP details | v1/v2, child agent sessions, local/remote MCP; no daemon | v1; streams text/reasoning/tools/output, `session/load`, client MCP; no model/mode selectors, no permission layer | v1; whole final answer per turn (no progressive ACP stream yet), persisted task records and idempotent prompt retries, MCP via pi/claude; no load API |
| Maturity and licence | MIT, 0.12.0, small lab | MIT, Microsoft Research, alpha 0.1.6, funded by a paper and a large community; 601 open issues at reading | MIT, small dependency-free tool; deliberately narrow |
| Speed evidence | Vendor: 9.5 ms ready-to-type, 23 MB at rest, 3.8 MB on disk (M5, no model call; Linux unmeasured) | Paper compares task score/cost/time with Codex, Claude Code, Gemini CLI, OpenCode, Pi and DeepSeek Harness; no startup figure in the README | Our measurements: n=15 fake-endpoint one-shot medians, fast-acp direct 4.89 ms / through terat 23.89 ms; pi 269.39 / 325.36 ms; zerostack 53.37 / 79.64 ms; real endpoint adds model wait and variance (`docs/speed.md`) |

The speed figures are not apples to apples: llx's 9.5 ms is an interactive
startup with no model call, Freehand's paper measures complete tasks, and terat's
numbers above are one-shot turns that include the agent's own startup and turn
against an instant fake endpoint. The honest comparison is structural, not a
single millisecond number.

## What each project gets right

**localix-cli** is the closest thing here to a small, rigorous systems product.
Its README and architecture are unusually explicit about limits and budgets:
one binary, no daemon, a 5 MiB release budget, tests for dependency direction,
and measured footprint against larger agents. Its safety model is real, not an
afterthought: sandbox by default with a documented `escalate` path, allow/deny
rules that are not read from the repository, and explicit `plan`/`bypass` modes.
The five-tool surface plus `ask`, `agents` and `jobs` covers practical work
without a giant fixed tool menu. CI is a first-class consumer (`llx exec`, exit
codes, JSON Schema output), not a bolted-on mode.

**Freehand** has the sharpest thesis: for frontier models, harness presets that
help weak models become a cage. Its prompt is seven short paragraphs, it exposes
only bash, and it lets the model edit the transcript, set timeouts and see its
own meter. That is a direct challenge to any wrapper that injects automatic
context on every question. The human-facing side is also complete: sessions,
resume, fork, undo, streaming ACP, web and desktop. The paper's explicit result
that lower-tier models do *worse* under Freehand is a useful honesty signal:
"less harness" is a bet on model strength, not a universal win.

## Where terat actually differs

Terat's advantage is not that it has a better agent loop — it has none. It is:

- **Bring-your-own-agent.** One front end for pi, Claude, Codex, OpenCode,
  zerostack, dsh, fast-acp and custom commands; switching agents or models does
  not require adopting that agent's UI. llx and Freehand are themselves possible
  backends, though neither is a built-in agent in terat today (they would go
  through `TERAT_CMD` or the existing add-an-agent path, untested here).
- **Terminal ask mode.** The zsh integration prefills answers, shares shell
  history, handles `!cmd` and attachments, and stays out of a normal terminal's
  way. Neither llx nor Freehand offers that particular interaction; they offer
  their own TUI.
- **A tiny dependency floor.** `sh` + `awk`, no Python or Rust toolchain, works
  in a bare container or over SSH. Freehand's install pulls `uv` and Python;
  llx needs a Rust-built binary for the platform. That is a real deployment
  difference, not nostalgia.
- **An ACP bridge and client-side orchestration.** Different sessions can use
  different agents/models, run concurrently, chain answers and use isolated
  worktrees while the client owns the pipeline. This is useful when a team
  already has ACP clients and multiple harnesses; it is not a replacement for a
  harness's own tools or context management.

Its weak points against these two are equally clear:

- **No sandbox or approval gate of its own.** llx offers a default sandbox and
  an explicit gate; Freehand at least documents "no sandbox" loudly and points
  at containers. Terat should not imply safety it does not provide; saying
  "the wrapped agent decides" is accurate, but users need that stated up front.
- **ACP is behind.** Both rivals stream progressive text through ACP; Freehand
  also replays sessions with `session/load` and isolates client MCP; llx advertises
  v1/v2 plus child sessions and MCP. Terat's own docs already list progressive
  ACP output and session persistence as gaps. If editors are a priority, this is
  a more important gap than another backend.
- **No session UI, meter, undo or subagents.** Those belong to harnesses. Terat
  should not build them all just to match a feature table; it should make sure
  its wrapper makes the chosen harness's features reachable.
- **Context injection is unconditional.** The thread, cwd listing, screen output
  and attachments are added on every question. Freehand's thesis and our own
  real-endpoint result (fast-acp +119 ms paired, including extra prompt context)
  suggest this is worth measuring and making configurable rather than assuming
  more context always helps.

## What I would take from them

1. **Stay a wrapper, not a harness.** The market has capable full harnesses;
   terat's distinct value is terminal/ACP ergonomics over whichever one you
   choose, with a tiny deployment footprint. Competing on tools, sandbox and
   desktop UI would be a different product with much more surface to defend.
2. **Make context injection selectable and measurable.** Keep thread/history
   available, but test a minimal prompt mode against frontier models. Freehand
   is the strongest evidence that "give the model less" can win on both score
   and cost; terat's automatic context may be the opposite bet.
3. **Prioritise ACP streaming and session continuity.** It is the one place
   where both rivals are clearly ahead inside terat's own stated interface.
4. **Add llx and Freehand as verified backends, or state why not.** Both have
   headless modes (`llx exec`, `freehand -p`) and ACP servers; they can already
   run directly in an editor. Terat should either be the best way to launch
   them from a terminal and chain them, or be clear that its ACP bridge is for
   agents that lack one.
5. **Adopt localix's evidence discipline.** Publish reproducible tests and
   budgets for terat's own overhead, and never compare wrapper latency with a
   harness's full task time or startup time as if they were one metric. The
   benchmark work in `docs/speed.md` follows that direction.
6. **Do not copy Freehand's no-sandbox default** or localix's full plugin/CI
   surface into terat. Copy the clarity: say what terat does not protect, and
   let the harness provide the sandbox/approval semantics.

## Tested locally: llx 0.14.1, Freehand 0.1.6, hax 0.8.0 (2026-12-23)

All three agents were installed in isolated directories (release binaries for
llx and hax; Freehand 0.1.6 in a `uv` venv) and pointed at the same local
instant Chat Completions endpoint. The prompt was the same (`reply with the
single word ok`), the working directory was empty, stdout/stderr were discarded,
and every harness was warmed once before 15 interleaved runs (order rotated).
llx used `exec --no-advice --provider localbench -m fake` with a custom host;
hax used the one-off `openai-compatible` provider; Freehand used
`--provider openai-chat`; terat used `terat fast-acp` and a direct fast-acp run
was the lower bound.

| command | one-shot median (min) | `--version` median |
| --- | ---: | ---: |
| llx 0.14.1 | **10.36 ms** (9.99) | 6.51 ms |
| hax 0.8.0 | **21.16 ms** (19.96) | 5.99 ms |
| Freehand 0.1.6 | **293.88 ms** (289.24) | 94.53 ms |
| terat + fast-acp | **29.54 ms** (28.66) | 5.88 ms |
| fast-acp direct | **5.60 ms** (5.27) | 4.51 ms |

On an instant endpoint, **llx is the fastest full harness**: 10.36 ms is about
2.85x faster than `terat + fast-acp` and 2.04x faster than hax. **hax is faster
than `terat + fast-acp` by about 8.4 ms (1.40x)**, though still slower than
direct fast-acp and about 2x slower than llx. Freehand's Python process dominates
its fixed cost: ~95 ms just for `--version` and ~294 ms for the simple one-shot,
roughly 10x the `terat + fast-acp` turn on the same endpoint. Terat's wrapper
cost is visible in the last two rows: fast-acp alone is 5.60 ms, and through
terat it is 29.54 ms.

With the real endpoint configured on this machine (n=5, same prompt, high model
variance) the medians were: `terat + fast-acp` 1210.92 ms, fast-acp direct
1269.90 ms, hax 1323.74 ms, llx 1413.92 ms, Freehand 1467.80 ms. These are one
small sample dominated by model wait; no harness has a defensible end-to-end
lead there. The instant-endpoint column is the process/harness comparison.

### hax in the same frame

hax is a full C coding agent, not a wrapper: a ~2 MB binary (vendor claim: ~5 MB
memory), inline terminal REPL, JSONL sessions, streaming Markdown, a roughly
550-word prompt and five tools (`read`, `write`, `edit`, `bash`, `task_wait`),
local-model discovery, and one-shot `-p`/`--json`. It deliberately omits MCP
marketplaces, plugins, IDE panels, and permission prompts. Its startup is
essentially level with terat (`--version` 5.99 ms vs 5.88 ms), while its
instant one-shot is faster than `terat + fast-acp` (21.16 ms vs 29.54 ms) because
it is the harness itself, not a wrapper around one. hax does not solve terat's
problem — it is another harness terat could drive, not a terminal/ACP bridge for
the harnesses you already use.

### The ACP Rust SDK is not a peer agent

[agentclientprotocol/rust-sdk](https://github.com/agentclientprotocol/rust-sdk)
is a library for building ACP clients, agents, proxies and conductors, not a
runnable coding agent with a model loop or prompt. Its `simple_agent` example
only answers `initialize` over stdio. There is therefore no meaningful
"is terat faster than the Rust SDK" one-shot measurement. A separate comparison
would be an ACP control-plane benchmark (initialize/session/new/prompt framing)
against an SDK-built agent, which measures transport overhead rather than agent
speed. Hax is also not an ACP agent in the tested configuration; terat's ACP
bridge is complementary to it.

### Running them through terat

All four harness commands also ran correctly through `terat` using `TERAT_CMD`
(all produced the fake endpoint answer `ok`):

- llx: `TERAT_CMD='llx exec --no-advice --provider localbench -m fake -'`
- hax: `TERAT_CMD='hax -p'`
- Freehand: `TERAT_CMD='freehand --provider openai-chat --api-base ... --model fake -p {}'`
- fast-acp: `TERAT_CMD='fast-acp -p'`

Fake endpoint, n=15 interleaved direct/through-terat pairs:

| harness | direct median (min) | through terat (min) | added |
| --- | ---: | ---: | ---: |
| llx 0.14.1 | 10.53 ms (10.33) | 38.59 ms (37.15) | +28.23 ms |
| hax 0.8.0 | 20.08 ms (19.41) | 46.69 ms (45.44) | +26.46 ms |
| Freehand 0.1.6 | 296.21 ms (289.23) | 338.69 ms (324.72) | +40.27 ms |
| fast-acp | 5.65 ms (5.27) | 31.33 ms (26.70) | +25.57 ms |

With the real endpoint (n=5, through terat only, high model variance):
llx 1289.69 ms, hax 1176.43 ms, Freehand 1347.06 ms, fast-acp 1022.07 ms.
All three agents work behind terat; the wrapper adds roughly 25-40 ms of fixed
cost per one-shot and model wait dominates real turns.

### Why llx and hax are faster, and what terat can copy

llx (Rust) and hax (C) are native single-binary harnesses: process startup,
model loop, prompt/context assembly, tools and session handling all happen in
one process. Their `--version` startup is ~6.5 ms and ~6.0 ms, essentially the
same as terat's ~5.9 ms, so terat is not slow to start. The one-shot difference
is that terat is a POSIX-shell wrapper: it still pays for a private temp
directory, cleanup, shell and subshell work, prompt/arg files, watchdog/polling
and then the agent process. Direct fast-acp is 5.65 ms; through terat it is
31.33 ms. The same ~25-40 ms appears around llx, hax and Freehand. Freehand is
slowest because Python startup alone is ~95 ms, before any model call.

Lessons:

- **Do not compare wrapper latency with a full harness's single-process turn as
  if they were the same product.** terat should publish its own wrapper cost
  (as `docs/speed.md` does) and let native harnesses win single-agent one-shot
  speed.
- **Keep startup and every fork on a budget.** terat's `--version` is already at
  native-harness level; the remaining avoidable one-shot cost is temp-directory
  and child-process overhead. The safe shell reductions are mostly taken; going
  below ~15-20 ms would require a compiled launcher or dropping private temp
  isolation, both changes to the project's stated POSIX/simple-shape constraint.
  That is a deliberate tradeoff, not a missing shell trick.
- **Compete on the wrapper layer:** parallel/swarm sessions, worktrees, remote
  routing over SSH, idempotent retries, ACP task records and honest metadata are
  features the native harnesses do not provide for other harnesses. terat should
  make those first-class and keep its overhead visible.
- **Close the headless/swarm feature gap.** llx exposes `exec`, `--json`,
  `--schema`, exit codes and cross-agent orchestration; hax exposes `-p`/`--json`;
  terat now has `terat exec` with headless stdout answers, `--json` run events,
  exit codes and concurrent ACP tasks, but still no `--schema` output or
  built-in cross-agent orchestration. Adding a schema contract and a documented
  orchestration recipe would help swarms more than chasing a few milliseconds.
- **Use native harnesses directly when one agent on one machine is the whole
  job, and through terat when you need ACP, remote nodes, worktrees, retries or
  multiple agents.** `TERAT_CMD` already runs all three; first-class credential
  adapters for them would be the next convenience step, not a speed fix.

## Bottom line

Against **localix-cli**, terat is lighter to deploy and better at being a
universal terminal/ACP front end, but it has far less built-in agency and no
security boundary of its own; llx is also about 2.85x faster than
`terat + fast-acp` on the instant one-shot benchmark. Against **Freehand**,
terat is a complement more than a competitor: Freehand is a bet that the model
should make the decisions, while terat is a way to get a question into whichever
model/harness you already trust; Freehand is much slower in fixed startup/turn
cost on this machine. Against **hax**, terat is the slower wrapper but the
broader bridge: hax is a fast, minimal harness and not an ACP host, so it is a
candidate backend, not a replacement for terat's routing layer. The simple
one-shot comparisons above are now measured; a full task-quality/turn benchmark
on real tasks is still a separate study.
