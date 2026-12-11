# Showing actions and thinking after the loader, and error hints

Two separate requests, kept separate because they cost very different amounts:

1. Show the agent's tool calls and thinking above the answer, instead of only a
   spinner then the final text.
2. After a command fails, offer a hint the user accepts with Tab (the autosuggest
   idea). Inside ask mode this is not wanted.

Both are written as additions on top of terat, so the base program stays small.
Nothing here is implemented. Everything below was measured against the current
code and the real event stream.

No middle dots and no em dashes are used in this document.

## Why nothing shows today

The agent's output is buffered to a file, not streamed to the screen:

```sh
} | run_harness >"$tmp" 2>"$tmp.err" &
```

and the extracting awk keeps exactly one thing:

```awk
/"type":"message_end"/ && /"role":"assistant"/ { ... if (text != "") last = text }
END { ... else if (last != "") printf "%s\n", last }
```

Proof, with a stub agent emitting thinking plus a tool call plus a final text
block:

```
$ TERAT_CMD=./fakepi.sh terat -- 'what happened'
The build passed.
```

The thinking and the tool call produced no output at all. That is by design, not
a bug: the answer is the product, and `$tmp` is only read once the child exits.

The events are on disk the whole time. The watchdog already counts them:

```sh
s=$(grep -c '"type":"tool_execution_start"' "$tmp")
e=$(grep -c '"type":"tool_execution_end"' "$tmp")
[ "${s:-0}" -gt "${e:-0}" ] && tool busy
```

Field names, taken from `terat-trace.awk` which already parses them:

| field | meaning |
| --- | --- |
| `type` | `tool_execution_start` / `tool_execution_end` |
| `toolCallId` | joins a start to its end |
| `toolName` | `Bash`, and so on |
| `args` | the call arguments |
| `durationMs` | how long it took |
| `isError` | whether it failed |

Text arrives as `"type":"text","text":"..."` inside `message_end`, and error
events carry `"type":"error"` with `message`.

## Part one: actions after the loader

### The cheap version, no new code paths

The spinner already redraws about ten frames a second and already owns the line
under the prompt. Let it read the tail of `$tmp` as it runs and draw one extra
line per new tool event. This reuses the existing loop, so there is no second
watcher and no new process:

```sh
# inside spin(), which already polls every 0.1s
spin_tools() {
	[ -s "$tmp" ] || return 0
	awk '
		/"type":"tool_execution_start"/ {
			name = ""; rest = $0
			if ((i = index(rest, "\"toolName\":\"")) > 0) {
				rest = substr(rest, i + 12)
				while (substr(rest, 1, 1) != "\"") { name = name substr(rest, 1, 1); rest = substr(rest, 2) }
			}
			if (name != "") print name
		}
	' "$tmp" | tail -n 3
}
```

Then the spinner draws `⠸ Bash`, `⠸ Bash, Read` and so on, on the same line it
already owns. The cost is one `awk` per tick over a file that stays small for a
short question, and it can be gated behind `TERAT_ACTIONS=1` so the default
stays exactly as it is now.

Choosing between one line and a scrolling list:

- One line, rewritten: cheapest, no new lines on screen, loses history.
- Last three lines: closer to the screenshot, needs three lines reserved under
  the prompt, and every option below becomes about cursor arithmetic.

The screenshot shows a full transcript of thirteen entries. That is a different
product from a one question tool, and it needs the answer written into a scrolling
region rather than a single repaint. That is the expensive version.

### The expensive version, and why not to build it yet

To keep the list on screen after the answer, the list has to be printed to the
terminal before the answer, and the answer has to be printed below it. Today the
answer is produced by `terat` writing to stdout once, under a prompt it does not
own. Printing a growing block above the prompt means repainting the prompt after
each update, which is exactly the `reset-prompt` erasing problem already tracked
in this repo: `reset-prompt` repaints from the start of the line and emits erase to
end of screen, and the answer, the `!ls` last row and the mid line hole all came
from that one behaviour.

So: build the one line version first. It reuses the spinner, adds no repaint, and
no cursor movement. Decide about a transcript after that is working.

### Thinking, specifically

Thinking is delivered as its own event, so it is available the same way. Two
cautions:

- It is long, and it arrives token by token in a stream of chunks. Drawing it
  live means the spinner line keeps being overwritten by a paragraph, which
  fights the spinner for the same row.
- It is the least useful thing to show by default. A one line summary is
  reasonable. A full paragraph is not, unless the user asks for it.

A safe shape: count the thinking chunks and show `⠸ thinking` while they are
arriving, without the text. That is honest, costs almost nothing, and cannot
overflow the line.

## Part two: error hints, accepted with Tab

### The foundation already exists

`precmd` receives the exit status and currently throws it away after logging:

```zsh
_terat_rc() {
	local rc=$?
	_terat_capture_off
	(( _terat_pending && rc )) && print -r -- "exit: $rc" >>"$TERAT_THREAD"
	...
}
```

So detecting failure needs no new hook. Only the hint and the key are new.

### The hint mechanism, measured

zsh already has the right primitive, and it is the same one zsh-autosuggestions
uses: set `POSTDISPLAY` and the text appears after the cursor without entering the
buffer. Verified with a minimal widget:

```zsh
_sug=""
_arm() { _sug=" --no-verify"; POSTDISPLAY="  ⇥ accept"; zle -R }
_yes() {
	if [[ -n $POSTDISPLAY ]]; then
		BUFFER="${BUFFER}${_sug}"; CURSOR=${#BUFFER}; POSTDISPLAY=; _sug=""; zle -R
		return 0
	fi
	return 1
}
zle -N _arm; zle -N _yes
bindkey '^I' _yes
```

Result, driven through a real pty:

```
armed     : <<P>> git commit  ⇥ accept
after Tab : <<P>> git commit --no-verify
```

So the whole feature is: compose a string, set `POSTDISPLAY`, bind Tab to accept
it, and clear it on the next command. No redraw, no cursor maths, no new process.

### How Warp actually does it, read from its source

There is a full Warp checkout on this machine at `refs.local/warp` (441 MB,
`fdb20a1`), and the correction feature is **not** in it. Grepping all 82 crates
for `correct_command(` returns zero hits. The feature lives in a separate MIT
licensed crate, `warpdotdev/command-corrections`, pinned by git revision at
`refs.local/warp/Cargo.toml:140`.

That crate is the whole answer, and it is smaller and more boring than expected:

- **52 hand written rules** at the pinned revision (counted from the tree at
  `eae08c8`, not just `main`), one file each, grouped by command: `git/`, `brew/`,
  `cd/`, `cargo/`, `docker/`, `grep/`, `ls/`, `mkdir/`, `sudo/`, `yarn/`,
  `python/`, `cp/`, `cat/`, plus a `generic/` group.
- **No model call.** Every correction is a deterministic string rewrite. The
  crate says it is "heavily inspired by The Fuck", the Python tool of the same
  design.
- It exposes one function:

```rust
pub fn correct_command(
    command: Command,
    session_metadata: &SessionMetadata,
    ignored_rules: impl IntoIterator<Item = RuleId>,
) -> Vec<Correction>
```

A rule is two methods, and they are the entire contract:

```rust
fn matches(&self, command: &Command, session: &SessionMetadata) -> bool;
fn generate_command_corrections<'a>(&self, command: &'a Command, session: &'a SessionMetadata)
    -> Option<Vec<RuleCorrection<'a>>>;
```

The real `mkdir` rule, in full, is the shape of all of them:

```rust
fn matches(&self, command: &Command, _: &SessionMetadata) -> bool {
    command.lowercase_output().contains("no such file or directory")
        && !command.input_parts().contains(&"-p".to_owned())
}
fn generate_command_corrections<'a>(&self, command: &'a Command, _: &'a SessionMetadata)
    -> Option<Vec<RuleCorrection<'a>>> {
    let mut new_command = command.input_parts().to_vec();
    new_command.insert(1, "-p".to_owned());
    Some(vec![new_command.into()])
}
```

Matching is by **output substring plus exit code**, not by parsing the shell.
That is why it is portable and why it never needs a model.

Two details worth copying exactly:

- **Exit code 127 means command not found**, and that unlocks a whole class of
  rules. Warp also treats **130 (Ctrl-C) and 141 (SIGPIPE, the pager case) as
  success**, so closing `git log` never triggers a correction.
- **Fuzzy matching is `difflib::get_close_matches` with a 0.6 ratio cutoff**, and
  the history rule raises it to 0.9 on purpose, with the comment "we don't want
  the history rule to be spammy".

Corrections compose, which is how `mkdir -p foo && cd foo` appears:

```rust
enum RuleCorrection<'a> {
    Command(Cow<'a, str>),
    CommandParts(Vec<Cow<'a, str>>),   // shell-escaped per part
    And(Box<..>, Box<..>),              // a && b
    IfAThenB(Box<..>, Box<..>),         // old PowerShell: a; if ($?) { b }
}
```

`CommandParts` exists so quoting is correct: `git commit -m "best fix"` keeps
`best fix` as one part instead of re-splitting it.

`SessionMetadata` is what makes rules smart without a model. It carries
`aliases`, `builtins`, `functions`, `executables`, `history` (command, exit code,
pwd), `git_branches`, shell, shell version and platform. `is_top_level_command`
is how a rule knows the typo was not a real binary.

### Why it stays in normal mode and Tab accepts it

This answers the actual question, and it is confirmed by Warp's own integration
test, `test_command_corrections` at `crates/integration/src/test.rs:5245`. It
types a failing command, then asserts:

```rust
async_assert_eq!(
    editor_view.current_autosuggestion_text(),
    Some("cd foo/bar"),
    "autosuggestion for command correction was not populated"
)
```

It reads `current_autosuggestion_text`, which is **the ordinary autosuggestion
channel**, not a popup or a new chat surface. There is no `SuggestionPopup` and
no `accept_suggestion` anywhere in the checkout. The corrected command is written
into the same ghost text slot that history completion uses, so Tab already means
"accept it", and the prompt never leaves normal mode.

That is the whole trick, and it is the same mechanism this document already
verified for terat: `POSTDISPLAY` plus a Tab widget. Warp is not doing anything
terat cannot do. The difference is only where the string comes from.

### What terat should copy

A rule engine in `sh`, not an agent call. `_terat_rc` already holds the exit code
and the captured output, which is exactly `Command { input, output, exit_code }`:

```zsh
_terat_rc() {
	local rc=$?
	# rc plus the tail of $TERAT_RAW is a Command in Warp's sense
	...
}
```

So the port is a `case` on the top-level command, a `case` on the exit code, and
a grep of the captured output. Rules chosen for a terminal tool:

| trigger | correction |
| --- | --- |
| exit 127, first word matches a known command at 0.6 or better | the intended command |
| output has `No such file or directory`, `mkdir` without `-p` | add `-p` |
| output has no such directory, `cd` into a missing path | `mkdir -p` then `cd` |
| `grep` with no `-r` on a directory | add `-r` |
| `cat` on a directory | suggest `ls` |
| `git push` with no upstream | `git push --set-upstream origin <branch>` |
| `git push` rejected as non fast forward | suggest `git pull --rebase` |
| `sudo` command failing with permission denied | drop the `sudo` |

Rules are about 10 lines of shell each. Twenty rules is 200 lines, covers what
people hit, and needs no network, no model, no latency, and nothing to keep in
sync.

Ordering must match Warp's, because that ordering is what makes the feature feel
right:

1. Command specific rules before generic ones.
2. Within a group, declaration order.
3. At most one correction per group.
4. Drop a correction identical to what was typed.
5. De-duplicate by the resulting command string.

Copy the strictness knob too: Warp's history rule uses a 0.9 cutoff because a
loose one makes the prompt spam. A wrong suggestion in the ghost text slot is
worse than no suggestion, because Tab commits it blind.

### What not to copy

- **Do not call the agent for this.** Warp does not, and that is why the
  suggestion is instant. An agent call is tens of seconds and turns a reflex into
  a wait, which defeats the point of staying in the prompt.
- **Do not build a picker.** Warp returns `Vec<Correction>` but presents it in the
  autosuggestion slot, one at a time. A menu needs a key, a redraw and a focus
  model, and it abandons the thing that makes this good.

An agent backed hint is still reasonable, but as a separate thing behind an
explicit key, not as the default path.

### Interaction with ask mode, as requested

Inside ask mode the hint must not appear. `_terat_plugins()` already flips exactly
these variables on mode entry:

```zsh
ZSH_AUTOSUGGEST_STRATEGY=()
POSTDISPLAY=
```

`POSTDISPLAY` is already cleared on entering the mode, so a hint that is set at
`precmd` time disappears the moment the user types `@@`. Measured, with the hint
armed on an empty line:

```
armed on empty line : /tmp/sug ❯   ⇥ accept
after @@            : /tmp/sug 🟅
```

That is the correct behaviour and it needs no extra code. One caveat from the
same test: with text already in the buffer (`git commit`), typing `@@` appends
and the hint stays until the line is consumed. So the hint must be cleared
whenever the buffer is edited, not only on mode entry. Binding a widget that
clears `POSTDISPLAY` on any buffer change is the reliable way, and it is the same
thing zsh-autosuggestions has to do.

The hint should also be cleared on leaving the mode, so a stale suggestion does
not appear in front of a new line.

Two specific traps, both already solved elsewhere in the codebase:

- Tab must not break the suggestion plugin. If the plugin is active, Tab is
  already bound by it. The accept widget must detach and re bind rather than
  fight it, the same way `_terat_plugins` saves and restores
  `ZSH_AUTOSUGGEST_STRATEGY` instead of assuming it owns it.
- The hint must not survive the command. Clear it in `preexec`, not `precmd`, or
  a stale hint appears over a line that has already run.

## How this stays on top of terat

The base program is one `sh` script and one zsh file. Neither should grow a
plugin loader for this. Two options, both small:

**Option A, a second file sourced by the zsh file.** The installer already puts
`terat.zsh` in `$HOME/.local/bin`, so an optional `terat-extras.zsh` next to it
costs one guarded line:

```zsh
[[ -r ${${(%):-%x}:h}/terat-extras.zsh ]] && source ${${(%):-%x}:h}/terat-extras.zsh
```

`${(%):-%x}` is the currently sourced file, so this resolves relative to wherever
terat.zsh actually lives, and it is a no op when the file is absent. The base
stays byte for byte what it is today.

**Option B, hooks with no file at all.** Have `terat.zsh` call a function if it
exists:

```zsh
(( $+functions[_terat_on_action] )) && _terat_on_action "$@"
```

That is one line at each of three places, the spinner tick, `precmd` after a
failure, and mode entry. Anyone can define the function from their own `zshrc`
without touching the installed file, and a user who never defines it sees no
change at all.

Option B is the better fit for the stated goal. It is additive, it cannot break
the base, and it needs no new installed file and no installer change. The cost is
that a user has to write the hook themselves, which is the price of keeping the
base minimal.

For the actions part specifically, there is a third path that needs no hook at
all: make `TERAT_ACTIONS=1` a documented environment variable that turns on the
awk in the spinner. One `if`, no extension mechanism, nothing to maintain.

## Effort, estimated against this codebase

| piece | size | risk |
| --- | --- | --- |
| one line action display in spinner | about 20 lines | low, reuse of existing loop |
| thinking indicator without text | about 5 lines | low |
| `POSTDISPLAY` hint plus Tab accept | about 30 lines | medium, key ownership |
| rule engine core: command, exit code, output, ordering | about 60 lines | low, all local |
| twenty correction rules at 10 lines each | about 200 lines | low, one test per rule |
| fuzzy match for exit 127 | about 25 lines, no difflib in `sh` | medium, a hand rolled trigram distance |
| learn pairs from failures | about 40 lines plus a file | medium, file format |
| ask the agent on failure | one call site | low, but slow by nature |
| full transcript above the answer | unbounded | high, this is the repaint problem |

## What to build first

The one line action display, behind an environment flag, and the hint with a
static table. Both reuse machinery that already exists and is already tested:
the spinner loop and `_terat_plugins` save and restore. Neither needs a repaint,
which is where every display bug in this repo has come from.

The transcript in the screenshot is a bigger product than terat is, and it
collides directly with the erase defect documented in `clear-and-capture.md`. It
should not be attempted before that defect is fixed and has a gate.

## Verification notes

Everything claimed above was run or read from source, not assumed:

- A stub agent emitting `thinking`, `tool_use`, `tool_result` and `message_end`
  produced only the final text, which is the evidence that the events are dropped.
- `POSTDISPLAY` was set from a widget in a real pty and rendered after the cursor.
- Tab, bound to `^I` with a widget, replaced the buffer with the accepted text.
- The field names come from `terat-trace.awk`, which parses the same stream, and
  from `tool_busy`, which counts the same events.
- The `⇥` character was written from a heredoc, never typed by hand.
- **Warp's architecture was read from the real checkout at `refs.local/warp`,
  `fdb20a1`, 82 crates**, and from the public `warpdotdev/command-corrections`
  crate it pins at `Cargo.toml:140`. The rule count, the `correct_command`
  signature, the `RuleCorrection` enum, the `mkdir` rule body, the 0.6 and 0.9
  cutoffs, the exit codes 127/130/141, and the `SessionMetadata` fields are all
  quoted from that source.
- The claim that it stays in normal mode comes from Warp's own integration test
  asserting `current_autosuggestion_text()`, which is the ordinary
  autosuggestion channel. A full tree scan for `SuggestionPopup` and
  `accept_suggestion` returned zero files, which is the evidence there is no
  separate surface.
- One correction to an earlier draft of this document: I first wrote that the
  hint could come from a static table, memory, or an agent call, and presented
  the agent call as the interesting option. Reading Warp's source shows the
  opposite: no model is involved at all, and the value is entirely in the rule
  table and the instant response. The section was rewritten accordingly.
