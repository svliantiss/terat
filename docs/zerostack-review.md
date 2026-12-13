# zerostack: a Rust agent terat can drive

zerostack is a minimal coding agent written in Rust, inspired by pi and opencode.
GPL-3.0, version 1.8.7 at the time of writing. It matters to terat for one reason:
it is another harness terat can ask, not a way to make terat itself faster.

That distinction is the whole point of this note. A faster agent does not make
terat faster. terat's own overhead is about 95ms. A turn is dominated by the
agent, so a smaller, quicker agent is the only lever that moves what you wait for.

## Install

Their installer is the only route on this machine (no `brew`, no `cargo` here). It
is a plain script: download a release tarball, copy one binary, no `sudo`, no rc
edits. Read it before running it:

```sh
curl -fsSL https://raw.githubusercontent.com/gi-dellav/zerostack/main/install.sh -o /tmp/zs-install.sh
bash /tmp/zs-install.sh --dir "$HOME/.local/bin"
```

That puts an 18MB binary at `~/.local/bin/zerostack`, which is the same directory
terat installs into. `zerostack --version` reports 1.8.7.

## Driving it from terat

One line, because it takes the prompt in argv like `grok` and `dsh`:

```sh
zerostack) echo 'zerostack -p {}' ;;
```

The interesting part is the endpoint. zerostack has no `--base-url` flag; a custom
endpoint means a `config.toml` with a `custom_providers` entry. Two findings:

1. **`ZS_CONFIG_DIR` moves the config, and it is not in `--help`.** It is in the
   binary (`strings ~/.local/bin/zerostack | grep ZS_`), and it works:
   `ZS_CONFIG_DIR=/tmp/x zerostack --print-config` reports
   `/tmp/x/config.toml`. `XDG_CONFIG_HOME` and `XDG_DATA_HOME` are both ignored
   on macOS, so they are not an option.
2. **Do not override `HOME` to move its config.** That also works, but zerostack
   runs shell commands, so a fake `HOME` takes its git config and ssh keys with
   it. `ZS_CONFIG_DIR` moves only the config.

So terat writes a temp `config.toml` and sets one variable:

```toml
provider = "terat"
model = "<your model>"

[custom_providers.terat]
provider_type = "openai"
api_style = "completions"
base_url = "<your url>"
api_key_env = "TERAT_KEY"
```

`api_style = "completions"` matters: the default for OpenAI providers is
`responses`, and an OpenAI-compatible chat endpoint will not answer that.

## Does it work

Verified end to end against a local OpenAI-compatible server, not by reading docs:
terat printed the answer, and the server received exactly

```
GET  /v1/models
POST /v1/chat/completions   AUTH=Bearer sk-probe
```

so the key from `terat set key` reaches zerostack through `TERAT_KEY`.

## Is it faster

Measured on this machine, local model answering instantly, so the network and the
model contribute nothing:

| what | time |
| --- | --- |
| terat + stub agent (terat's own floor) | 95 ms |
| terat + zerostack, as shipped | **1405 ms** |
| terat + zerostack, `enable-exa-mcp = false` | **136 ms** |
| `zerostack --version` (cold start) | 11 ms |

### The second was not the agent

The first measurement said a turn cost about 1.2s of the agent's own work. That was
the wrong explanation. Timing the server showed the model was not asked until
1.35s into the turn, so the cost was setup, and the setup was this:

```
enable-exa-mcp = false   ->  1356 ms becomes 56 ms
```

Exa is a web-search MCP server, `enable-exa-mcp` defaults to `true`, and switching
it on starts **node** before the first token: `ps` during a turn shows `node`
processes appearing. A minimal Rust agent, whose whole selling point is not being
a node program, boots node by default and pays 1.3s for it.

terat asks one question and never asks for web search, so terat now writes
`enable-exa-mcp = false` into the config it generates. Through terat the turn goes
from 1405ms to **136ms**, which is terat's own 95ms plus about 40ms of zerostack.

That makes the honest answer to "is it faster" a qualified yes: as shipped it is
slower than anything, with Exa off its per-turn overhead is around 40ms, which is
the smallest of any harness measured here. The comparison is still incomplete,
because nothing else is installed to measure against.

### Measure the harness before you measure the thing

A first attempt reported 6.4s for an instant model. That was not zerostack. The
fake server had sent `Content-Length: 57` for a 46 byte body, so the client waited
for bytes that never came, and the number was the timeout. The fix was to build
the body first and send its real length. Recorded because a wrong harness produces
a confident wrong number, and this repo has lost time to exactly that before.

## Comparing agents

`test/bench-agents.sh` runs a turn per agent and prints median and minimum, plus
each agent's cold start:

```sh
test/bench-agents.sh zerostack pi claude
TERAT_BENCH_RUNS=9 test/bench-agents.sh zerostack
```

Point it at a local server to measure agent overhead with the model removed, or at
a real endpoint to measure what a user waits for. What it cannot do here is compare
agents: `pi`, `claude`, `codex`, `opencode` and `dsh` are not installed on this
machine and there is no API key, so zerostack currently has no rival to be
measured against. That comparison needs one real agent and one key.

## Verdict

Worth keeping as a seventh agent. With Exa off it adds about 40ms to a turn, the
smallest overhead measured here, and it takes the endpoint, key and model from
terat with nothing to configure by hand.

What is still missing is the comparison that started this: pi, claude, codex,
opencode and dsh are not installed on this machine and there is no API key, so the
only number here is zerostack against itself. A real comparison needs one of them
installed and one key:

```sh
test/bench-agents.sh zerostack pi
```
