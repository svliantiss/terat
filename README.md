# te(r)at

Terminal At and Terminal Rat: ask a coding agent one question from the shell you
already use.

terat is a small POSIX shell and awk program that puts a question into whichever
coding agent you have, prints the answer, and keeps enough context in a file that
the next question knows what the last one answered. In zsh it also adds ask mode:
type `@@`, ask questions at your real prompt, run commands with `!`, and attach
files with `#`. The same engine speaks ACP, so an editor can ask what the terminal
asks.

No daemon, runtime, alternate screen, or TUI: the answer is ordinary stdout and
stays in scrollback.

```
✦ why did that build fail?
Pi: Missing semicolon on line 42 of main.c.
✦ !cat main.c
int main(void) {
  return 0
}
✦
```

The prompt symbol here is `✦`; terat's default is `🟅` (U+1F7C5), changed with
`TERAT_SYMBOL`. The prompt itself is yours, with one character substituted.

## Install

Ask mode needs zsh. The `terat` command works in sh, bash, zsh, fish, and
containers, but the line-editing mode is zsh, because it holds your line through
zsh's own editor rather than taking over the terminal.

```sh
curl -fsSL https://terat.abslm.nl/install.sh | sh
```

Then open a new zsh, or run `exec zsh` yourself. The short URL serves the same
script as the GitHub repository. It downloads
`terat`, `terat.zsh`, `terat.lua`, `terat-trace.awk`, `terat-trace.js`, and
`extras/terat-hints.zsh` into `~/.local/bin` (`$TERAT_BIN` overrides that), adds
the `source` lines to `~/.zshrc` when zsh is present, and tells you whether
`~/.local/bin` is on your `PATH`.

`exec zsh` makes ask mode live in this tab straight away. Without zsh, the
command files still install, but ask mode cannot run.

Tab-to-fix hints are included and sourced after `terat.zsh`. To leave them out:

```sh
curl -fsSL https://terat.abslm.nl/install.sh | TERAT_NO_HINTS=1 sh
```

To keep the checkout instead of the installer, link the command and source ask
mode yourself:

```sh
git clone https://github.com/svliantiss/terat
cd terat
ln -sf "$PWD/terat" ~/.local/bin/terat
echo "source $PWD/terat.zsh" >> ~/.zshrc
```

That wires the command and ask mode. It does not wire the hints, trace helpers,
or Rex helper; use `install.sh` for those. If `terat` is not found afterwards,
add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc`.

Rex users can add one line to `~/.config/rex/init.lua`, then reload:
`dofile(os.getenv("HOME") .. "/.local/bin/terat.lua")`. Cmd+Shift+I then toggles
ask mode in the focused pane. Uninstall comments out that line only if the target
file is gone; without Rex, skip this.

## 60 seconds of use

One question, one answer:

```sh
terat 'why did that build fail?'
```

In zsh, with ask mode installed, the prompt is where you stay:

| Type | What happens |
| --- | --- |
| `@@` | enter ask mode; the prompt changes, nothing is asked yet |
| `@@why is this slow` | enter ask mode and ask that question; stay in the mode |
| `@why is this slow` | ask one question and stay a plain shell |
| `#shot.png what is this?` | attach a file and ask; leading `@` is the gesture in ask mode |
| `#src` | attach the files directly under that folder |
| `!ls` | run the command in this shell, then stay in ask mode |
| `terat` | toggle ask mode in or out at the prompt |
| empty Return, `Ctrl+C`, or `Ctrl+X i` | leave ask mode |

Two `@` signs enter the mode when the second is typed, at the start of the line
or after whitespace; an address such as `me@example.com` is left alone. A single
`@` is the one-question form, and a lone `@` clears the line.

Ask mode is a zsh line-editor widget, not a separate program. The same shell,
the same history, and the same aliases are underneath it. `!cmd` runs in this
shell, so `cd`, `export`, and shell functions stick. Full-screen programs run
directly rather than having their output captured.

## Agents

terat drives the agent you already have. `pi` is the default; name another once
with `terat claude 'question'`, or make it the default with
`terat set agent claude`. One `url`, `key`, and `model` are translated for every
agent, so there is one credential store instead of eight config files.

| agent | asked with | image handling |
| --- | --- | --- |
| `pi` | `pi -p --mode json` (default) | model input |
| `claude` | `claude -p` | direct |
| `codex` | `codex exec --skip-git-repo-check` | direct |
| `opencode` | `opencode run` | model input |
| `grok` | `grok -p {}` | viewer |
| `zerostack` | `zerostack -p {}` | unknown |
| `dsh` | `dsh --profile headless {}` | model input |
| `fast-acp` | `fast-acp -p` | flag |

`terat attach` prints that matrix. "Unknown" is honest: zerostack has not been
checked. Image handling is not one feature: fast-acp receives known image types
as `--image PIXEL_FILE`; the other agents get the path and description as context
and use their own file tools if they have one. A binary file is never inlined.

`fast-acp` is a separate, optional Rust project, not installed by this repo's
installer. It is a minimal ACP agent and one-shot harness reading the same
`TERAT_URL`, `TERAT_KEY`, and `TERAT_MODEL` values. terat's `fast-acp` row runs
it and sets `FAST_ACP_ALLOW=1` for one-shot questions, which offers its `sh`
tool. That policy inspects the command text; it is not a sandbox, and a
determined command can get past it. If it is not installed, use `pi` or install
fast-acp separately.

Anything that reads the question on stdin or as a `{}` argument, and writes the
answer on stdout, can be an agent today:

```sh
TERAT_CMD='some-agent -p' terat 'why is the build failing?'
TERAT_CMD='some-agent -p {}' terat 'why is the build failing?'
```

`TERAT_CMD` bypasses the agent table and the credential translation, so it is
also the deterministic switch for tests.

With no `url`, `key`, or `model` set, each harness uses its own login or
environment. Setting them does not edit your real `~/.pi`, `~/.codex`,
`~/.config/opencode`, or `~/.dsh`: terat writes temporary configuration for the
run and removes it. `fast-acp`, `claude`, and `grok` receive environment
variables instead.

## Ask mode keys

Ask mode lives in zsh's line editor. These bindings are part of `terat.zsh`:

| keys | effect |
| --- | --- |
| `@@` | enter ask mode (second `@`, no Return) |
| `Shift+Enter`, `Option+Enter` | start a new line in a question, where the terminal reports it |
| `Tab` after `@` or `#` | complete the file name and keep the sigil |
| `Ctrl+X i`, `Option+i` | toggle ask mode |
| `Ctrl+C` | clear the current line or leave ask mode |
| empty Return | leave ask mode |
| `Ctrl+X t` | toggle tracing for this shell |
| `Ctrl+Shift+I` | toggle ask mode where the terminal can report it |

`Ctrl+I` is the TAB byte, so most terminals cannot distinguish `Ctrl+Shift+I`.
A terminal using the kitty keyboard protocol can; Ghostty users can add:

```text
keybind = ctrl+shift+i=text:\x1b[105;6u
```

`install.sh` adds that line only when `~/.config/ghostty/config` already exists,
and removes it on uninstall. Reload Ghostty and open a new window. `Ctrl+X i` and
typing `terat` need no terminal support.

The prompt is real: starship's command is wrapped and one character substituted;
a plain prompt has one glyph replaced, or gets the symbol added. Connecting to
ask mode repaints the line through zle; it does not draw a fake prompt.

## Tab to fix

After a command fails, `extras/terat-hints.zsh` can show a dimmed correction
after your cursor. Press Tab to accept it, then Return to run it. This is
installed and sourced by default. It uses no model, no network, and no token.

| you ran | hint |
| --- | --- |
| `mkdir foo/bar` | `mkdir -p foo/bar` |
| `gti status` | `git status` |
| `ture` | `true` |
| `lsit /tmp` | `ls /tmp` |
| `cat /tmp` | `ls /tmp` |
| `grep foo /tmp` | `grep -r foo /tmp` |
| `git push` with no upstream | `git push --set-upstream origin <branch>` |
| `sl` | `ls` |

The rules are deterministic: a missing parent directory, a command typo, `cat` on
a directory, recursive grep, a missing upstream, and a command name within edit
distance two of a real one. Ask mode suppresses hints, as does a successful
command or a failure no rule recognises.

## Settings and commands

The settings file is
`${TERAT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/terat/settings}`, mode `600`,
one `key=value` per line.

| key | values | purpose |
| --- | --- | --- |
| `agent` | one of the eight names | default agent; `pi` if unset |
| `url` | endpoint base | used by the selected agent |
| `key` | credential | never printed back |
| `model` | model id | passed in the agent's spelling |
| `trace` | `on` or `off` | OTLP tracing; off by default |
| `think` | `off`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` | reasoning level; pi and codex only |
| `live` | `on` or `off` | the gray thinking line under the spinner; on by default |

```sh
terat set agent claude
terat set url https://router.example/v1
terat set key sk-...
terat set model some/model
```

`terat set think low` and `terat set live off` use the same form, as does
`terat set trace on`. `terat set` writes the file and exits. `terat set key`
prints `key=(set)` rather than the value. `terat config` prints the file with the
key masked, or says there is no settings file yet. `terat set think` accepts the
full list; `codex` maps `off` to its lowest effort, `minimal`, while the other
agents beyond `pi` and `codex` have no thinking level and print a warning when
asked to use one. `xhigh` and `max` are pi levels. `live` and `trace` accept
`on` and `off`.

The common commands are:

| command | what it does |
| --- | --- |
| `terat [agent] 'question'` | ask one question |
| `terat` (no arguments, tty) | start a login shell: `$TERAT_SHELL_BIN`, then zsh, then `$SHELL`, then sh |
| `terat --trace 'question'` | force tracing for one question |
| `terat set KEY VALUE` | write a setting |
| `terat config` | print the settings, key masked |
| `terat models [--list]` | list models and input modality, or the raw JSON |
| `terat acp` | JSON-RPC over stdin for an ACP client |
| `terat uninstall` | remove installed files; keep settings and conversations unless `--purge` |

`terat --version` prints the release, `terat -- 'question'` takes a leading dash,
`terat agents` lists names, and `terat attach` prints the image matrix. The
command needs an agent on `PATH`; it adds `~/.local/bin`, `/opt/homebrew/bin`, and
`/usr/local/bin` to its own `PATH` when those exist. With no agent installed and a
tty, `terat` falls into the bare-shell path, using `$TERAT_SHELL_BIN`, zsh,
`$SHELL`, or sh. A container with no zsh still gets a shell; without an agent it
has no answer to a question.

The command needs a POSIX sh plus the usual utilities it calls: `awk`, `grep`,
`sed`, `od`, `date`, `head`, `tail`, `cat`, `find`, `tr`, `wc`, `fold`, `cut`,
`basename`, `readlink`, `sleep`, `pkill`, `mktemp`, `rm`, `mkdir`, `mv`, and
`chmod`. `stty` and `script` are used on a terminal. `curl` or `wget` is used by
`terat models`; `curl` is also used for OTLP tracing. `zsh` is required for ask
mode and the hint extension; the bare shell falls back to sh.

### Environment and paths

| variable | effect |
| --- | --- |
| `TERAT_URL`, `TERAT_KEY`, `TERAT_MODEL` | override the settings for one run |
| `TERAT_CONFIG` | the settings file |
| `TERAT_STATE` | directory that `--purge` cleans, default `~/.terat`; the thread path is `TERAT_THREAD` |
| `TERAT_THREAD` | the thread file for this shell; use a separate one per parallel step |
| `TERAT_ACP_AGENT`, `TERAT_ACP_MODEL` | defaults for ACP; if exported they also affect a normal run |
| `TERAT_SHELL_BIN` | first choice for bare `terat`, before zsh, `$SHELL`, and sh |
| `TERAT_SYMBOL`, `TERAT_GLYPH` | the ask-mode symbol and the glyph it replaces |
| `TERAT_THINKING` | override `think` for one run |
| `TERAT_LIVE` | `off`, `0`, `no`, or `false` turns the thinking line off |
| `TERAT_TRACE` | `1` turns tracing on; `0` or `off` turns it off |
| `TERAT_OTLP`, `TERAT_OTLP_KEY`, `TERAT_OTLP_DEBUG`, `TERAT_ENV_FILE` | OTLP collector, key, debug log; `TERAT_ENV_FILE=1` opts into the checkout `.env` |
| `TERAT_ATTACH_MAX`, `TERAT_LIST` | total attachment budget (200000 bytes), listing limit (20) |
| `TERAT_MAX` | idle seconds with no output before the run is treated as stuck, default 180 |
| `TERAT_GRACE_MS` | quiet time before a plain-text agent is considered done |
| `TERAT_NAME` | label printed before the answer, default the agent's name |
| `TERAT_CMD` | ask another command instead of the named agent |
| `TERAT_NO_HINTS` | with the installer, leave the hints out |
| `TERAT_BASE_URL` | installer source base, default the GitHub raw tree |
| `TERAT_BIN` | install and uninstall directory, default `~/.local/bin` |

`docs/tracing.md` covers the OTLP variables and traceparent propagation.

## Attaching files and folders

`terat @file` and `terat '#file'` both attach from the command line. Inside ask
mode, a leading `@` is the gesture that opens the mode, so use `#` there unless
you want the `@` stripped. Tab completes after either sigil.

```sh
terat '@shot.png' 'what is wrong with this layout?'
terat '#src' 'summarise this folder'
terat @package.json '#src' 'compare these'
```

The question is sent first. Working directory, listing, thread, available output,
and attachments follow under a line saying they are context, so a `cmd:` line
from a previous turn reads as history, not as an instruction.

Text files are inlined, capped by `TERAT_ATTACH_MAX` (200000 bytes by default for
the whole message). A folder expands to the files directly inside it, not
recursively. A binary is named with its size. Known image types (`.png`, `.jpg`,
`.jpeg`, `.webp`) are passed as `--image` to `fast-acp`; other agents get the
path and size. Contents are never sent as an `@path` string for an agent to open.

Quote paths with spaces. Ask mode's word parser joins the words of a path that
does not exist, so an unquoted `@My Latest Screenshot.png` can work there; in
`terat @My Latest.png`, the shell has already split it into separate arguments.

`TERAT_ATTACH_MAX` limits the total, not each file. `TERAT_LIST` changes the
directory listing limit, and `terat models` lists the endpoint's model ids and
input modality.

## While it waits

On a terminal, a spinner turns below the question while the agent runs. It is
drawn on the terminal, not in the answer, so piped output stays clean. While a
reasoning model thinks, its latest thinking is shown in gray under the spinner
and stays above the answer. `terat set live off` turns that line off;
`TERAT_LIVE=off` does it for one run.

The spinner stops when the agent says it is done. For `pi --mode json`, terat
watches for `agent_settled` (not `agent_end`, which pi can follow with a retry);
other plain-text harnesses are done after a quiet grace
(4 seconds by default, 25 seconds for fast-acp). The answer arrives when the
process finishes or is stopped by the same wait. On a terminal, fast-acp's final
answer text can appear progressively as it streams; piped output, other agents
and `terat acp` still deliver the answer at the end.

Answers are wrapped at spaces to the terminal width, so a long single-line model
answer is not cut in the middle of words by the terminal.

## ACP, for editors and programs

`terat acp` speaks the [Agent Client Protocol](https://agentclientprotocol.com)
on stdin. It is the same engine as the command line, not a separate layer:
`terat 'q'` and `terat acp` both run the configured agent as a subprocess.

```sh
terat acp
```

Run it under a client. Run it at a terminal and it prints a short explanation to
stderr and exits 2, because ACP is JSON-RPC on stdin.

Core methods:

| method | behavior |
| --- | --- |
| `initialize` | protocol v1, with honest capabilities |
| `session/new` | requires an absolute, existing `cwd`; offers model and agent selectors |
| `session/prompt` | runs one turn; returns one text chunk and a stop reason |
| `session/cancel` | stops the current turn; the prompt ends with `stopReason: cancelled` |
| `session/set_config_option` | model and agent, validated |
| `session/set_mode` | `ask` or `default` |

`session/set_session_config_option` is accepted as the alternate spelling.
`authenticate` and `logout` are acknowledged with an empty result. Other methods
return `-32601` rather than being faked: there is no session store (`load`,
`resume`, `list`, `delete`, `close`), no `fs/*`, no `terminal/*`, no
`session/request_permission`, and no plan or `tool_call` updates.

Two limits matter. It is not streaming: a turn produces one
`agent_message_chunk` after the answer is complete, not token deltas. It is a
bridge, not an agent loop: each turn runs the configured CLI agent once. MCP
servers named by the client reach `pi` (through a generated `mcp.json`) and
`claude` (`--mcp-config`), the two that accept them for a single run; others
print a warning rather than dropping the field. Turns are serial, so use one
`terat acp` process per concurrent flow. The thread is a file, not a session.

Only text blocks are passed. A `resource_link` to a local file becomes an
attachment; image blocks are ignored, and an image-only prompt is rejected with
`-32602 "no text content in prompt"`.

The recorded conformance run is 68 passed, 1 failed, and 81 skipped. The failure
was the advisory MCP test `ACP-SESSION-004`, now handled for `pi` and `claude`;
the run has not been repeated after that fix. The skips are capability-gated, so
read the result as "correct where it claims to work", not "as complete as
opencode acp or claude-agent-acp". For full ACP tool calls, plan updates,
permissions, and session persistence, use `opencode acp`, `claude-agent-acp`, or
`codex-acp`.

## Speed

The command itself is not the slow part on a local endpoint. On macOS arm64 under
high load, a median of 25 round-robin runs against an instant local endpoint gave
about 5 ms for fast-acp alone, 41 ms for terat + fast-acp under dash, 53 ms for
terat + fast-acp under `/bin/sh`, 34 ms and 42 ms with a stub harness, and 80 ms
with tracing on. The harness is about 5 ms of that; the rest is shell startup and
a handful of process spawns. A real question is dominated by the model, which
takes seconds, not milliseconds. Numbers move with load; `docs/speed.md` has the
method and history. `test/check.sh` also contains an instant-answer latency gate.

## SSH, containers, and VPS use

The agent runs where `terat` runs, with no local daemon or protocol bridge.
Install on the remote machine from your laptop, then run there:

```sh
ssh server 'curl -fsSL https://terat.abslm.nl/install.sh | sh'
ssh server 'PATH="$HOME/.local/bin:$PATH" terat "why did that build fail?"'
ssh -t server
```

The one-shot command uses the remote agent and that machine's files and PATH.
The answer lands in your local scrollback. Ask mode needs zsh on the far side;
without it use one-shot or `TERAT_CMD`. The installer also accepts `wget` and
`TERAT_BASE_URL` for a mirror.

For a container, add terat and one agent. This image uses fast-acp, the separate
optional harness, as that agent; put its binary beside the checkout before
building:

```dockerfile
FROM alpine:3.20
RUN apk add --no-cache gawk coreutils curl zsh
COPY terat terat.zsh terat-trace.awk terat-trace.js /usr/local/bin/
COPY fast-acp /usr/local/bin/
ENV TERAT_ACP_AGENT=fast-acp
```

```sh
docker build -t terat-acp .
docker run -i --rm \
  -e TERAT_URL=https://router.example/v1 \
  -e TERAT_KEY=sk-... \
  -e TERAT_MODEL=some/model \
  terat-acp terat acp
```

A bare image with no agent can start terat and answer `initialize`, but a prompt
needs something to run. Set `TERAT_CMD='printf ANSWER'` to smoke test; with a
missing `HOME`, the thread file may be skipped.

There is no `terat serve` and no daemon; remote use is ssh plus `terat` or
`terat acp`. A public socket would need authentication, a restricted `cwd`, and
process lifetime rules that this tool does not implement; `docs/remote.md`
records the reasoning.

[docs/svlbox.md](docs/svlbox.md) is the concrete setup for the `svlbox` box:
remote workspace over ssh, ACP over ssh, a local `TERAT_CMD` wrapper, and the
ssh tunnel to use if an OpenAI-compatible model server is added there.
[docs/remote-safety.md](docs/remote-safety.md) is the threat model and checklist
for remote and unattended use: where the key, the prompt and the files go, how
to avoid exposing ACP, and what to do about failures, retries and worktrees.

## Uninstall

```sh
terat uninstall
```

It removes the installed `terat`, `terat.zsh`, `terat.lua`, `terat-trace.awk`,
`terat-trace.js`, and `terat-hints.zsh`; takes the terat and hints lines out of
`~/.zshrc`; removes the Ghostty `Ctrl+Shift+I` keybind if it added one; and
comments out a Rex `dofile` only when its target is gone. It uses `$TERAT_BIN`
or `~/.local/bin`, so it cleans the install, not a checkout.

Your settings and conversations are yours, so uninstall keeps them by default:
it tells you where the settings file and the `thread.*` files are. Add `--purge`
to remove them as well:

```sh
terat uninstall --purge
```

`--purge` removes only the settings file and the `thread.*` files, then removes
their directories only if they are empty. No parent directory is deleted, even
with a custom `TERAT_CONFIG` or `TERAT_STATE`; that path used to be `rm -rf`'d.

Running it twice is safe. The installer can also uninstall without an installed
`terat`:

```sh
curl -fsSL https://terat.abslm.nl/install.sh | sh -s -- --uninstall
```

The flag has to reach the script after the pipe. `curl ... | sh --uninstall`
passes `--uninstall` to `sh` itself, which rejects it with an invalid-option error
and never runs the installer. `sh -s --` is the form that works. Add `--purge`
after `--uninstall` for the same state cleanup. Uninstall needs no network.

## Current limits

This is the current state, not a roadmap.

- No chat mode: one agent run per question; no persistent process, streamed answer, permission prompt, or agent TUI.
- No concurrent queue: the terminal buffers typed-ahead lines until the prompt returns.
- Ask mode is zsh only. bash, fish, and nushell users get one-shot questions,
  not the `@@` widget; `TERAT_SHELL_BIN` keeps their shell under bare `terat`.
- Partial streaming: on a tty, fast-acp answer lines appear while it runs.
  Piped output, other agents, and `terat acp` still deliver the answer at the end.
- `terat serve`, `terat tunnel`, and a remote daemon are design notes, not
  commands in this tree. Tab-to-fix is a small deterministic rule set, not a
  model, and has no learning component.

## Tests

```sh
TERAT_TEST_HOME=/tmp/terat_test sh test/check.sh
```

It prints `RESULT=PASS` or `RESULT=FAIL`, and a failed claim exits non-zero: the
suite first proves its own `fail()` does that. `TERAT_TEST_HOME` is required,
because the suite writes to that home's `.zshrc`; without it the suite refuses to
run. It needs `zsh`; the pty claims need `tmux`. Missing `tmux`, `python3`, `nc`,
or `script` is a SKIP, and the run ends `FAIL` unless `TERAT_TEST_ALLOW_SKIP=1`.

`test/run.sh` runs the same claims in Debian bookworm and bullseye, Ubuntu,
Fedora, Alpine, Amazon Linux, and Arch containers from an empty home. Those
images install `gawk` and `zsh`; this is not a bare-busybox test. See
[CONTRIBUTING.md](CONTRIBUTING.md#the-rule).

## Files

| file | job |
| --- | --- |
| `terat` | the command: one question, context, settings, ACP, tracing |
| `terat.zsh` | ask mode: prompt glyph, `@`, `!`, bindings, capture |
| `install.sh` | the one-liner: six files, zsh lines, hints, Rex, keybind |
| `extras/terat-hints.zsh` | Tab-to-fix hints, shipped by default |
| `terat-trace.awk`, `terat-trace.js` | tracing spans and pi traceparent propagation |
| `terat.lua` | Rex action: Cmd+Shift+I toggles ask mode |
| `test/check.sh`, `test/run.sh` | behavior suite and container matrix |

`fast-acp` is not in this checkout; it is separate and optional.
[extras/README.md](extras/README.md) has the hints instructions; the eight cases
are listed above.

## Documentation

- [docs/harnesses.md](docs/harnesses.md): per-agent invocation, endpoint fields,
  trace propagation, and what was measured against real binaries.
- [docs/acp-compatibility.md](docs/acp-compatibility.md), [docs/automation.md](docs/automation.md),
  [docs/acp-cli.md](docs/acp-cli.md), and [docs/editors.md](docs/editors.md): ACP
  conformance, scripts, CLI registration, and editors.
- [docs/tracing.md](docs/tracing.md), [docs/speed.md](docs/speed.md), and
  [docs/remote.md](docs/remote.md): OTLP, measurement method, and remote use.
- [docs/feature-routes.md](docs/feature-routes.md): the zsh verdict, why
  zerostack sometimes looks faster, and primitive routes for retry, streaming,
  sessions, worktrees, and hooks.
- [docs/svlbox.md](docs/svlbox.md): using the `svlbox` SSH box as a remote
  workspace, ACP endpoint, or model endpoint.
- [docs/remote-safety.md](docs/remote-safety.md): safely using terat remotely
  and in agentic flows.
- [docs/shells.md](docs/shells.md) and [docs/trying-hints.md](docs/trying-hints.md):
  shell compatibility and the hints walkthrough.

Design notes and contribution rules are in
[CONTRIBUTING.md](CONTRIBUTING.md) and [AGENTS.md](AGENTS.md). The design survey
for extensions is [docs/extensions.md](docs/extensions.md). Research notes and
proposals in `docs/` are not all current documentation.

## Design constraints

- Shell only. No Node, Python, jq, package manager, or build step in the shipped
  tool.
- An agent is a command receiving the question on stdin or as a `{}` argument,
  and printing the answer on stdout.
- Do not advertise an ACP capability that is not implemented.
- A comment says what the code does. Git remembers which bug came first.
- Adding a named agent is three edits in `terat`, plus an image-matrix row if
  handling differs; see [CONTRIBUTING.md](CONTRIBUTING.md#adding-an-agent).

## Licence

MIT. See [LICENSE](LICENSE).
