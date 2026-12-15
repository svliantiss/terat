# te(r)at

> **Terminal At** (`ter` + `@`) · **Terminal Rat** (`te` + `rat`)

Zero-fluff, native `@` shell shortcuts. One gesture, every machine: macOS,
Linux, SSH, Docker, plain `sh`.

```text
   (\_/)
  ( •_•)   te(r)at — Terminal At / Terminal Rat
  / > @    Type @@ to add AI to your terminal
```

**The agent client protocol compatible native terminal experience.**

Your prompt stays exactly as it is — same starship, same path, same colours — and
one character changes: `❯` becomes `✦`. Type `@@`, and the prompt has already
changed: the mode opens on the second at sign, with no Return to remember. Then
type a question instead of a command, read the answer, type another. Your
terminal is the thread. For a single question without entering the mode at all,
type `@ why did that fail?` and Return.

This is real output, not a mock-up. One substitution: the prompt star below is
`✦` (U+2726), because the character terat actually prints, `🟅` (U+1F7C5), only
exists in Unicode 16 — from 2024 — and so is a blank box in most browsers,
including this page. `TERAT_SYMBOL='✦'` gives you the one shown here.

```
✦ why did that build fail?
Pi: Missing semicolon on line 42 of main.c.
✦ !cat main.c
int main(void) {
  return 0
}
✦
MacBookPro%                           ← empty line or Ctrl+C: back to ❯
```

No alternate screen. No redrawn prompt. No TUI. Nothing owns the terminal: the
answer is ordinary stdout and stays in scrollback like any command's output.

## What does terat do?

A native tool for the shell you already use. Ask a question with `terat`, or turn
your current shell into ask mode and stop leaving the terminal:

```sh
terat 'why did that build fail?'      # one question, answer on stdout
terat @screenshot.png 'what is this?' # one question with a file attached
```

Then type `@@` at any prompt, and you are in the mode. It fires on the second at
sign, so nothing is needed after it:

```
~/src/api ❯ @@                       ← fires on the second @: mode is on
~/src/api ✦ why did that build fail? ← typed, then Return asks it
Pi: Missing semicolon on line 42 of main.c.
~/src/api ✦ and how do I fix it?     ← next question, same mode
```

A single `@` with a question after it asks that one question and leaves you in
your shell. It is the form to paste:

```
~/src/api ❯ @ why did that build fail?
Pi: Missing semicolon on line 42 of main.c.
~/src/api ❯                          ← still a shell: no mode entered
```

## Ask mode, in your shell's own editor

`@` is a binding in the line editor you already have. It runs where you
already are.

zsh, where the rest of ask mode lives:

```zsh
terat() { BUFFER='terat '; }
zle -N terat
bindkey '@@' terat
```

bash, whose readline can expand a key sequence into text:

```bash
bind "$(printf '"@@": "terat \n"')"
```

Measured, both of them: the pair fires on the second `@` and needs no Return.

**Three things this costs, said plainly, because the alternative is finding out
at the prompt.**

*A single `@` is delayed.* Both editors wait to see whether a second `@` is
coming, so a plain `@` lands about 0.4 s late. In zsh it measured 0.40-0.43 s; in
bash, 0.4 s while the binding exists and 0.01 s without it. Typing an address
costs that once, at the `@`.

*A `@@` in the middle of a word still fires.* `echo a@@b` becomes `echo a` in
bash, whose readline macros match bytes and know nothing about words.
`me@example.com` is safe there — one `@` never matches. `terat.zsh` binds the
single `@` and only acts when it begins a word, so an address is never touched,
and the same check is what makes `@ Hello` a question rather than a typo.

*Binding extra triggers makes addresses dangerous.* `bindkey '@a'` makes
`me@apple.com` fire and mangle the address. The measured result: `fired=true,
intact=false`. Keep additional chords away from letters that follow an `@`.

### Why not bind `terat acp`?

Because `acp` is a JSON-RPC bridge for a client, not a chat command. It says so
and exits:

```
terat: acp speaks JSON-RPC on stdin, so it is for a client, not a prompt
terat: to ask about acp: terat "what is acp"
```

Bind `terat` (or `terat claude`), not `terat acp`.

### How ACP-compatible is it, actually

Not "fully ACP". It is a **deliberately small ACP agent**, and the number that
matters is the one the conformance kit prints today:

```
1 failed, 68 passed, 81 skipped
```

That run predates the MCP fix below; `ACP-SESSION-004`, the advisory MCP test,
was the one failure. The 81 skips are not passes — 55 of them are the kit
declining to test a capability terat never advertised. Read the pass count as
"correct where it claims to work", not "does what OpenCode does". OpenCode's
`acp` serves session store, fork, resume, permissions, compaction, usage and
child sessions; terat serves six methods:

| Implemented | |
| --- | --- |
| `initialize` | protocol v1, honest capabilities |
| `session/new` | requires `cwd`; offers model + agent selectors |
| `session/prompt` | streams text chunks to one stop reason |
| `session/cancel` | stops the turn, returns `cancelled` |
| `session/set_config_option` | model and agent, validated |
| `session/set_mode` | `ask` |

Everything else is refused with `-32601` rather than faked: no session store
(`load`, `resume`, `list`, `delete`, `close`), no `fs/*`, no `terminal/*`.

`mcpServers` is no longer one of those. It used to be read and dropped, so a
client configured an MCP server, got a valid session, and the agent never
launched it. It now reaches `pi` (through `mcp.json` in a generated
`PI_CODING_AGENT_DIR`) and `claude` (`--mcp-config`); those are the only two of
the seven that accept MCP servers for a single run, and the others get a line on
stderr rather than a silent no-op.

Two limits worth knowing before pointing a client at it:

*A prompt must contain text.* `promptCapabilities` is `{}` — nothing advertised —
and an image-only prompt is rejected, not ignored:

```
{"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"no text content in prompt"}}
```

*It is a bridge, not an agent.* Each turn runs your configured CLI agent (pi,
claude, codex, …) as a subprocess and streams its answer back. terat does not
implement an agent loop of its own, which is why it is a shell script and why the
capability list is short. If you want the full ACP surface, point the client at
`opencode acp`, `claude-agent-acp` or `codex-acp` instead; they are the agents.
terat's ACP exists so a machine that cannot run Node can still be driven by an
ACP client.

## How does terat work?

It drives the coding agents you already have — Pi, Claude Code, Codex, the
DeepSeek Harness, opencode, grok — by name. `terat claude 'q'` asks Claude for one
question; `terat set agent claude` asks Claude from then on:

```sh
terat claude 'why is the build failing?'
terat set agent claude
```

| agent | asked with | images |
|---|---|---|
| `pi` | `pi -p --mode json` (default) | yes |
| `claude` | `claude -p` | yes |
| `codex` | `codex exec --skip-git-repo-check` | yes |
| `opencode` | `opencode run` | yes |
| `grok` | `grok -p {}` | yes |
| `zerostack` | `zerostack -p {}` | yes |
| `dsh` | `dsh --profile headless {}` | yes |
| `fast-acp` | `fast-acp -p {}` | yes |

Four things follow from that, and they are the whole trick:

**It shares the terminal session as context.** Every question carries the working
directory, the files beside you, and the commands already run in this shell — so
"why did that fail" works without you pasting anything.

**`@` goes in from a normal prompt, `!` comes back out.** `@` sends a question
without leaving the shell; `!` runs an ordinary command from inside ask mode, in
*this* shell, so `cd` and exports stick.

**The same engine answers ACP.** `terat acp` speaks the
[Agent Client Protocol](https://agentclientprotocol.com) on stdin, so an editor
can ask what the terminal asks. One engine, two front doors — that is the
"agent client protocol compatible" part.

**Type ahead while it thinks.** A question typed while one is still out is queued
and asked in order as the answers land. Nothing blocks the line:

```
✦ why did that build fail?
✦ and the flaky test?
  queued (1)
✦ ok, fix it then
  queued (2)
Pi: Missing semicolon on line 42 of main.c.
Pi: It sleeps 50ms and asserts a wall clock; CI is slower.
Pi: Added the semicolon and a 200ms tolerance.
```

Leaving ask mode: an empty line, `Ctrl+C`, `Ctrl+X i`, or type `terat` again.

## How should I use terat?

I built terat to make my local and remote shells AI compatible. In practice that
is asking a question over SSH, or inside a container I am inspecting, without
swapping focus or tools — that is my number one daily use.

The bigger win is agentic work and sandboxes: one place to put provider
credentials for every harness at once, so switching between them is one word
instead of editing config in seven formats. I also use it to compare harnesses on
the same task.

### Why should I use terat?

Getting more done quickly. Constantly shifting focus, swapping tools, and
copy-pasting is a real waste of time, and it is worse on a remote box or inside a
container. If you want a small, no-fluff way to ask a question and get back to
work, this is it.

It is deliberately basic and small: a shell script and an awk script, no build, no
runtime, no SDK. You can read all of it in an evening and change it to suit you.

### terat primitives

1. **A simple, native terminal experience.** It has to work like I am used to
   from ten years of coding — whether that is a MacBook, a Raspberry Pi, or a
   server. Your prompt, your colours, your scrollback.
2. **Universally compatible.** The `terat` command works in `sh`, `bash`, `zsh`,
   `fish`, in a container, over SSH. Ask mode is zsh, because holding the line
   through the shell's own editor is what stops it feeling like a TUI.
3. **It just has to work.** Sometimes forgotten in the AI age: I want to ask a
   question, find a file, start a project, read a diagnostic, or have a bad
   command corrected. That should take one line and not a new window.

## Runs where the others do not

A shell script and an awk script. No node, no python, no jq, no SDK.

```dockerfile
FROM alpine:3.20
RUN apk add --no-cache gawk coreutils curl
COPY terat terat-trace.awk /usr/local/bin/
```

```sh
docker build -t terat . && docker run -i --rm \
  -e TERAT_URL=https://router.example/v1 \
  -e TERAT_KEY=sk-... \
  -e TERAT_MODEL=some/model \
  terat acp
```

The three `-e` lines are there because a container has no endpoint configured.
On your own machine you would run `terat set url` and `terat set key` once
instead — see [one key, eight agents](#one-key-eight-agents).

That is the whole image. There is nothing to install and no entrypoint script.

Verified in bare **Alpine (busybox)** and **Debian (dash)**: a full turn
completes, and the conformance suite returns the identical result inside the
container. Works with a read-only `HOME`, and with no `HOME` at all.

## Any agent, not one agent

Six harnesses are wired in by name. It is always the same prompt, whatever
answers:

```sh
terat claude 'why is the build failing?'   # ask claude for one question
terat set agent claude                     # ask claude from now on
```

| agent | asks it with | images |
|---|---|---|
| `pi` | `pi -p --mode json` (default) | yes |
| `claude` | `claude -p` | yes |
| `codex` | `codex exec --skip-git-repo-check` | yes |
| `opencode` | `opencode run` | yes |
| `grok` | `grok -p {}` | yes |
| `zerostack` | `zerostack -p {}` | yes |
| `dsh` | `dsh --profile headless {}` | yes |
| `fast-acp` | `fast-acp -p {}` | yes |

A name beats a command string because each harness takes its endpoint somewhere
else, and getting it wrong fails quietly. `terat set url`/`key`/`model` generates
what each one needs in a temporary directory, so your real `~/.pi`, `~/.codex`,
`~/.config/opencode` and `~/.dsh` are never touched.

**Anything that reads a question on stdin and writes an answer on stdout is an
agent.** Nothing has to be added for it:

```sh
TERAT_CMD='some-agent -p' terat 'why is the build failing?'
```

Adding one of the named kind takes three edits — see
[CONTRIBUTING.md](CONTRIBUTING.md#adding-an-agent).

## Playbooks: one command, a whole flow

There is no `terat run` and no step format. A flow is a shell script, because the
shell already has conditionals, loops, exit codes and `set -e`. Each step is one
`terat` call whose answer is a string:

```sh
#!/bin/sh
set -e                                   # a failed step stops the flow
audit=$(terat 'list the endpoints in src/ and their auth')   # rc 0 or 1
worst=$(terat "which of these is riskiest? $audit")
printf '%s\n' "$worst" > risk.md
```

Measured in a container-shaped environment, which is what makes this work there:

| | |
| --- | --- |
| exit status | `0` answered, `1` agent failed, `1` agent printed nothing |
| so `set -e` stops the flow | yes — the step after a failure does not run |
| `dash` (Alpine's `/bin/sh`) | works |
| no writable `HOME` | works; the thread is skipped, the answer still prints |
| path with only `/usr/bin:/bin` | works; `curl`/`jq`/`node` are not needed |
| env-only config | `TERAT_URL`, `TERAT_KEY`, `TERAT_MODEL` — no settings file |

A multi-line playbook is just a multi-line prompt, newlines intact:

```sh
terat "$(cat release-checks.md)"
```

One rule when you fan out: **give each parallel step its own thread.** Steps that
share a thread append to one file, and interleaved answers land in it in
completion order:

```sh
for svc in api web db; do
  TERAT_THREAD=/tmp/flow.$svc terat "audit $svc" > "$svc.md" &
done
wait
```

Without the per-step thread the file holds all three records woven together.
Sequential steps *should* share one — that is what makes step two know what step
one said.

Skills and playbooks as files work with no extra machinery, because a file on
disk is already how you keep them:

```sh
terat "#skills/release" "$(cat skills/release.md)"
```

`#folder` attaches the directory, `@file` attaches one file.

If a *program* is driving the flow rather than you at a shell, the protocol has
two properties that decide the design: turns are serial, so concurrency is one
process per step, and answers arrive in a single chunk at the end, so a progress
bar cannot be driven from it. [`docs/automation.md`](docs/automation.md) has the
measured numbers and the recipes.

## Any program can ask, too (ACP)

`terat acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com)
on stdin, so an editor can ask the same engine the terminal does:

```sh
terat acp        # JSON-RPC over stdio, for a client
```

This is a second front door, not a layer under the first: `terat 'q'` and
`terat acp` both end up running the same agent CLI. Nothing in your shell flow
goes through the protocol.

It is checked against the official conformance suite, which says **68 passed,
1 failed, 81 skipped**. Those skips are the part to read carefully: 55 of them
are the kit declining to test a capability terat does not advertise, so the
suite proves terat is *correct where it claims to work*, not that it is as
complete as `opencode acp` or `claude-agent-acp`. The one failure was
`ACP-SESSION-004`: an agent *should* connect to MCP servers the client names,
and terat used to read that field and drop it. It is connected now for `pi` and
`claude`, the two that accept MCP servers for a single run. Six methods, a
text-only prompt, one turn at a time — see
[`docs/acp-compatibility.md`](docs/acp-compatibility.md) for what is refused
and why.

## Install

Nothing to build.

```sh
curl -fsSL https://terat.abslm.nl/install.sh | sh && exec zsh
```

One line, nothing to remember afterwards. The `&& exec zsh` is the whole
post-install step: the installer appends a `source` line to `~/.zshrc`, which
the shell running it has already read, so ask mode would not be live until that
shell started again. `exec zsh` replaces it in place, and because `&&` is
evaluated by the parent shell, it replaces *this* tab rather than opening a
shell inside it.

Your working directory, your exported variables and the scrollback all survive
it — measured, not assumed. Drop the `&& exec zsh` and the install still works;
`@` just answers "command not found" until you start a new shell yourself.

That writes `terat` and `terat.zsh` to `~/.local/bin`, adds the `source` lines to
`~/.zshrc`, and tells you if `~/.local/bin` is not on your `PATH`. It prints the
version it installed, so a failed download is visible rather than silent. It also
lists the agents it found — see below.

It also installs the terat hints extension and sources it after everything
else, so tab-to-fix works in the next shell with nothing further to do. If you
would rather not have it:

```sh
curl -fsSL https://terat.abslm.nl/install.sh | TERAT_NO_HINTS=1 sh
```

### One key, eight agents

terat is a wrapper with one credential store. Point it at an endpoint once and it
speaks every agent's native dialect, so you can try seven harnesses, switch
between them mid-investigation, or add an eighth, while managing a single url, key
and model instead of seven config files. Nothing to export per agent, no first-run
wizard:

```sh
terat set url https://router.example/v1
terat set key sk-...
terat set model some/model

terat 'why did that build fail?'      # pi
terat claude 'review this diff'       # same key, Claude's spelling
terat codex  'review this diff'       # same key, Codex's spelling
```

Install it and ask. The installer reports which of the eight agents it found,
because an install that asks for nothing looks unfinished:

```
terat 1.0.0
agents found: pi claude codex opencode grok dsh
one key, eight agents: set it once with terat set key
```

`pi` answers by default. If `pi` is not the one you installed, name another once
(`terat claude '…'`) or make it the default (`terat set agent claude`). If no
agent is found it says so, and `terat` with no arguments still gives you a shell
to install one in.

Setting an endpoint is what turns eight agents into one setup: the same
`url`/`key`/`model` is translated into each agent's native form, so seven
harnesses stay pointed the same way without you editing seven configs. See
[Endpoint, key, model](#endpoint-key-model).

Until you run `terat set`, each agent falls back to its own login, so a fresh
install works immediately. That fallback is a convenience, not the design: the
moment you set a key, that key wins for every agent, and adding a new ACP agent
needs no new credential anywhere but terat.

Prefer to see it first, and to keep the checkout:

```sh
git clone https://github.com/svliantiss/terat
cd terat
mkdir -p ~/.local/bin                            # absent on a fresh machine
ln -sf "$PWD/terat" ~/.local/bin/terat
echo "source $PWD/terat.zsh" >> ~/.zshrc         # ask mode in zsh
```

`~/.local/bin` is on most people's `PATH` already. If `terat` is not found
afterwards, that is why — add it:

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc
```

To remove it again:

```sh
terat uninstall
```

That is the whole thing: it removes the five files from the install directory,
takes its line out of `~/.zshrc`, drops the Ghostty keybind, and comments out the
Rex `dofile` if you added one. It needs no network and no download, which is the
point — the moment you want to uninstall is usually the moment the install is not
working.

It uses `$TERAT_BIN` or `~/.local/bin` exactly as the installer does, so running
it from a checkout cleans your install and not the checkout. Running it twice is
safe: a line already removed is left alone rather than commented a second time.

The installer still accepts the flag too, for when the files are already gone:

```sh
curl -fsSL https://terat.abslm.nl/install.sh | sh -s -- --uninstall
```

That form matters: `... | sh --uninstall` passes the flag to `sh` itself, which
rejects it and installs nothing, so there is no error and nothing is removed.
`sh -s --` is what gets the flag through the pipe to the script.

If you added the [Rex](#rex) `dofile`, uninstalling comments it out for you once
`terat.lua` is gone — a `dofile` on a missing path is fatal, and it stops Rex's
`init.lua` where it failed, taking every action defined after it and all three
resume rules with it. A `dofile` aimed at a checkout that still exists is left
alone, because that is not a broken path.

The `terat` command needs one agent on `PATH` and otherwise only `awk`, `grep`,
`sed`, `od` and `date`, which are on any Unix. **Ask mode needs `zsh`** — that is
what holds your line while a question is out. `curl` only for traces; `script` for
the pty relay (see [when it is missing](#when-script-is-missing)).

The first run on a machine with no agent still gives you a shell — that is where
you install one:

```
$ terat                     ← a shell, before anything is installed
~/src ❯
$ terat 'hello'             ← a question needs something to ask
terat: pi is not installed, and it is what answers the question
terat: install it, point TERAT_CMD at another harness, or ask a different agent: pi claude codex opencode grok dsh
```

## Using it

The prefix is the whole interface:

| Type | What happens |
| --- | --- |
| `@@` | fires on the second at sign: prompt becomes `✦`, nothing is asked |
| `@@why is this slow` | enters the mode and asks it; the mode stays on |
| `@why is this slow` | asks one question and stays a shell |
| `#shot.png what is this?` | inside the mode: attaches the file and asks |
| `#src` | attaches that folder's files |
| `!ls` | runs the command, stays in the mode |
| `terat` | flips in place, either direction |
| `Ctrl+C` / empty Return | leaves the mode |

Everything else is the shell you had: same prompt, same path, same scrollback.

**Two `@` enter the mode. One `@` asks a question.**

The pair is the entering gesture because it fires the moment the second `@` is
typed, before any text — which is what makes `@@` a keystroke rather than a
Return. A single `@` is deliberately not that: it is the first character of
`@ {prompt}`, the form you paste. Firing on the first `@` cleared the line before
its question arrived, so a pasted `@ why did the build fail?` lost everything
after the `@`, and `@ ?` asked nothing at all.

A lone `@` on its own line is harmless: it clears the line and never reaches the
shell as a command called `@`.

Files are attached with `#`, never with `@`: `#shot.png what is this?` inside
the mode, or `terat #shot.png 'what is this?'` from the command line. Tab after a
`#` completes the file name.

`Shift+Enter` starts a second line, so a question can be a paragraph; that needs a
terminal that reports it (kitty keyboard protocol, xterm modifyOtherKeys, or
`Option+Enter`).

Key bindings still exist for the terminals that can send them (`Ctrl+X i`,
`Option+i`, `Ctrl+Shift+I` where the protocol allows it), but none of them is the
way in. They are shortcuts on top of a gesture that always works.

### Ctrl+Shift+I

`Ctrl+Shift+I` is the shortcut most people try, and in most terminals it cannot
work. A legacy terminal encodes `Ctrl`+letter as a control byte and drops the
modifiers, so `Ctrl+I` **is** the TAB byte — by the time the shell reads `0x09`
there is nothing left to say whether Shift was down. That is a limit of the
terminal, not of terat.

A terminal that speaks the kitty keyboard protocol can send a distinct sequence
instead. terat.zsh already binds it, so the terminal only has to be told to send
it. Ghostty:

```
keybind = ctrl+shift+i=text:\x1b[105;6u
```

`install.sh` adds that line to `~/.config/ghostty/config` when that file already
exists, and removes it again with `--uninstall`. Reload Ghostty, then a new
terminal window has the shortcut.

Which terminal you are in decides whether this is possible at all:

| terminal | `Ctrl+Shift+I` |
|---|---|
| Ghostty | works, with the keybind above (added by the installer) |
| kitty, WezTerm, foot | works once the terminal is put in kitty-protocol mode |
| Terminal.app, Warp | **not possible** — they never report Ctrl+Shift |
| anywhere over SSH | depends on the client you are typing into |

Where it cannot work, `Ctrl+X i` and typing `terat` always do, because they cost
the terminal nothing.

`!` runs in *this* shell, so `cd`, `export` and aliases stick, and the command
and its output join the transcript so the next question can refer to them.
Anything full-screen (`vim`, `less`, `top`) goes in normal mode instead, because
copying its output would break the terminal it draws on.

### The prompt is not faked

`terat.zsh` keeps starship's prompt *command* and re-runs it, swapping one
character on the way out:

```zsh
eval "p=$_terat_prompt"          # p=$(starship prompt …)
(( TERAT_MODE )) && p=${p//$TERAT_GLYPH/$TERAT_SYMBOL}
```

Both characters are variables, so the prompt star is yours to choose:
`TERAT_SYMBOL` is the one that replaces `TERAT_GLYPH`.

So the prompt is always the real one. Nothing is drawn in its place and nothing is
redrawn after the fact, so there is no flicker to have.

### What the model can see

Two cheap facts go with every question, so questions about what is in front of you
work without attaching anything:

```
Where: /home/me/src/api
Here: main.c Makefile src
```

The question is sent **first**, and everything else follows under a line saying it
is context which has already happened — the working directory, shell history whose
commands were already run, and any attached files. That ordering is why a `cmd:`
line from a previous turn is read as history rather than as an instruction to run
it again.

## Attaching files and folders

`@path` or `#path` puts a file in front of the model — images as images, text as
text — and a folder is expanded to the files it holds, because an agent cannot
read a directory:

```
✦ @shot.png what is wrong with this layout?
✦ #src/parser why is this slow?
✦ @package.json and #. compare these
```

The attachment goes in before the question, as text or as an image depending on
what the file is, and a binary is named with its size rather than inlined.

Quotes are optional even with spaces in the path: a path that does not exist is
retried with the next word, so `@My Latest Screenshot.png` works unquoted, and a
`@` naming nothing simply stays part of your question.

The same works outside the mode, and in bash or a container:

```sh
terat @shot.png "what is this?"
terat "#src" "summarise this folder"
```

`TERAT_ATTACH_MAX` (default 200000 bytes) caps the total. Files are read by
`terat`, not passed as `@path` to the agent, because on an agent that does not
understand `@path` the model is handed a path it cannot open and answers about the
path instead of the file.

## While it waits

A spinner turns on the line below the question and vanishes when the answer
arrives. It is drawn on the terminal itself, not into the answer, so it never
appears in piped output — `git diff | terat 'review this'` gets a clean diff and
no frames.

While a reasoning model thinks, the last of its thinking is shown on the same
line, in gray, pulsing slowly. That line is kept above the answer when the run
ends instead of flashing for a frame. The spinner glyph is bold white. To turn
the live line off for good: `terat set live off` (or `TERAT_LIVE=off` for one
run).

It waits for the run to finish rather than for a pause in the output. `pi` is a
coding agent: asked to run a test or search a tree it goes silent while the tool
works, so a gap in the output is normal work, not a failure. `pi --mode json`
prints `agent_end` when it is genuinely done, and that is what the wait follows.

## Why answers are wrapped

A model writes prose as one very long line — a single sentence can be 600
characters with no newline at all. A terminal does not wrap at word boundaries; it
breaks at the exact column, so that sentence arrives cut through the middle of
words with the left edge drifting. `terat` breaks the answer at spaces to the
width of your terminal before printing.

## Endpoint, key, model

Each harness wants its credentials in a different shape, and keeping seven of
them straight is the annoying part of a multi-agent experiment. terat takes one set
and translates it for whichever agent answers.

```sh
terat set url https://router.example/v1
terat set key sk-...
terat set model some/model

terat claude 'review this diff'    # ANTHROPIC_BASE_URL + ANTHROPIC_API_KEY
terat grok   'review this diff'    # GROK_BASE_URL + GROK_API_KEY
terat pi     'review this diff'    # a generated models.json in a temp dir
terat codex  'review this diff'    # -c model_providers.terat.* flags
terat opencode 'review this diff'  # a generated opencode.json
terat dsh    'review this diff'    # a generated cordis patch
```

One `url`/`key`/`model`, seven native spellings, no per-agent editing.

## Thinking level

Reasoning tokens are latency, and terat asks one short question. Two harnesses
have a knob for how much of it to spend, and terat speaks both spellings:

```sh
terat set think off        # stop it thinking at all
terat set think low        # the usual compromise
terat set think high

TERAT_THINKING=off terat 'what does this error mean?'   # one question only
```

`off`, `minimal`, `low`, `medium`, `high`, plus `xhigh` and `max` for pi, which
knows those two. It is a per-agent dialect like everything else: pi takes
`--thinking <level>`, codex takes `-c model_reasoning_effort=<level>` and has no
`off`, so terat maps `off` to its lowest effort, `minimal`. The other five
harnesses have no such setting, and terat says so on stderr rather than accepting
the value and ignoring it.
 The
generated configs live in a temporary directory that is removed after the run,
so your real `~/.pi`, `~/.codex`, `~/.config/opencode` and `~/.dsh` are never
touched — you can point all seven at a test router without disturbing the agents
you use day to day.

You do not have to set any of it. With nothing set, each agent uses its own
credentials and terat writes nothing, which is why a fresh install just works.

```sh
terat --version             # the release, for a bug report
terat models                # what it serves, one per line, vision or text
terat models --list         # the endpoint's own JSON, whole and indented
terat config                # url, model, and key=(set)
```

`terat config` says so plainly until you set something:

```
terat: no settings yet; ~/.config/terat/settings does not exist
```

`terat models` asks the endpoint for its own list, so a model is named rather than
guessed. The first column is not decoration: a text-only model drops an attached
image before the request is sent, so knowing which ids can see a screenshot is what
makes `terat @shot.png "what is this?"` worth typing.

`terat models --list` prints the response as it arrived, indented so it can be
read: nothing added, nothing dropped, numbers copied rather than re-formatted. It
is the answer to "what does this endpoint actually return", which the one-per-line
view cannot answer, and a router returns that answer on a single line of 80KB
otherwise.

Settings live in `~/.config/terat/settings` (mode `600`), one `key=value` per line.
`terat set key` never echoes the key back. `terat set` writes a file and exits, so
it is safe in a script.

For a container or a cron job, three variables override the file and need no
writable disk:

```sh
TERAT_URL=... TERAT_KEY=... TERAT_MODEL=... terat 'why did it fail?'
```

## Unattended

Piped output is raw — no glyph, no label — so it composes:

```sh
git diff | terat 'review this diff'
make 2>&1 | terat 'why did that fail?'
```

In a cron job, pass the question as an argument rather than relying on stdin, and
`terat --trace` if you want the run in the trace collector.

## Rex

In [Rex](https://rex.li), Cmd+Shift+I toggles ask mode in the focused pane. The
installer puts `terat.lua` beside the other two files; add one line to Rex's
config and reload:

```sh
echo 'dofile(os.getenv("HOME") .. "/.local/bin/terat.lua")' >> ~/.config/rex/init.lua
```

```sh
rex config reload      # or restart Rex
```

Rex claims the key before the shell sees it, so the action sends the shell its
own Ctrl-X i binding: no command is typed, no Return is needed, and whatever was
half-written on the line survives the round trip. `install.sh` prints that same
path when it detects a Rex config.

From a checkout, point the `dofile` at the file you have rather than a fixed
location — the path in the comment at the top of `terat.lua` is an example, not
a requirement.

## When `script` is missing

The pty relay uses `script` so that a full-screen program inside `!` still has a
terminal. It ships with macOS and util-linux. On a system without it, `terat`
says so and runs the command without the relay rather than failing.

## Tests

```sh
TERAT_TEST_HOME=/tmp/terat_test sh test/check.sh
```

Prints `RESULT=PASS`, or `RESULT=FAIL` with the one claim that broke. Needs `zsh`;
pty claims need `tmux`. `TERAT_TEST_HOME` matters — the suite installs into that
home and appends to its `.zshrc`, so without it the suite refuses to run rather
than touching yours.

`test/run.sh` runs the same claims in a container per distro (Debian, Ubuntu,
Fedora, Alpine, Amazon Linux, Arch) from an empty home.

The suite is the behaviour documentation. Each claim is written so it **fails when
the code is wrong** — see [the rule](CONTRIBUTING.md#the-rule).

## Files

| File | Job |
| --- | --- |
| `terat` | the whole thing: asks, prints, remembers, and speaks ACP |
| `terat.zsh` | the ask mode: glyph, Enter, `!`, queueing, Ctrl-C, plugins off |
| `install.sh` | the one-liner: fetches the files into `~/.local/bin`, edits `.zshrc` |
| `extras/terat-hints.zsh` | the tab-to-fix hints; `install.sh` ships it by default |
| `terat-trace.awk` | optional: builds OTLP spans; without it, tracing says so |
| `terat.lua` | the Rex half: Cmd+Shift+I toggles ask mode in the pane |

## Details

- [`docs/harnesses.md`](docs/harnesses.md) — per-agent wiring, the seven ways to
  carry a `traceparent`, `{}` for argument-style agents, and what was measured
  against each real binary
- [`docs/acp-compatibility.md`](docs/acp-compatibility.md) — ACP conformance and
  infra fit, measured
- [`docs/automation.md`](docs/automation.md) — driving terat from a program: the
  serial-turn limit that sets your architecture, why there is no streaming, how a
  failed step reports itself, and the environment a shell-less process needs
- [`docs/acp-cli.md`](docs/acp-cli.md) — driving terat headlessly from
  `acp-cli`: how to register it as an override, the six methods it calls, and the
  one method name it spells differently
- [`docs/editors.md`](docs/editors.md) — pointing Zed (or any ACP client) at
  terat: the `agent_servers` entry, the two launch failure modes, how `@file`
  mentions attach, and which client callbacks terat never makes
- [`docs/tracing.md`](docs/tracing.md) — OTLP, why a cost panel can read `$0.00`,
  and joining a trace to the router's ledger
- [`docs/trying-hints.md`](docs/trying-hints.md): a step by step
  walkthrough of the hints extension, with the measured transcripts and the
  silent cases that must stay silent
- [`docs/extensions.md`](docs/extensions.md): the six things built on top of terat,
  the four different ways they install, and the three ideas from Pi's extension
  system that survive the no-new-runtime rule
- [`docs/eza-lessons.md`](docs/eza-lessons.md): what eza's replacement of `ls`
  teaches, the four lessons that transfer, and why replacing the shell is the
  one lesson it does not teach
- [`docs/speed.md`](docs/speed.md): what a question costs, and the five
  changes that took it from 70ms to 39ms
- [`docs/zerostack-review.md`](docs/zerostack-review.md): wiring a seventh agent
  (`ZS_CONFIG_DIR`, an undocumented variable), what it measured, and why a
  faster agent is not a faster terat
- [`docs/fx-review.md`](docs/fx-review.md): what a 1.3 million line agent gets
  right, the 27 line zsh capture script it loads its shell state with, and the
  four ideas terat can take without taking any of the code
- [`docs/fx-performance.md`](docs/fx-performance.md): measured startup, the 360ms
  shell startup fx amortises and terat never pays, and the 102ms spinner poll
  that terat does pay
- [`docs/tunnel.md`](docs/tunnel.md): one command that turns a local port into a
  public HTTPS URL, the 5.6s against 8.6s warm-up that makes a dead link look
  alive, and why it must never kill a tunnel it did not start
- [`docs/remote.md`](docs/remote.md): asking a machine other than this one, why
  the transport is `ssh` and not a listening daemon, what `terat acp` already
  provides, and the two measured facts (any `cwd` is accepted, `authenticate`
  returns success without checking) that rule a socket out

## Rules

- Shell only. Adding a runtime is how this stops working in a bare container.
- An agent is a command that reads stdin and writes stdout. Nothing else.
- Never advertise an ACP capability that is not implemented.
- A comment says what the code does. Git remembers which bug came first.

## Licence

MIT — see [LICENSE](LICENSE).
