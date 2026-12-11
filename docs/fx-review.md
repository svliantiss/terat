# fx: what a 1.3 million line agent gets right, and the five things terat should take

Reviewed checkout: `refs.local/fx`, commit `b560135f12bda7b2a0fe0435f10da28162ae0271`,
2026-12-08. Fetched from `https://github.com/vercel-labs/fx`. It is a Zig program,
not a shell program, so nothing here can be copied as code. What transfers is
design, and the parts of the design that are shell scripts.

`refs.local/` is gitignored, so this checkout will not be committed. Every snippet
below is quoted from it verbatim, with its file and line.

## What fx is

One native binary, no runtime, no third party dependencies. `build.zig.zon`:

```
.name = .fx,
.version = "0.0.0",
.dependencies = .{},
.minimum_zig_version = "0.17.1",
```

That empty `.dependencies = .{}` is the first real lesson and it is the same
constraint terat already holds itself to. A 1.3 million line program with 199
test files and zero dependencies proves the "no package manager" rule is not a
hobbyist limit.

Its shape:

| Module | Files | Lines |
| --- | --- | --- |
| `src/core/` | 738 | 915,221 |
| `src/ui/` | 99 | 193,767 |
| `src/gateway/` | 41 | 44,479 |
| `src/acp/` | 17 | 32,734 |
| `src/tools/` | 26 | 28,842 |
| `src/mcp/` | 33 | 24,795 |
| `src/builtins/` | 15 | 19,424 |
| `src/usage/` | 7 | 6,211 |
| `src/hooks/` | 10 | 5,278 |
| `src/protocol/` | 1 | 1,301 |

Total `src/`: 1,293,207 lines.

Three things it does that terat does, or wants to do, are worth studying closely:
it runs commands in the user's shell without paying startup cost, it exposes a
one-shot JSON mode for scripts, and it speaks ACP. All three have lessons.

## Lesson 1: run the startup files once, not once per command

This is the single most valuable thing in the repository for terat.

fx runs shell commands in the user's real shell, with aliases, functions, and
`PATH`. Doing that naively costs a full `.zshrc` load per command. fx loads it
once per process and reuses the result. The module is
`src/core/terminal/shell_snapshot.zig`, and its header states the contract:

```
//! The first captured `user` profile command in a process runs the login
//! shell once and captures its exported environment plus a replay of its
//! aliases, functions, and selected options. Later commands start a clean
//! shell restored from that snapshot, so startup files run once per process
//! instead of once per command. A changed startup file or an explicit reload
//! marks the snapshot dirty: the next command recaptures it, and the approval
//! epoch advances so remembered shell approvals stop matching.
```

The capture is a shell script, `src/core/terminal/capture_zsh_script.txt`, all
27 lines of it. Read it carefully, because every line is a bug someone already
hit:

```sh
{
\builtin zmodload zsh/parameter 2>/dev/null
\builtin printf 'FXSNAP:@NONCE@:ENV\0'
/usr/bin/env -0
\builtin printf 'FXSNAP:@NONCE@:NAMES\0'
\builtin printf '%s\0' ${(k)aliases} ${(k)galiases} ${(k)saliases} ${(k)functions}
\builtin printf 'FXSNAP:@NONCE@:REPLAY\0'
\builtin print -r -- '\builtin unalias -a; \builtin unalias -as'
\builtin typeset -p fpath
for __fx_snapshot_name in ${(ko)functions}; do
  case $__fx_snapshot_name in (prompt_*|__fx_snapshot_*) continue;; esac
  if [[ $__fx_snapshot_name == _* ]]; then
    __fx_snapshot_file=${functions_source[$__fx_snapshot_name]-}
    if [[ -z $__fx_snapshot_file || ${__fx_snapshot_file:t} == "$__fx_snapshot_name" ]]; then continue; fi
  fi
  \builtin functions -- $__fx_snapshot_name
done
\builtin alias -L
\builtin alias -sL
for __fx_snapshot_name in extendedglob globdots nullglob nomatch kshglob shglob \
    globstarshort bareglobqual caseglob numericglobsort rcexpandparam shwordsplit \
    ksharrays magicequalsubst braceccl rcquotes shortloops cshnullglob globsubst; do
  if [[ -o $__fx_snapshot_name ]]; then
    \builtin print -r -- "\\builtin setopt $__fx_snapshot_name"
  else
    \builtin print -r -- "\\builtin unsetopt $__fx_snapshot_name"
  fi
done
\builtin printf '\0FXSNAP:@NONCE@:END\0'
} 2>/dev/null
```

Seven techniques in 27 lines. Each is worth naming:

**A nonce in every marker.** The marker is `FXSNAP:<nonce>:ENV`, where the nonce
is 16 random bytes hex encoded, generated per capture
(`shell_snapshot.zig:929-931`). Without it, anything your `.zshrc` prints can be
mistaken for the payload. Any tool that parses output from a shell it did not
control needs this. The parser rejects a captured payload that lacks the
markers rather than guessing.

**NUL as the field separator, not newline.** `printf '%s\0'` and `env -0`. An
alias or a function body can contain newlines, so a line-delimited format is
ambiguous. `/usr/bin/env -0` is spelled with the absolute path so an `env`
function in the user's rc cannot intercept it.

**`\builtin` everywhere.** Every internal call is prefixed with a backslash,
which defeats alias expansion, plus `builtin`, which defeats a user function
replacing the command. A user with `alias printf=...` or a `functions` wrapper
cannot break the capture. This is exactly the class of bug terat is exposed to,
because `terat.zsh` calls plain command names.

**Skip completion functions, keep helpers.** `_`-prefixed functions are
completions, often a thousand of them, never used by a command. But blanket
skipping would drop a `_helper` a startup file genuinely defines (the comment
names one a `pnpm` wrapper calls). The test is `functions_source`: skip a `_`
function only when its source is missing or its filename equals the function
name, which is what autoloaded completion files look like.

**Clear aliases before replaying them.** The replay begins
`unalias -a; unalias -as`. The comment above the script explains why and it is a
subtle one: zsh ships default aliases such as `run-help`, and Debian's global
zshrc redefines `run-help` as a function. Replaying `run-help () {` while the
alias still exists is a parse error that aborts the whole replay.

**Capture the options, not just the names.** `extendedglob`, `nullglob`,
`nomatch` and friends change what a glob means. A snapshot that restores
functions but not options runs a different command than the user would.
`\\builtin setopt` inside a single-quoted `print -r --` is doubled precisely
because the replay is evaluated later.

**Only fingerprint what zsh actually reads.** From `shell_snapshot.zig:109-115`:

```
const zsh_user_files_src = [_][]const u8{ ".zshenv", ".zprofile", ".zshrc", ".zlogin" };
const zsh_system_files_src = [_][]const u8{
    "/etc/zshenv",     "/etc/zprofile",     "/etc/zshrc",     "/etc/zlogin",
    "/etc/zsh/zshenv", "/etc/zsh/zprofile", "/etc/zsh/zshrc", "/etc/zsh/zlogin",
};
const bash_user_files_src = [_][]const u8{ ".bash_profile", ".bash_login", ".profile", ".bashrc" };
const bash_system_files_src = [_][]const u8{ "/etc/profile", "/etc/bash.bashrc", "/etc/bashrc" };
```

Staleness is decided by inode, size, mtime and ctime, not mtime alone
(`Stamp.eql`). A rewrite that preserves mtime, which `git checkout` can do, still
invalidates. And `max_user_dirs = 3`, with the comment: zsh reads user files from
an inherited `ZDOTDIR`, from `HOME`, and from a `ZDOTDIR` the startup files
themselves set. A tool that only fingerprints `$HOME/.zshrc` misses two thirds
of that.

**Why it is a template in a compressed blob.** The script is stored with
`@embedFile` and inflated from a raw-deflate cold blob on first use
(`src/core/shared/cold_blob.zig`), into static `.bss` storage. Text that is only
needed on the slow path does not cost binary size on the fast path. That is a
general technique for a program with a hard size budget.

**What this means for terat.** terat currently starts a fresh shell per command
and pays the `.zshrc` cost every time. That is correct and simple, and for a
one-shot question per invocation it is not a problem, because terat's process
lives for exactly one command. The lesson does not transfer as an optimisation.
It transfers as a **diagnostic and a design constraint**: if terat ever runs more
than one command per process, the snapshot approach is the known-good design, and
the 27 line script above is a complete reference implementation. Second, the
`\builtin` discipline and the nonce are worth adopting even for a single capture.
Third, the `ZDOTDIR` insight matters today, because `terat.zsh` assumes
`$HOME/.zshrc` and the machine may not be laid out that way.

## Lesson 2: per-subcommand startup configuration, and a budget that enforces it

fx guarantees `fx`, `fx help`, `fx status --json`, `fx background --json` and
`fx sessions --json` each complete within 2 ms on Linux. The budget lives in
`benchmarks/check_budgets.py`:

```
LINUX_BUDGETS = {
    "fx (startup)": 0.002,
    "fx help": 0.002,
    "fx status --json": 0.002,
    "fx background --json": 0.002,
    "fx sessions --json": 0.002,
}
DEFAULT_LINUX_BUDGET = 0.002
```

and CI enforces it with `hyperfine` plus a Python gate. Measured with `mean`,
not median (`test_budget_check_uses_raw_mean`), which is the stricter choice.

How the 2 ms is actually achieved is the interesting part, and it is in
`src/main.zig`. Work is deferred per subcommand rather than done globally:

```zig
fn needsFullEntryConfig(args: []const [:0]const u8) bool {
    const command = cli_surface.commandAfterGlobalLaunchArgs(args) orelse return false;
    return std.mem.eql(u8, command, "ask") or
        std.mem.eql(u8, command, "acp") or
        std.mem.eql(u8, command, "pr") or
        std.mem.eql(u8, command, "issue");
}
```

`fx help` never reads a config file. `fx ask` does. That is why one command can
be 2 ms and another can take a second, and it is a deliberate budget decision
rather than an accident of ordering.

**A gate that cannot fail on this machine.** I ran the gate on a deliberately
blown sample, a 500 ms `fx help` against the 2 ms budget:

```
  INFO  fx help                   mean=500.0ms  median=400.0ms  min=300.0ms  (Linux budget: 2ms)

Linux 2ms budget not evaluated on Darwin; raw local means are informational
exit: 0
```

Exit code 0. `benchmarks/check_budgets.py:20-22` is
`if system_name != "Linux": return None`, so on macOS the gate prints an
informational line and passes regardless. This is documented in the CI comment
("The 60 ms per-call median budget is provisional, set from local macOS runs"),
and the gate's own unit tests pass (`python3 benchmarks/check_budgets_test.py`
runs 4 tests, OK), including `test_missing_results_fail`.

So: the discipline is real and the gate is real, but if you copy this pattern,
know that a budget that silently does not apply on your development machine is
half a gate. terat's suite exists precisely to avoid that failure mode, which is
the `fail() { ... exit 0; }` bug recorded in `AGENTS.md`. The lesson is to check
the gate can fail on the platform where you develop, not only in CI.

## Lesson 3: a JSON contract for one-shot mode, with exit codes that mean something

`fx ask --json` is the direct analogue of `terat`'s core use, one question from a
script. The envelope, from `src/core/cli/cli_ask.zig:5563`:

```zig
fn writeFinalJsonFields(writer: *std.Io.Writer, result: PromptRunResult) !void {
    try writer.writeAll("\"output\":");
    try text_utils.writeJsonCompact(result.assistant_output, writer);
    try writer.writeAll(",\"final_output\":");
    try text_utils.writeJsonCompact(result.final_output, writer);
    try writer.print(",\"exit_code\":{d}", .{result.exit_code});
    try writer.writeAll(",\"model\":");
    ...
    try writer.writeAll(",\"session_id\":");
    ...
    try writer.print(",\"steps\":{d}", .{result.step_count});
    try writer.writeAll(",\"tool_calls\":[");
```

Two output fields, and the distinction is documented rather than accidental
(`cli_ask.zig:445-451`):

* `output` is the assistant's raw text.
* `final_output` is the clean final answer, and the doc comment says it "never
  includes display-only text" while `final_source` keeps the Markdown intact.
* `exit_code` is **inside the JSON as well as** the process exit status. A
  consumer does not have to choose between parsing stdout and checking `$?`.

That third point is the one worth stealing. terat's `--json`-style output, if it
ever grows one, should carry its own status field so a pipeline that loses `$?`
(anything through `tee`, a subshell, or `$(...)` in some shells) still knows what
happened.

Exit codes are specific rather than binary:

```
const headless_interrupt_exit_code: u8 = 130;   // cli_ask.zig:144
```

and `output_terminal_hung_up` ends the run with `error.TerminalHungUp`, which
exits 129 (`cli_ask.zig:455`). 130 is SIGINT by convention, 129 is SIGHUP, and
125 is used in the bootstrap for a failure to start.

There is also an explicit notion of a **partial** result, which most tools get
wrong. `cli_ask.zig:482-484`:

```zig
fn isPartial(self: PromptRunResult) bool {
    return self.exit_code != 0 and self.has_model_output and self.final_output.len == 0;
}
```

A run that produced model output but no final answer is its own state, neither
success nor plain failure. terat has the same situation, an answer that streams
and then dies, and it currently has no name for it.

**What terat should take:** a `--json` mode with `exit_code` duplicated inside
the payload, and a named partial state. The implementation in shell is small: the
answer is already in a variable, and the exit status is already known.

**What terat should not take:** the size of it. This `cli_ask.zig` is 13,345
lines for one subcommand. terat's entire program is smaller than that file's
first thousand lines. The lesson is the contract, not the code.

## Lesson 4: `cwd` is validated, and terat does not

This is the one finding that is a concrete bug in terat, found by contrast.

`src/acp/workspace_binding.zig` is 135 lines whose only job is to decide whether
the `cwd` a client named is usable, before anything changes:

```zig
pub const PrepareError = Allocator.Error || error{
    InvalidParams,
    InvalidCwd,
    CwdNotAbsolute,
    CwdUnavailable,
    WorkspaceSettingsUnavailable,
};
```

and the check itself:

```zig
if (cwd == .null) return null;
if (cwd != .string) return error.InvalidCwd;
if (!std.Io.Dir.path.isAbsolute(cwd.string)) return error.CwdNotAbsolute;

const root = io_mod.realpathAlloc(alloc, cwd.string) catch |err| switch (err) {
    error.OutOfMemory => return error.OutOfMemory,
    else => return error.CwdUnavailable,
};
```

Four distinct checks: it must be a string, it must be absolute, it must resolve,
and it must open as a directory. Each gets its own error, and each error has a
human sentence (`cwd must be a string`, `cwd must be an absolute path`,
`cwd must name an existing directory`).

There is also a staging design worth noting. `prepare` returns a `Binding` and
nothing on the server changes until `commit` is called, so "a rejected request
leaves the active session untouched" (the module header). A half-applied session
is not a possible state.

Now the contrast. terat's `session/new`, `terat:726-734`:

```sh
session/new)
    acp_where=$(acp_get cwd "$acp_line")
    if [ -z "$acp_where" ]; then
        acp_error "$acp_id" -32602 'session/new needs a cwd'
        continue
    fi
```

Only emptiness is checked. I ran both bad cases against the real program:

```
$ printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":12345,"mcpServers":[]}}' | sh ./terat acp
{"jsonrpc":"2.0","id":2,"result":{"sessionId":"sess_1", ...}}

$ printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"/nonexistent-dir-xyz","mcpServers":[]}}' | sh ./terat acp
{"jsonrpc":"2.0","id":3,"result":{"sessionId":"sess_2", ...}}
```

Both succeed. A numeric `cwd` gets a session, and the turn then runs in terat's
own directory because `terat:864` is `cd "$acp_where" 2>/dev/null || cd .`. A
directory that does not exist also gets a session. A client is told it has a
session bound to a workspace, and it does not.

This is already recorded in `AGENTS.md` as a measured fact. The value fx adds is
the exact shape of the fix: reject non-string, reject relative, reject
non-existent, each with its own message, before the session exists.

## Lesson 5: the gates run against the gates

Beyond the budget gate's own tests, two patterns recur.

**The test suite is a gate with a test that it can fail.** `test_missing_results_fail`
runs the checker with no inputs and asserts return code 1, not 0. That is the
same class of bug as terat's `fail() { ... exit 0; }`, and fx closed it the same
way: by asserting the failure path.

**Binary size has a budget and a report.** `.github/workflows/binary-size.yml`
compares the release binary against the base commit with
`--warning-bytes 52429` (51 KiB) and annotates notable growth. It is a warning,
not a hard failure, and that is honest: a hard size gate on a 1.3M line program
would be turned off within a month.

**The 60 ms per-call shell budget is admitted to be provisional.** The CI comment
says so. A provisional number stated as provisional is worth more than a
confident number nobody measured.

**The design has a formal model with a built-in mutation switch.** This is the
best answer in the repository to terat's own "if you add a gate, check that it
can fail" rule, and it is worth understanding even though terat will never have
one.

`src/core/terminal/shell_snapshot.zig` ends its header with
`//! TLA+ model: tests/tla/terminal/ShellSnapshot.tla`. That model is 575 lines,
and it contains deliberately broken variants of its own rules:

```
ASSUME Mutation \in {"none", "no_single_flight", "free_while_leased",
                     "stale_grant", "reload_per_command", "notice_repeat",
                     "use_partial", "clear_dirty_late", "keep_broken",
                     "shared_command_epoch", "recheck_restamps",
                     "store_stamps_current", "stamp_at_answer",
                     "record_older_epoch", "auto_without_names",
                     "auto_no_recheck"}
```

Sixteen values, one of which is `"none"`. `"none"` is the real design; each of
the other fifteen switches one rule to the broken version so the model checker
can prove that some invariant notices. The header says so directly:

```
(* `Mutation` enables one deliberately broken rule so TLC can show each     *)
(* invariant detects the defect it exists for. "none" is the design.        *)
```

There are 39 `.cfg` files, roughly one per mutation per scope, and CI downloads
`tla2tools.jar` and runs the models for real
(`.github/workflows/ci.yml:230-239`).

This is the same principle as terat's rule that a gate must be seen to fail, and
it goes one step further: the failure mode is not a test you write alongside the
code, it is a *parameter of the specification*, so a new invariant cannot be
added without a mutation that violates it being expressible.

terat does not need TLA. It already does the cheap version of this, `TERAT_CMD`
stubs and tests that assert non-zero exit. But the idea behind the mutation
switch is transferable and costs nothing: **when you write a check, also write
the input that makes it fail, in the same place.** A gate whose failure case
lives in a different file from the gate is a gate that will drift.

## The one thing terat should deliberately not copy

fx is 1.3 million lines to do what terat does with one shell script. That is not
a criticism, it is a different product: fx embeds a full transcript UI, MCP, a
gateway client for multiple providers, and a JavaScript SDK.

The temptation, after reading this, is to add a session subsystem, a snapshot
cache, and a JSON schema. terat's value is that a person can read the whole
program. Nine of fx's modules are each larger than terat's total.

The honest summary: **take the four ideas, take none of the code.** The `\builtin`
discipline, the nonce-delimited capture, the `cwd` validation, and the
`exit_code`-inside-JSON contract are each a few lines in shell. Everything else
here is the work of a funded team over a year.

## If terat acts on this, in order

1. **Fix `cwd` validation in `terat`'s `session/new`.** It is a real defect, it
   is small, and fx shows the exact three checks. This is the only item here that
   is a bug rather than an opportunity.
2. **Add `\builtin` to the command calls in `terat.zsh`.** An alias in a user's
   `.zshrc` can currently break ask mode, and fx's comment shows this is a bug
   class people hit, not a theoretical one.
3. **Consider a nonce when parsing anything a shell prints.** Only if terat ever
   parses rc output, which today it does not.
4. **Add `exit_code` to any future `--json`.** Cheap now, awkward to retrofit.

Deliberately not on this list: the snapshot cache (wrong shape for a one-shot
program), the auto permission classifier (18,117 lines), and the binary size
budget (terat is a script).

## Reference: where each claim came from

| Claim | File |
| --- | --- |
| Zero dependencies | `build.zig.zon` |
| Snapshot contract | `src/core/terminal/shell_snapshot.zig` (header, 1720 lines) |
| Capture script | `src/core/terminal/capture_zsh_script.txt` (27 lines) |
| Startup file lists | `shell_snapshot.zig:109-115` |
| Nonce generation | `shell_snapshot.zig:929-932` |
| Cold blob inflation | `src/core/shared/cold_blob.zig` |
| 2 ms budgets | `benchmarks/check_budgets.py:9-16` |
| Budget gate is Linux only | `benchmarks/check_budgets.py:20-22`, run: exit 0 on Darwin |
| Deferred config by subcommand | `src/main.zig` `needsFullEntryConfig` |
| Ask JSON envelope | `src/core/cli/cli_ask.zig:5563-5596` (13,345 lines total) |
| Partial result | `src/core/cli/cli_ask.zig:482-484` |
| Exit codes 130/129/125 | `src/core/cli/cli_ask.zig:144`, `:455`, `src/core/terminal/shell_resolver.zig` |
| ACP cwd validation | `src/acp/workspace_binding.zig:20-77` |
| terat cwd accepts anything | `terat:726-734`, measured above |
| rc loads once per 100 calls | `.github/workflows/bench.yml:216` |
| Program Status Protocol | `src/ui/terminal/program_status.zig` (762 lines) |
| Binary size warning | `.github/workflows/binary-size.yml:187-215` |
