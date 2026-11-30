# What Open Interpreter does better, and what terat should take from it

Reviewed: [`openinterpreter/openinterpreter`](https://github.com/openinterpreter/openinterpreter)
v0.0.66, HEAD `c1723324c`, cloned read-only to `refs.local/openinterpreter/`
(gitignored, never vendored). 439 MB on disk, 329 MB of it history; 10 846
commits.

This is a **fork of OpenAI's Codex**, rewritten in Rust, whose stated thesis is in
its own README: *"a fork of OpenAI's Codex, with a focus on emulating the agent
harness that gets the best performance out of low-cost models."*

That makes it the second-most-relevant repo in this folder for terat, and in one
specific way more relevant than acpx: terat's whole job is *wrapping other
people's agent CLIs* — pi, claude, codex, opencode, grok, dsh. Open Interpreter
went the other way (`/harness` re-shapes its own runtime to *speak like* Claude
Code, Kimi, Qwen, SWE-agent), but both projects live or die on the same
questions: how do you install without a package manager, how do you survive
somebody else's CLI versioning, and how do you stay interoperable without
becoming a private island.

Companion doc: [`docs/acpx-review.md`](acpx-review.md) covers the ACP-client side.
This one is mostly about the **installer and product-boundary** side, where
Open Interpreter is substantially better than terat.

---

## 1. The installer is tested, and terat's is not

This is the headline finding, and it is uncomfortable.

| | Open Interpreter | terat |
| --- | --- | --- |
| `install.sh` | 1 228 lines | 257 lines |
| test for it | `scripts/install/test_install_sh.py`, **424 lines** | none as a file; claims live inside `test/check.sh` |
| checksum verification | SHA-256 against a published `SHA256SUMS` asset | **none** |
| existing-install detection | yes, by package manager | **none** |
| non-interactive flag | `OPEN_INTERPRETER_NONINTERACTIVE` | **none** |
| Windows script | `install.ps1` + its own test | n/a |

terat's claims *do* cover the installer (88 matches for `install` in
`test/check.sh`), and this session added three of them. That is real. But they
are shell substrings inside a general suite. Open Interpreter wrote a Python
`unittest` module whose job is only the installer, with fake release assets —
`write_executable()`, `sha256()`, `tarfile` — so it can assert on the *download
and extraction* path without a network. Its first test alone is worth copying:

```python
def test_help_advertises_only_open_interpreter_environment_names(self):
    result = subprocess.run([str(INSTALL_SH), "--help"], ...)
    self.assertIn("OPEN_INTERPRETER_RELEASE", result.stdout)
    self.assertNotIn("CODEX_NON_INTERACTIVE", result.stdout)
```

It asserts that a **fork did not leak its parent's environment variable names into
user-facing help**. terat has no equivalent, and it is a live risk: the agent
list is already duplicated in four files (§3), so `TERAT_*` names drifted before.

### 1.1 The real gap: terat does not verify its download

terat's `"checking the download"` step is three `grep`s:

```sh
head -n 1 "$tmp/terat" | grep -q '^#!/bin/sh' ||
	die "the download is not terat; check $base"
grep -q '_terat_accept' "$tmp/terat.zsh" || die "the download is not terat.zsh; check $base"
grep -q 'rex.action' "$tmp/terat.lua" || die "the download is not terat.lua; check $base"
```

That answers *"is this plausibly terat?"*. It does not answer *"is this the
terat I meant?"*. A truncated file that still contains the marker passes. A
tampered file that keeps the marker passes. Open Interpreter's answer:

```sh
verify_archive_digest() {
  actual_digest="$(file_sha256 "$archive_path")"
  if [ "$actual_digest" != "$expected_digest" ]; then
    echo "Downloaded $PRODUCT_NAME archive checksum did not match expected digest." >&2
    exit 1
  fi
}
```

with a `file_sha256()` that falls back across `sha256sum` → `shasum -a 256` →
`openssl dgst -sha256`, so it works on macOS and Linux without assuming a
package.

The honest counter-argument: terat fetches **four small text files over HTTPS**
from one host, and a checksum file fetched from the same host over the same
channel is only as trustworthy as the host. Checksums defend against a corrupted
mirror and a truncated transfer, not against a compromised origin. Still — the
`curl | sh` idiom means the user has already granted the origin full execution,
and a published `SHA256SUMS` costs an afternoon and removes the whole
"half-downloaded script" class of failure. I would rank this **high value, low
urgency** — worth doing, not worth panicking about.

### 1.2 What terat does better here, and should keep

Do not over-correct. Open Interpreter's installer installs a **native binary per
platform**, so it must detect arch, pick a release asset, verify, extract, and
symlink. terat installs four files whose content is the same on every platform,
which is why 257 lines is enough. The lesson is the *test*, not the 1 228 lines.

terat's `--uninstall` is also better than Open Interpreter's: `grep -n uninstall
scripts/install/install.sh` finds only `brew/bun/npm uninstall` of a *conflicting
Codex*, i.e. Open Interpreter has no uninstall for itself. terat has one, and this
session proved it works — and found that it leaves a dangling Rex `dofile`
(already fixed in `init.lua`, not yet in the installer).

---

## 2. They answer the question terat fumbled this session

Recall the bug: the installer appended to `.zshrc`, the installing shell had
already read it, so `@@` answered `command not found`, and the user reasonably
concluded the install was broken.

Open Interpreter solves this in two places, and both are worth copying verbatim.

**In the installer** (`scripts/install/install.sh:744`) it prints a command that
works *in the shell you are already in*, then a separate instruction for future
terminals:

```sh
step "Current terminal: export PATH=\"$BIN_DIR:\$PATH\" then run: $start_command"
step "Future terminals: open a new terminal and run: $start_command"
```

**In the docs** (`docs/install.md:22`) the ordering is explicit — restart
*before* verifying, never after:

> Restart your shell after installation, then verify the binary:
>
> ```bash
> interpreter --version
> ```

terat's new message (added this session) says `to use @@ right now, run: exec
zsh`, which is the same idea. Two refinements from reading theirs:

1. **Separate "current" from "future".** terat's message offers `exec zsh` *or*
   "open a new tab" as if interchangeable. They are not: one preserves your
   directory and history, the other does not. Say which is which.
2. **Put it in `docs/install`-equivalent prose too.** terat's note lives only in
   installer output, which scrolls away. A user who installs, gets distracted,
   and comes back an hour later reads the README, not their scrollback.

---

## 3. Conflict detection: terat silently installs a second copy

`handle_conflicting_install()` in their installer classifies any existing Codex
and offers to remove it, with the reasoning stated plainly:

```
step "Detected existing $manager-managed Codex at $existing_path"
warn "Multiple managed Codex installs can be ambiguous because PATH order decides which one runs."
```

terat has nothing like this. `grep -n "already\|existing\|Detected" install.sh`
returns one hit, and it is about a `.zshrc` line, not an install. So on a machine
with terat already present, `curl … | sh` just overwrites four files in
`$bindir` — which is usually what you want, but it is silent, and it cannot tell
you that you have a **stale copy somewhere earlier on PATH**, which is the actual
failure mode: `terat --version` reports the old one, and the new install looks
broken.

Cheapest useful version, no package-manager knowledge needed:

```sh
old=$(command -v terat 2>/dev/null)
if [ -n "$old" ] && [ "$old" != "$bindir/terat" ]; then
	say "note: another terat is already at $old and wins on PATH; remove it or"
	say "      put $bindir first, or this install will appear to do nothing."
fi
```

Open Interpreter's `classify_existing_codex` is over-engineering for four text
files. The *check* is not.

---

## 4. Portability: the strongest idea in the repo

`docs/portability.md` is the doc I would most like terat to have an equivalent of.
Its thesis:

> Open Interpreter's goal is to participate in a shared agent ecosystem, not
> create a private island of instructions, skills, and workflows. When a practical
> cross-tool standard exists, Open Interpreter should read it directly and preserve
> it in a form other compatible tools can use.

and then the rule that makes it real rather than aspirational:

> Before adding a new product-owned file format or directory, first check whether
> an established agent, editor, or operating-system standard can represent the
> same data. If a product-specific format is still necessary: 1. Use plain,
> documented data where practical. 2. Keep the boundary narrow. 3. Provide a
> migration or export path for user-authored data. 4. Avoid making the
> product-specific copy the only usable source of truth.

with a table of what is shared and what is not:

| Capability | Shared surface |
| --- | --- |
| Project instructions | `AGENTS.md` |
| Project skills | `.agents/skills/` |
| Personal skills | `~/.agents/skills/` |
| Tool integrations | MCP |
| Editor and client integration | ACP |
| Programmatic execution | Codex-compatible exec protocol |

### How this applies to terat, concretely

terat stores its conversation in `~/.terat/thread.$$` — a private format, keyed on
a PID, with no export path, and (per `docs/acpx-review.md` §2) no continuity
across tabs. Measured against those four rules it scores 0/4.

The portability answer is not "make a better private format". It is: **the
transcript is the scrollback**, which terat already says in
`docs/acp-compatibility.md` ("terat's thread is the scrollback, not a database").
That is a defensible position, and it is *more* portable than a JSON store,
because the user's shell already owns it. What is missing is the consequence:
if the thread is not data, then `@@` cannot promise memory. Right now
`docs/automation.md` promises history across turns while `tail -n 200` silently
truncates it.

So the actionable version of this lesson is narrower than Open Interpreter's:
**write down, once, which of terat's state is data and which is ephemeral, and
make every doc agree.** That is a paragraph, not a project.

---

## 5. Interop testing as a first-class script

`scripts/test-codex-sdk-compat.sh` exists so that a claim in the README — *"keep
the SDK and make a one-line binary override"* — is executable rather than
asserted:

```sh
-const codex = new Codex();
+const codex = new Codex({ codexPathOverride: "interpreter" });
```

It builds the real TypeScript SDK and runs one named test
(`--testNamePattern "resumes thread by id"`) against `interpreter`. If the fork
breaks the interface it claims to preserve, CI says so.

terat makes a comparable claim — `docs/acp-compatibility.md` cites
`acp-tck` at `1 failed, 68 passed, 81 skipped` — and that is genuinely good, and
better than Open Interpreter's single jest pattern in breadth. But terat's claim
is *manual*: the number is pasted in a doc and nothing re-runs it. Two ways to
close that, cheapest first:

1. A `test/interop.sh` that runs the `acp-tck` invocation from the doc and fails if
   the pass count drops below the recorded 68. It needs `uvx` (absent on this
   machine — `uvx` and `uv` are both missing, so the suite must skip cleanly, which
   is itself the pattern `test/check.sh` already uses for `tmux`).
2. Do nothing, but mark the number with the date and the tck version, so a reader
   knows it is a snapshot rather than a guarantee. The doc already pins
   `acp-tck@v0.5.0`, which is most of this.

Honest assessment: Open Interpreter's script is 36 lines and tests one pattern.
This is a *pattern* worth knowing about, not a project to copy.

---

## 6. Their ACP server confirms the bug found in acpx's spec

`docs/acpx-review.md` §1.1 reports that terat replies to `session/cancel`, which
is a notification, and emits `{"jsonrpc":"2.0","id":,"result":{}}` — invalid
JSON.

Open Interpreter's Rust ACP server gets this right by *construction*, which is the
clearest confirmation that terat's line is a bug and not a design choice. In
`codex-rs/acp-server/src/lib.rs` the two registrations are separate methods, and
`session/cancel` goes through the notification path, which returns `Ok(())` and
writes no frame:

```rust
.on_receive_notification(
    {
        let agent = agent.clone();
        async move |notification: CancelNotification, cx: ConnectionTo<Client>| {
            let agent = agent.clone();
            cx.spawn(async move { agent.cancel(notification).await })?;
            Ok(())
        }
    },
    acp::on_receive_notification!(),
)
```

and `cancel()` itself returns `Result<(), Error>` — the outcome is carried by the
*in-flight prompt's* `stopReason`, exactly as the conformance spec requires.

The transferable lesson is the typing, not the Rust: **a notification handler
cannot return a response, because the handler has no return channel for one.** In a
shell script with `printf`, nothing stops you writing `"id":,`. A `$acp_id` that
is either empty or a number, and a single `acp_reply` that refuses an empty id,
recovers most of the type system's help for one line of code.

Note also what Open Interpreter's server does **not** do: `grep -n "loadSession\|sessionCapabilities"
src/lib.rs` returns nothing. It advertises no session capabilities either. So
terat's `loadSession:false` / `sessionCapabilities:{}` is not a deficiency
relative to a serious sibling — it is the same honest position acpx's spec
describes as "an agent that claims less is tested on less".

---

## 7. What NOT to copy

- **439 MB and Rust.** The clone is 329 MB of `.git` and 99 MB of `codex-rs`,
  with Bazel (`MODULE.bazel`, 1.7 MB lock file) and 2 048 Rust test files. terat's
  entire value is being 257 lines of installer plus four text files that need no
  toolchain. Every hour spent moving toward this is an hour against terat's only
  moat.
- **Harness emulation.** `/harness` re-shapes the runtime to imitate ten other
  agents. terat does the opposite — it *runs* the real CLI. Emulating a harness
  is a way to avoid depending on one; terat's bet is that depending on the real one
  is more honest. Both are defensible; they are not compatible strategies, and
  mixing them would produce a tool that emulates badly instead of wrapping well.
- **The permission-profile system.** `docs/permissions.md` is elaborate —
  workspace roots, glob-based filesystem rules with `deny`, per-domain network
  allowlists. terat has no `request_permission` surface at all (see
  `docs/acpx-review.md` §5). Copying this would be building a gate on a path with
  no traffic.
- **`AGENTS.md` / `.agents/skills`.** Worth knowing the convention exists, and
  worth *reading* if terat ever ships skills. Not worth adopting: terat has no
  skills concept and the file at the repo root is about Rust style, not agent
  instructions.

---

## 8. Ranked recommendations

| # | Change | Effort | Why |
| --- | --- | --- | --- |
| 1 | Publish a `SHA256SUMS` and verify it in `install.sh` | ~30 lines | Download currently only checked by `grep` |
| 2 | Warn when another `terat` wins on PATH | ~6 lines | Silent stale-copy failure mode |
| 3 | Split the shell-pickup note into "current" vs "future" terminal | 2 lines | They are not interchangeable |
| 4 | Move the pickup note into README prose, not just installer output | 3 lines | Scrollback is not documentation |
| 5 | Give `install.sh` its own test file, not just claims in `check.sh` | ~1 day | 257 lines with no dedicated harness |
| 6 | State which terat state is data vs ephemeral, and make docs agree | paragraph | `tail -n 200` currently contradicts the promise |
| 7 | Record the `acp-tck` number with its date, or re-run it in CI | ~30 lines | Claimed but not enforced |

Item 1 is the only one with a security flavour. Items 2–4 are small and prevent
the exact class of confusion that this session spent an hour on.

---

## Verification

Every claim in this doc was run against this checkout:

- §1 — `wc -l scripts/install/install.sh` = 1228; `wc -l
  scripts/install/test_install_sh.py` = 424; `grep -n sha256\|checksum\|shasum
  install.sh` → no hits; the three `grep`s quoted are `install.sh:164-169`.
- §1.2 — `grep -n uninstall scripts/install/install.sh` → only `brew/bun/npm
  uninstall -g @openai/codex` at 796-812.
- §2 — `sed -n '738,760p' scripts/install/install.sh`; `sed -n '22p'
  docs/install.md`.
- §3 — `sed -n '778,815p' scripts/install/install.sh`; `grep -n
  "already\|existing\|Detected" install.sh` → one `.zshrc` hit.
- §4 — `docs/portability.md`, quoted directly.
- §5 — `scripts/test-codex-sdk-compat.sh`, 36 lines; `command -v uvx` and `uv`
  both fail on this machine.
- §6 — `sed -n '405,425p'` and `sed -n '707,730p' codex-rs/acp-server/src/lib.rs`;
  `grep -n "loadSession\|sessionCapabilities" src/lib.rs` → no hits.
- §7 — `du -sh` on the clone; `ls *.bazel*`; `grep -rl '#\[test\]' codex-rs
  --include='*.rs' | wc -l` = 2048.

Open Interpreter figures: `git log -1` = v0.0.66; `git rev-list --count HEAD` =
10846; `ls docs/*.md | wc -l` = 54; `wc -l codex-rs/acp-server/src/lib.rs` = 1500.
Clone at `refs.local/openinterpreter/`, confirmed untracked (`git ls-files |
grep -c refs.local` = 0).
