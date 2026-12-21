# Speed

What one question costs, what changed on 2026-12-16, and what the remaining
floor is.

The numbers below are measured against the real `fast-acp` binary and its
`examples/fake_model` endpoint, with tracing off, no `.env`, a 485-line thread
fixture and the same machine for both sides. They are not a lab variant: the
new side includes the private run directory and the other lifecycle changes in
this pass. Old is commit `78a3b87`; new is the working tree after the changes
below. Pipe and pty are separate harnesses, 60 interleaved runs each, reported as
medians.

| path | before | after | saved |
| --- | ---: | ---: | ---: |
| terat + fast-acp (pipe) | 33.38 ms | **29.00 ms** | 4.38 ms, 13.1% |
| terat + fast-acp (pty, COLUMNS unset) | 38.38 ms | **33.74 ms** | 4.64 ms, 12.1% |

The zsh wrapper now also exports its live `COLUMNS`; that was measured
separately in the earlier lab runs and was not in this pty harness. The old
"16.17 ms" figure in this file was from a different setup and is not comparable.

The ACP handshake (initialize + session/new + a cancel notification) was
measured separately at 100 interleaved runs each side: **60.43 ms old vs
60.54 ms new**, i.e. unchanged. The ACP changes in this pass are correctness
(no invalid reply to a cancel notification), not a speed claim. The extra
`mktemp` for the private run directory replaces the old ACP `mktemp`; the ACP
scratch uses the run directory itself so there is no extra `mkdir`.

## Second pass: shell activation and the question path

The first table measured `78a3b87` to the working tree before this pass. This
pass starts at the committed tree `65c437e` and compares it with the working
tree after the changes in sections 8-12. The same machine, fake endpoint,
485-line fixture, tracing off, and separate directory trees for both sides.
Question rows are 60 interleaved runs. The shell rows are medians of six
alternating batches of ten fresh pty processes each; a process includes its
exit, so the cleanup after `source` is in the number. The raw row is explicit
`_terat_raw` in an interactive shell, six alternating batches of 20 runs.

| path | before | after | saved |
| --- | ---: | ---: | ---: |
| terat + fast-acp (pipe) | 34.34 ms | **28.53 ms** | 5.81 ms, 16.9% |
| terat + fast-acp (pty, COLUMNS unset) | 40.87 ms | **34.86 ms** | 6.01 ms, 14.7% |
| zsh bare, interactive `-c :` | 8.19 ms | **8.06 ms** | baseline |
| source terat.zsh (capture enabled) | 66.98 ms | **18.85 ms** | 48.13 ms, 71.9% |
| source terat.zsh (`TERAT_RAW=''`) | 24.11 ms | **18.55 ms** | 5.56 ms, 23.1% |
| source terat.zsh + terat-hints.zsh | 72.70 ms | **20.01 ms** | 52.70 ms, 72.5% |
| explicit raw relay setup | 40.31 ms | **19.84 ms** | 20.47 ms, 50.8% |

The old default started the capture relay at source time; the new default does
not, which is the bulk of the 48 ms. The remaining 5.6 ms under `TERAT_RAW=''`
is the `mkdir`, `find`, and two command substitutions that used to run at every
interactive shell start. Hints now add about 1.2 ms over terat.zsh alone, where
they added 5.7 ms. A real question still pays the agent's own startup, which
dominates the table; the startup comparisons here only isolate terat.

## Second-pass changes (8-12)

### 8. Question path cleans up once (2026-12-16)

A private run directory was removed three times on every question: once after
the attachment list, once in `tmp_files`, and again in the EXIT trap. `run_cleanup` is now
idempotent (it clears `run_dir` after the one `rm -rf`), the separate `rm` of
the attachment list is gone, and the measured pipe run went from **34.34 ms to
28.53 ms** and the pty run from **40.87 ms to 34.86 ms**. `test/check.sh` now
shims `rm` and fails if one answer spawns more than one.

### 9. zsh activation does not start capture or spawn at source

Sourcing was 66.98 ms with capture enabled, 24.11 ms with it disabled,
and 72.70 ms with hints. The new path is 18.85 ms, 18.55 ms, and 20.01 ms.

- `_terat_raw` (the pty + `tee` relay) is no longer called at source time. On
  the first normal command, `_terat_raw_ensure` starts it. `terat ...` and TUI
  commands do not need the relay, and the test covers both.
- `mkdir` and `find` are gone from source time. The thread directory is created
  when a command writes to it, and old threads are selected with the glob
  qualifier `(N.mh+48)` so there is no process at all when there is nothing to
  prune.
- `zsh/stat`, `zsh/files`, and `zselect` are loaded on first use. The normal
  startup path no longer loads `zsh/stat`; `zsh/files` loads when `_terat_rm` is
  first needed, including the Tab-binding capture.
- The two source-time command substitutions are gone. `_terat_expand` assigns
  directly, and `_terat_tab_prev` captures `bindkey '^I'` through a temp file
  and `read`, removing the substitution fork.
- The capture relay's own setup also uses the builtins: `_terat_clean`,
  `_terat_grab`, `_terat_raw`, and `_terat_accept` use `_terat_rm`/`_terat_mkdir`
  from `zsh/files`, and polling uses the `zselect` builtin sleep. Explicit relay
  setup went from **40.31 ms to 19.84 ms**. The first normal command pays this
  setup, not every new terminal.

### 10. Hints install loads the hook helper only when it is needed (H2)

`bindkey '^I'` was captured with a command substitution (~1.2 ms at startup);
it now writes to a temp file that `read` consumes and `_terat_rm` removes
(~0.3 ms once `zsh/files` is loaded). `add-zle-hook-widget` was autoloaded and
called on every install, even when the `zle-line-pre-redraw` widget was absent
and there was nothing to chain; that autoload costs about 2 ms. It is
now loaded only when the widget table actually has `zle-line-pre-redraw`
(checked through `zsh/zleparameter`, a microsecond module load); otherwise
`zle -N zle-line-pre-redraw` is bound directly. With a host hook present the
helper path is still used, so syntax highlighting still composes. Hints startup
went from **72.70 ms to 20.01 ms** in the full tree comparison; isolated against
the new terat.zsh, the hints file now adds **about 1.2 ms** instead of **about
5.7 ms**. The existing host-safety test and a new bare-install test both pass.

### 11. The prompt wrapper does not capture starship outside ask mode

`_terat_render` now runs starship directly and prints its output when
`TERAT_MODE` is unset; the old path always did `p=$(starship)` and printed `$p`,
creating a pipe or temp-file capture even when the text was unchanged. This was a
small difference per prompt (about 12.9 to 12.7 ms in a standalone pty
measurement, within variation), so the claim here is only that the capture is
gone and a test asserts starship inherits its caller's stdout. The ask-mode
path still captures the output because it has to substitute `_terat_render`'s
result.

### 12. `!cmd` reads the capture offset without a subshell

The bang path used `local off=$(_terat_bytes)`. `_terat_bytes` sets `REPLY`
and prints nothing, so `off` was always empty (zero) even when the relay file
already had bytes from earlier commands; the restructure had introduced this
subshell, which also removed the builtin benefit.
It now calls `_terat_bytes` and reads `$REPLY`, which keeps the offset correct
without a subshell. The bang-clean pty test now seeds the relay file before `!`
and fails if the new command's output block is missing or if the old marker
reappears in it; it fails on `65c437e` and passes on the working tree.

## First-pass changes (1-7)

### 1. fast-acp gets the prompt on stdin (T9)

`fast-acp -p {}` became `fast-acp -p`. fast-acp already reads the question from
stdin when the argv question is empty, so this removes terat's `prompt=$(cat)`,
the subshell and the argv rewrite. Both pipe and tty output were compared with
the old command; they match. See [harnesses.md](harnesses.md).

### 2. Plain answers are read with shell builtins (T5b)

A harness that speaks plain text used to go through `answer()`'s awk on every
question. The answer path now sets the protocol from the first line at answer
time too, and reads a plain answer with `while read` instead. JSON streams still
use the awk parser. A mixed stream now prefers the parsed structured message
over stray plain lines, which is the correct answer when a harness writes both.

### 3. One awk keeps the last 200 thread lines and cleans them (T3)

`tail -n 200 "$thread" | clean` was two processes. `clean` now reads the file,
keeps a 200-line ring in awk and applies the same DSML filter. The harness input
was byte-compared against the old pipeline on a 500-line thread.

### 4. A short tty answer does not call fold (T8)

The tty print path reads the width from `$COLUMNS`, or takes `stty size`'s
second field with shell expansion instead of `stty | awk`, and only runs
`fold` when a line is actually wider than the terminal. Output was compared for
short, long, multiline, tab and non-ASCII answers at no `COLUMNS`, 40 and 80.

### 5. Non-tty fast-acp waits directly (T1, conditional)

A non-tty fast-acp run has no spinner to draw; its one-shot child exits when the
answer is done, so terat waits on the pid and keeps the watchdog for timeouts.
The other agents keep the poll loop for early endpoint-error stop and pi keeps it
for `agent_settled`. This is deliberately narrower than the lab candidate: the
early-stop test still uses a harness that hangs after `agent_settled`, and a
general direct wait would lose it.

### 6. Architecture changes that cost or save a little

- One private `mktemp -d` run directory owns every temp file, including
  generated provider configs and ACP scratch. It costs one `mktemp` spawn on
  every question; it is included in the new numbers.
- Built-in agents pass paths and model ids through a newline argv file when an
  optional argument is present, so a path with spaces is one argument and a
  model/brace literal does not switch on `{}` mode. `TERAT_CMD` keeps its
  documented word splitting.
- The watchdog has its own change marker, so it and the display loop no longer
  hide each other's changes. Markers are created before the child starts.
- The checkout `.env` is parsed per key; a real environment value wins for that
  key, and CRLF and a final line without a newline are handled. It is opt-in
  since the fourth pass below.

### 7. Hints typo search passes the candidate array directly (H1)

The old path built the known-command list with `print -l | sort -u` in the
caller and piped it through another `print -l | awk` in `_terat_hint_closest`.
The caller now deduplicates the zsh array and passes it in the environment;
`awk` splits it itself, so neither `print` nor `sort` runs. A here-string was
tried first: it avoids the two old processes but creates a temp file, and moving
the array through the environment measured slightly faster still (`awk -v`
cannot carry the newlines). Measured interleaved on this machine (median of 9
batches of 20 runs, `zsh -f`, `gti` against the full name set): the full typo
rule went **18.5 ms → 15.7 ms** with the base PATH (1,416 command names) and
**24.7 ms → 22.2 ms** with Homebrew on PATH (2,221 names). The correction stays
`git status`.

## Third pass: the terminal renders the fast-acp stream (2026-12-18)

The answer path used to wait for the harness to exit. fast-acp was already
streaming chunks to stdout, but terat only printed the parsed answer at the end;
with `TERAT_LIVE=off` nothing was visible until exit. fast-acp now writes a
small framed stream (`L` complete line, `P` partial, `T` tool-turn end, `F`
final end) to `FAST_ACP_FRAMES`, and a tty-only terat loop renders committed
lines above the spinner as they arrive. A tool-turn preamble is retracted on
`T`; the final answer is kept on `F`. Raw stdout remains the answer of record,
and non-tty runs, other agents and `TERAT_CMD` do not set or read frames.

Measured in a 90×24 pty, 6 interleaved runs each, a stub fast-acp that writes
its first complete line at 0.3 s and its second at 1.9 s (so exit is about
2.0 s):

| path (pty, `TERAT_LIVE=off`) | first complete answer line | exit | line before exit |
| --- | ---: | ---: | ---: |
| old `414a908` | 2.00 s (1.98–2.05) | 2.01 s | 0.01 s |
| new working tree | **0.46 s** (0.44–0.47) | 2.07 s | **1.61 s** |

The old run printed the answer only at exit. The new run showed it 1.6 s before
exit at the same total duration, which is the perceived-speed win: the answer
is readable while the harness is still working.

Fast-acp pays for the framed stream only when a terminal client asks for it.
With the instant fake endpoint, 25 interleaved samples of `fast-acp -p q`:
**5.07 ms** median without `FAST_ACP_FRAMES`, **5.27 ms** with it (min 4.61 vs
4.79), a 0.20 ms cost on a tty streaming run; non-tty uses no frames. The
`terat` pty test also asserts the final grid has the header once, both lines
once, and that a tool-turn preamble is not left behind; it fails on the old
terat.

The fast-acp companion change in the same pass reuses one HTTP client across
ACP prompts. The fake endpoint counted **2 connections for 2 prompts** before,
and **1** after; `test/acp.py` asserts one. That removes a client build and a
TCP/TLS handshake from every prompt after the first in an editor session. The
one-shot startup profile is unchanged: `/usr/bin/true` 2.79 ms, `sh -c :`
5.27 ms, fast-acp with the fake endpoint 5.07 ms median. Building at
`opt-level = 3` measured 4.73 ms against 4.79 ms for `z` (noise) while the
binary grew from 2.5 MB to 4.0 MB, so the profile stays `z`.

Where `docs/issues.md` issue 0 stood: “the text arrives at 0.6 s but the
spinner runs to the end.” This pass closes it for the one-shot fast-acp path;
the pty test and the six-run measurement above are the evidence.

## Fourth pass: checkout `.env` is opt-in and output capture is bounded (2026-12-21)

Two costs were paid on paths that did not need them. Both are fixed without
changing the answer or the thread format.

### 13. The checkout `.env` no longer turns tracing on by default

A `.env` next to the checkout used to be loaded on every question, so a
developer's `TERAT_OTLP` turned tracing on for every run from the checkout.
The parse itself is cheap; the tracing it enabled is not: `trace_ask` runs
`od`, `mktemp`, an `awk` trace builder and a detached `curl` per question.
Measured with fast-acp, the fake endpoint and the 485-line thread fixture,
20 interleaved runs each side: **60.1 ms with `.env` loaded vs 30.0 ms with it
ignored** (median), about **30 ms** saved.

`.env` is now read only when `TERAT_ENV_FILE=1` (also `on`, `yes`, `true`).
When opted in, the existing rules still hold: only `TERAT_OTLP` and
`TERAT_OTLP_KEY` are taken, the file is parsed rather than sourced, a real
environment value wins per key, and CRLF plus a last line without a newline
are handled. The zsh loader uses the same opt-in. `test/check.sh` asserts that
both loaders ignore `.env` by default and load it when opted in; the default
check fails on the old code, which printed the file's values.

### 14. Large command output is captured from a bounded tail

`_terat_grab`, the hints failure-output reader, and the `!cmd` path streamed
the whole slice from its capture offset with `tail -c +offset`, then split and
stripped all of it before keeping the last 40 lines. A 5 MB output (80,000
lines) cost, max of 3 runs on this machine:

| helper | old | new |
| --- | ---: | ---: |
| `_terat_grab` | 3,144 ms | **15 ms** |
| `_terat_hint_output` | 215 ms | **8 ms** |
| `!cmd` capture | 792 ms | **15 ms** |

All three now read only the last `TERAT_GRAB_BYTES` (default 65536) with
`tail -c N`, which seeks from the end. If that window has fewer lines than
needed (very long lines), they fall back to the full slice so the selection
stays exact. A bounded window can start mid-line, so that fragment is dropped
before the tail is kept. `_terat_grab` reports `(last N lines)` for a bounded
read and `(last N of M lines)` only for the full-slice fallback. The `!cmd`
path no longer writes a separate `.out` temp file: `_terat_bang_grab` writes
straight to the thread.

`test/check.sh` builds the 5 MB fixture and asserts all three helpers keep the
correct tail under 50 ms, plus a fixture whose bounded window starts
mid-line. Removing either mid-line drop makes the test fail. The old
`_terat_grab` keeps `(last 40 of 80000 lines)` and misses the 50 ms cap.

## What is left

The answer path for a plain fast-acp question no longer forks awk, tail, cat or
fold, and a tty now prints streamed lines while the agent is running. The
remaining unavoidable process cost is the shell itself and the agent: starting
the agent is the largest part, and a real model call is orders of magnitude
above both.

On this machine a process spawn is about 2.7 ms and `/bin/sh -c :` is about
5.1 ms. A 28.5 ms question cannot become 100x faster: 100x is 0.29 ms, roughly
ten times below one process spawn and twenty times below starting the shell.
The floor is the process model, not terat's shell code. The answer extraction
itself is still one awk for JSON streams, and the private run directory pays one
`mktemp`. A newly opened terminal now costs about 18.9 ms to source terat.zsh
(bare zsh is 8.1 ms), and the first normal command in it pays the 19.8 ms relay
setup once rather than at source.

Where the rest of the measured time goes is the agent and the endpoint; a real
model answer in the same setup was in the seconds. The harness, not terat's
parsing, is the wall-clock that matters. See `docs/eza-lessons.md` for the leaf
principle behind that conclusion.

## The gate

`test/check.sh` keeps an instant-answer gate of under **80 ms**, measured by the
same construct as the table (median of five, after a warmup). The suite also
asserts the changes above where they are deterministic (answer precedence, T9
stdin, argv spaces, `.env` opt-in and precedence, no fold for a short tty
answer, one awk for the thread, host-safe Tab/re-redraw, and the H1 answer),
and now also that one answer spawns exactly one `rm`, startup spawns no
`mkdir`/`find`, the relay starts only for a normal command, a bare hints
install does not load the hook helper, the prompt wrapper gives starship the
caller's stdout, the first streamed line appears above the spinner before the
harness exits, a tool turn's preamble is retracted, and 5 MB command output is
kept by a bounded capture in under 50 ms (including a mid-line window start).
A regression fails the gate.
