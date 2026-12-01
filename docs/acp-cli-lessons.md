# Lessons from acp-cli

Second look at [`motosan-dev/acp-cli`](https://github.com/motosan-dev/acp-cli).
[`docs/acp-cli.md`](acp-cli.md) already covers it as **a client that drives
terat** — interop, the method-name bug, config setup. This doc is the other half:
what its *source* does that terat could learn from.

Reviewed at v0.3.1, HEAD `909c01e`, cloned read-only to
`refs.local/acp-cli/` (gitignored, never vendored). 31 Rust files, 4 202 lines,
68 commits, 7 test modules. It is a **Rust port of acpx**, so where it and acpx
agree, that is the ecosystem converging rather than one author's taste.

Companion: [`docs/acpx-review.md`](acpx-review.md),
[`docs/openinterpreter-review.md`](openinterpreter-review.md).

---

## 1. The one real design difference: sessions are addressed, not inherited

This is the finding worth the whole doc.

acp-cli does not key a conversation on a process. It **derives a stable key from
what the conversation is about** (`src/session/scoping.rs:10`):

```rust
pub fn session_key(agent: &str, dir: &str, name: &str) -> String {
    let mut hasher = Sha256::new();
    hasher.update(agent.as_bytes()); hasher.update(b"\0");
    hasher.update(dir.as_bytes());   hasher.update(b"\0");
    hasher.update(name.as_bytes());
    // hex of the digest
}
```

and the `dir` is not the cwd — it is the **git root**, found by walking upward
(`find_git_root`, `:22`):

```rust
pub fn find_git_root(from: &Path) -> Option<PathBuf> {
    let mut current = from.to_path_buf();
    loop {
        if current.join(".git").exists() { return Some(current); }
        if !current.pop() { return None; }
    }
}
```

So `cd src/parser && acp-cli claude "why does this fail"` and
`cd /repo && acp-cli claude "..."` reach **the same session**, because both
resolve to the repo root. The conversation is a property of (agent, repo, name) —
not of which shell you happen to be in.

### terat does the opposite, and pays for it

```
terat:3      thread=${TERAT_THREAD:-${HOME:-.}/.terat/thread.$PPID}
terat.zsh:26 typeset -g TERAT_THREAD=${TERAT_THREAD:-$HOME/.terat/thread.$$}
```

PPID. Measured: two runs from two shells in the same repo create two threads.

```
$ # two separate runs, same cwd
$ ls ~/.terat/thread.*
/Users/svl/.terat/thread.61901
/Users/svl/.terat/thread.61942
```

Consequences, all real today:

- **Context does not survive a new tab.** Open a second terminal in the same repo
  and it starts from nothing.
- **The key is not stable across a run.** `terat` keys on `$PPID` (the shell that
  invoked it) while `terat.zsh` keys on `$$` (the shell itself). Those agree only
  by accident of how the widget invokes it.
- **`~/.terat/` accumulates** one file per shell, pruned only by
  `find … -mtime +1 -delete` (`terat.zsh:29`).

acp-cli's scheme has a property terat cannot fake: **it needs no daemon**. The key
is a pure function of (agent, git root, name), so any process can compute it and
find the same file. Nothing has to be running.

### The cheap version for terat

Not the full queue (§2). Just the key:

```sh
# walk up for .git, fall back to the cwd
terat_root=$PWD
_d=$PWD
while [ "$_d" != / ] && [ ! -d "$_d/.git" ]; do _d=${_d%/*}; [ -z "$_d" ] && _d=/; done
[ -d "$_d/.git" ] && terat_root=$_d

thread=${TERAT_THREAD:-$HOME/.terat/thread.$(printf '%s' "$agent:$terat_root" | cksum | cut -d' ' -f1)}
```

`cksum` is POSIX and needs no hashing library, which keeps the no-runtime
constraint. That is ~6 lines and makes context follow the repo instead of the
shell — arguably the single highest-value change available, and it removes the
`$$`/`$PPID` inconsistency as a side effect.

Caveat: this makes one conversation per repo per agent. acp-cli adds the `name`
argument for exactly that reason (`-s audit`), which solves reuse across
unrelated tasks in one repo. terat already accepts `TERAT_THREAD`, so the
override exists; the default is what changes.

---

## 2. The queue: it solved what terat's `_terat_q` only pretends to

terat queues questions in a shell array (`terat.zsh:438`, `:448`): if a turn is
running, a second question is appended and shown as `queued (n)`. That is a
per-shell, in-memory, single-writer queue. It is lost when the shell exits and
invisible to any other process.

acp-cli built the real thing, and the shape is worth reading even if terat never
implements it. A **queue owner** process per session holds the ACP bridge and
serves prompts over a Unix socket (`src/queue/owner.rs:24`):

```rust
struct PendingPrompt { messages: Vec<String>, reply_id: String, client: UnixStream }
/// owns the ACP bridge and multiplexes incoming prompts from IPC clients,
/// executing them sequentially.
pub struct QueueOwner { bridge: AcpBridge, listener: UnixListener, session_key: String, ttl_secs: u64 }
```

Ownership is a **lease file** with a heartbeat (`src/queue/lease.rs`):

```rust
pub struct LeaseFile { pub pid: u32, pub start_time: u64, pub last_heartbeat: u64 }
pub fn is_valid(&self, ttl_secs: u64) -> bool {
    if now.saturating_sub(self.last_heartbeat) > ttl_secs { return false; }
    is_process_alive(self.pid)
}
```

and a client decides whether to **attach or spawn** by reading it
(`src/cli/prompt.rs:256`):

```rust
if let Some(lease) = LeaseFile::read(&key) && lease.is_valid(queue_ttl_secs) {
    match QueueClient::connect(&key).await {           // attach
        Ok(mut client) => { /* enqueue, or --no-wait and return */ }
```

That buys two things terat's array cannot:

- `acp-cli claude --no-wait "reformat the whole repo"` returns immediately having
  **handed the prompt to a process that outlives it**. terat has no equivalent;
  closing the tab kills the question.
- A second terminal **joins** the running conversation instead of starting a
  parallel one.

It also shows what staleness handling costs: `is_process_alive` is
`kill(pid, 0)` with a deliberate `EPERM` branch — a process you cannot signal
still exists (`src/session/pid.rs:49`):

```rust
// Returns -1 with ESRCH if the process does not exist,
// or with EPERM if it exists but we lack permission (still alive).
std::io::Error::last_os_error().raw_os_error() == Some(libc::EPERM)
```

terat's ACP poll loop already uses `kill -0` for child liveness, so the primitive
is familiar — but terat has no lease, no heartbeat, and nothing that survives its
own process.

**Verdict: do not build this.** It needs a daemon or a detached process, which
collides with terat's "one script, nothing running" premise. Read it as the price
of the feature, not as a gap.

---

## 3. Exit codes: a taxonomy worth half-copying

terat uses `0`, `1`, `2`, `127`, plus `130` from its signal trap — every `exit`
in `terat` counts as 13× `0`, 7× `2`, 4× `1`, 1× `127`, and `trap 'bye 130' INT
TERM` (`terat:1007`). acp-cli maps seven error kinds to seven codes
(`src/error.rs:31`):

| Code | Meaning |
| --- | --- |
| 1 | agent error / I/O / connection |
| 2 | usage |
| 3 | **timeout** |
| 4 | **no session found** |
| 5 | **permission denied** |
| 130 | **interrupted** |

Only one of those is genuinely missing from terat; two are correctly absent, and one is a correction to my own first reading:

- **130 for interrupt — terat already matches.** `trap 'bye 130' INT TERM`
  (`terat:1007`) fires it, and a real Ctrl+C through a pty confirms it:

  ```
  $ sh terat -- test ; echo EXITCODE=$?     # Ctrl+C during a 30s agent
  EXITCODE=130
  ```

  So there is nothing to copy here. Worth recording as a **correction**, because
  an earlier draft of this doc recommended adding it — the `exit 2` inventory
  below is all usage errors, not interrupts. Note the gap is in `terat acp`, not
  the CLI: the ACP server swallows `SIGINT` (see `docs/acpx-review.md` §2.2).
- **3 for timeout.** terat has no timeout code because it has no timeout. That is
  consistent, not wrong — but a slow agent and a failed agent are currently the
  same exit, and a script cannot tell "retry" from "stop".
- **4 for no session** is the one to skip: it belongs to `session/load`, which
  terat does not serve.

Do not adopt 5. `permission denied` is meaningless here — terat never sends
`session/request_permission`, so nothing can be denied (noted already in
`docs/acp-cli.md`).

---

## 4. Retry: the interesting part is what it refuses to retry

`--prompt-retries n` retries transient failures with exponential backoff plus
jitter (`src/cli/prompt.rs:25`):

```rust
/// Produces the sequence 1s, 2s, 4s, 8s, 16s, 32s, 64s, 64s, …
fn backoff(attempt: u32) -> Duration {
    let base = Duration::from_secs(1u64 << attempt.min(6));
    let jitter = Duration::from_millis( /* subsec millis % 500 */ );
    base + jitter
}
```

The design decision is the classifier (`src/error.rs:52`), and its comment is
better than most specs:

> Retriable: spawn failures, ACP init/session-creation failures, bridge channel
> closures. **Non-retriable: semantic ACP failures (permission denied, session not
> found), user-initiated interrupts, timeouts (which may imply partial side
> effects), and I/O errors unrelated to the network layer.**

"Timeouts may imply partial side effects" is exactly right and is the reasoning
terat would need if it ever retried an agent turn: if the agent half-wrote a file
before hanging, retrying doubles the damage. A naive `retry 3 times` wrapper —
which is what most shell scripts do with terat — gets this wrong.

**Verdict:** terat should not retry internally (it is one shot, and the user sees
the failure). But this belongs in `docs/automation.md` as *why* a `retry` loop
around terat is unsafe for side-effecting questions.

---

## 5. Permissions: a good idea terat cannot use

`src/client/permissions.rs` implements three modes — `ApproveAll`,
`ApproveReads` (default), `DenyAll` — and `ApproveReads` auto-approves only a
fixed read-only set:

```rust
pub fn is_read_only_tool(name: &str) -> bool {
    matches!(name, "Read" | "Glob" | "Grep" | "WebSearch" | "WebFetch" | "LSP")
}
```

This is only possible because acp-cli is a **client**: the agent asks it, and it
answers. terat is an **agent**, and never sends `session/request_permission`, so
no permission request is ever fielded and `--approve-all` is inert against it.

Worth recording for the opposite reason to usual: it is a feature terat should
not grow. Being an agent that never asks is why `terat acp` needs no permission
UI, no `fs/*`, no `terminal/*`. That minimalism is the point.

One transferable detail: the allow-list is of **tool names as strings**, and the
changelog notes v0.3.0 broke by "using `ToolKind::Read` from the ACP SDK instead
of fragile name matching". Name-based matching is fragile across agents — a
lesson terat's `agents`/`agent_cmd`/`agent_name` triple already lives with (six
CLIs whose flags drift independently; see `docs/acpx-review.md` §3).

---

## 6. Docs-as-product: `llms.txt` and a shipped skill

acp-cli ships three machine-facing doc artifacts alongside its README:

| File | Lines | What it is |
| --- | --- | --- |
| `llms.txt` | 200 | The standard "here is this project for an LLM" file: what it is, install, setup, quick start, flags |
| `AGENTS.md` | 133 | Repo instructions for coding agents |
| `CLAUDE.md` | 91 | The same for Claude Code |
| `skills/acp-cli/SKILL.md` | — | A **skill** with `references/{agents,cli-reference,release,sessions}.md` |

The skill is the interesting one: it is a router, not a manual —

```
## When to Read References
| Task | File |
| Full command reference, all flags, exit codes | `references/cli-reference.md` |
```

It front-loads a quick reference and defers detail, which is the only shape that
works when an agent has a context budget.

terat now has `AGENTS.md` (added this session) and 11 docs files, but nothing
that tells an agent *which* doc to read for which question. The skill's table is
a ~10-line pattern that would fit terat's `docs/` exactly. `llms.txt` is
lower-value for terat: terat's pitch is that a human types one line, so the
audience a `llms.txt` serves mostly does not exist yet.

---

## 7. Where terat is still right

- **No daemon.** acp-cli's whole queue subsystem exists to multiplex prompts
  across processes. terat's premise is one question from one prompt; a daemon
  would be a different product.
- **No session store on disk beyond a text file.** Both acpx and acp-cli store
  `SessionRecord` JSON. terat's thread is a transcript, which is debuggable with
  `cat`. Not a regression.
- **No `session/load`.** Confirmed absent in acp-cli too
  (`grep -rn "session/load\|loadSession" src/` → nothing), so terat's
  `loadSession:false` costs it nothing with this client. That is the single
  biggest reason the pairing works, and it is already in `docs/acp-cli.md`.
- **Size.** 4 202 lines of Rust across 31 files to do what terat does in one
  script, minus the queue. That ratio is the argument for the current shape.

---

## 8. Ranked recommendations

| # | Change | Effort | Why |
| --- | --- | --- | --- |
| 1 | Key the thread on the git root, not `$$`/`$PPID` | ~6 lines | Context follows the repo instead of the shell; fixes the `$$`/`$PPID` mismatch |
| 2 | Add a "when to read which doc" table to `AGENTS.md` | ~10 lines | The skill-router pattern; direct cost saving for agents |
| 3 | Note in `docs/automation.md` why blind retry is unsafe | ~8 lines | Timeouts may imply partial side effects |
| 4 | Consider `--timeout` → exit 3 | ~15 lines | A slow agent and a failed agent are one code today |
| — | Do not build the queue, leases, permissions, or a session store | — | Each contradicts the single-script premise |

Item 1 is the only structural one, and it is the cheapest thing in this doc.

---

## Verification

- §1 — `src/session/scoping.rs:10` (`session_key`), `:22` (`find_git_root`);
  terat keys at `terat:3` and `terat.zsh:26`. The two-thread measurement is a real
  run: two invocations in the same cwd produced
  `~/.terat/thread.61901` and `~/.terat/thread.61942`. Pruning is `terat.zsh:29`.
- §2 — `src/queue/owner.rs:24`, `src/queue/lease.rs` (struct + `is_valid`),
  `src/cli/prompt.rs:256` (attach-or-spawn), `src/session/pid.rs:49`
  (`kill(pid,0)` + EPERM). terat's array is `terat.zsh:438`, `:448`.
- §3 — `src/error.rs:31`; terat's codes counted from `grep -n "exit [0-9]" terat`.
- §4 — `src/cli/prompt.rs:25` (`backoff`), `:367` (retry loop),
  `src/error.rs:52` (`is_transient` + its comment).
- §5 — `src/client/permissions.rs:38`; the v0.3.0 changelog entry quoting
  `ToolKind::Read` fragility is in `README.md`.
- §6 — `wc -l llms.txt AGENTS.md CLAUDE.md` = 200/133/91; `skills/acp-cli/`
  contents listed.
- §7 — `grep -rn "session/load\|loadSession" src/` → no hits.
- Figures: `find src -name '*.rs' | wc -l` = 31;
  `cat $(find src -name '*.rs') | wc -l` = 4202; `git rev-list --count HEAD` = 68.
- Availability re-checked: crates.io API returns nothing for `acp-cli`, and the
  GitHub latest release is `v0.2.2` with no assets while source is at `v0.3.1` —
  so the "not installable yet" caveat in `docs/acp-cli.md` still holds.
