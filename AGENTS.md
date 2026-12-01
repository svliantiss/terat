# Notes for agents working in this repo

Read this before starting. It exists so that settled questions stay settled and
the expensive lessons are not re-learned.

## What this repo is

terat ("terminal rat") is a POSIX shell + awk program that asks a coding agent one
question. One `sh` script (`terat`), one zsh file (`terat.zsh`), two awk files,
one Lua file for Rex.

**The constraint that must not break:** no `node`, no `python`, no `jq`, no
package manager, no build step. It has to run in a bare container with `sh` and
`awk`. A change that needs any of those is a change that stops terat working
where it is meant to work. See `CONTRIBUTING.md`.

## Settled questions — do not reopen without new evidence

### shell compatibility: asked, researched, deliberately skipped

**If asked "are we compatible with fish / nushell / other shells?", the answer is
already written down. Do not re-research it.**

| Question | Where the answer lives |
| --- | --- |
| What works in fish and nushell | `docs/shells.md` — the measured matrix |
| Could ask mode be ported, and how | `docs/shell-ask-mode-research.md` |
| Machine notes, gotchas, why we skipped it | `docs/shell-ask-mode.local.md` (gitignored) |

The short answer: **the `terat` command works in fish and nushell; ask mode is
zsh-only.** That is stated in `README.md` and is accurate as written.

The decision was **skip both**, not "not yet examined". Reasons, in order:

1. No permanent gap in fish, but ~120–150 lines of new shell code and a separate
   installer branch.
2. nushell has a permanent capability gap: no edit action writes a string into
   the line buffer, so an answer can be *displayed* but never *prefilled*. That
   kills `!cmd` passthrough and `@file` rewriting.
3. `docs/shells.md` already states compatibility honestly, so nothing is
   currently broken or being misrepresented.

If this is ever revisited: **build fish first, do not build nushell.** The full
reasoning is in `docs/shell-ask-mode-research.md`.

The one thing a non-zsh user actually needs today is `TERAT_SHELL_BIN`, which
keeps their own shell under bare `terat`. It is documented in
`docs/shell-ask-mode-research.md` and nowhere else.

### other research already done

| Topic | Doc |
| --- | --- |
| acpx (headless ACP client) — lessons, and terat defects found | `docs/acpx-review.md` |
| acp-cli — interop with terat, and the session-key lesson | `docs/acp-cli.md`, `docs/acp-cli-lessons.md` |
| Open Interpreter — installer and ACP server lessons | `docs/openinterpreter-review.md` |
| ACP conformance and protocol behaviour | `docs/acp-compatibility.md` |
| Automation, exit codes, headless use | `docs/automation.md` |
| Agent harness quirks | `docs/harnesses.md` |
| Tracing | `docs/tracing.md` |

## The rule for claims

**Falsify before you trust.** From `CONTRIBUTING.md`, and it is the most
important thing in the repo:

1. Make the change.
2. Break the code on purpose.
3. Confirm the claim fails and names the real problem.
4. Restore, confirm green twice.

Nearly every bug that survived a "passing" test here was a test that could not
fail. **This already happened once at the suite level:** `test/check.sh:3` was
`fail() { … exit 0; }`, so `RESULT=FAIL` exited zero and CI could never have
caught anything. If you add a gate, check that it can fail.

## Running things

```sh
sh -n terat && zsh -n terat.zsh && sh -n install.sh && sh -n test/check.sh
TERAT_TEST_HOME=/tmp/terat_test sh test/check.sh     # must end RESULT=PASS
```

`TERAT_TEST_HOME` is required — without it the suite refuses to run rather than
touching your own `~/.zshrc`.

For anything protocol-related, drive `sh ./terat acp` directly from the checkout;
it works without being installed. Stub agents with `TERAT_CMD` so runs are
deterministic and free.

## Measured facts that contradict intuition

These were all verified on this machine and cost real time to establish. Do not
"fix" them from memory.

- **Ask mode is a starship prompt, not a terat prompt.** `terat on  main ❯` is
  starship's `$directory` (a folder literally named `terat`) plus `$git_branch`
  defaults. `TERAT_ON` only picks `❯` vs `🟅`.
- **A frame with no trailing newline is dropped** (`terat:429`, `IFS= read -r`
  returns non-zero at EOF). acpx does the same thing *deliberately*.
- **`session/cancel` emits invalid JSON** — `acp_reply` formats `"id":%s`
  unconditionally, producing `"id":,`. A notification must not be answered.
- **A numeric `cwd` is silently accepted** and the turn runs in terat's own
  directory, via `cd "$acp_where" 2>/dev/null || cd .` (`terat:586`).
- **`cwd` validation ignores type but not shape:** `cwd: 12345` is accepted,
  `cwd: {"a":1}` is correctly rejected.

## Tooling gotchas on this machine

- No GNU `timeout`; no `uv`/`uvx`. Time things with `date +%s%N`.
- `starship` needs `PATH=/opt/homebrew/bin:$PATH TERM=xterm-256color`.
- `brew` is at `/opt/homebrew/bin/brew` but is **not** on `PATH` by default.
- Real pty tests must set env **before** `pty.fork` — the child inherits the
  process environment, not a local dict. A prior bug silently installed into the
  real `~/.local/bin` this way.
- fish's init blocks on terminal capability queries, so a naive pty run yields a
  blank transcript. Answer `\x1b[0c`, `\x1b]11;?` and `\x1b[6n`.
- nushell on macOS reads `$HOME/Library/Application Support/nushell/config.nu`
  and ignores `XDG_CONFIG_HOME`.

## Never

- Never print secrets: `.env` at the repo root, `~/.pi/agent/models.json`,
  `~/.zshrc`.
- Never hand-type `🟅` (U+1F7C5) — emit it from a file or heredoc.
- Do not vendor `refs.local/`, `acp-docs.local/`, or `archive/`. They are
  gitignored on purpose: other people's code, fetched for reading.
