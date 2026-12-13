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

Measured on this machine, median of 5, local model answering instantly so the
network and the model contribute nothing:

| what | time |
| --- | --- |
| terat + stub agent (terat's own floor) | 95 ms |
| terat + zerostack, instant model | **1434 ms** (min 1266) |
| `zerostack --version` (cold start) | **11 ms** |

That table is the useful surprise. The Rust binary boots in 11ms, which is the
number its README is talking about, but a turn still costs about 1.2s of the
agent's own work once the model is free. From inside the terat repo it is worse
and noisier (up to 4.4s) because zerostack loads `AGENTS.md`; `--no-context-files`
brings it back to about 1.2s.

So for one-shot use the win is binary footprint and boot time (11ms against
hundreds for a node agent), not per-turn latency. Whether that matters depends on
the turn: at a 5s model turn, 1.2s of agent overhead is 25%, which is real.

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

Worth keeping as a seventh agent, and worth re-measuring once a second agent is
installed. The claim to test is not "Rust is fast", it is "a turn is shorter",
and that needs a real model turn from both agents side by side.
