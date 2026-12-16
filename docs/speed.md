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

## What changed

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
  key, and CRLF and a final line without a newline are handled.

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

## What is left

The answer path for a plain fast-acp question no longer forks awk, tail, cat or
fold. The remaining unavoidable process cost is the shell itself and the agent:
starting the agent is the largest part, and a real model call is orders of
magnitude above both.

On this machine a process spawn is about 2.7 ms and `/bin/sh -c :` is about
5.1 ms. A 29.0 ms question cannot become 100x faster: 100x is 0.29 ms, roughly
ten times below one process spawn and twenty times below starting the shell.
The floor is the process model, not terat's shell code. The answer extraction
itself is still one awk for JSON streams, and the private run directory pays one
`mktemp`.

Where the rest of the measured time goes is the agent and the endpoint; a real
model answer in the same setup was in the seconds. The harness, not terat's
parsing, is the wall-clock that matters. See `docs/eza-lessons.md` for the leaf
principle behind that conclusion.

## The gate

`test/check.sh` keeps an instant-answer gate of under **80 ms**, measured by the
same construct as the table (median of five, after a warmup). The suite also
asserts the changes above where they are deterministic (answer precedence, T9
stdin, argv spaces, `.env` precedence, no fold for a short tty answer, one awk
for the thread, host-safe Tab/re-redraw, and the H1 answer) so a regression fails the gate.
