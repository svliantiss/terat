# zerostack: a Rust agent terat can drive

zerostack is a minimal coding agent written in Rust, inspired by pi and opencode.
GPL-3.0, version 1.8.7 at the time of writing. It matters to terat for one reason:
it is another harness terat can ask, not a way to make terat itself faster.

That distinction is the whole point of this note. A faster agent does not make
terat faster. In the 2026-12-22 direct-versus-terat run (see `docs/speed.md`),
terat added about 19ms for fast-acp, 54ms for pi and 27ms for zerostack on an
instant endpoint. A turn is dominated by the agent and model, so a smaller,
quicker agent is the only lever that moves what you wait for.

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

Measured on this machine on 2026-12-22 with the local fake model answering
instantly (n=15 interleaved runs; full method and min values in `docs/speed.md`):

| what | direct | through terat | added | share |
| --- | ---: | ---: | ---: | ---: |
| fast-acp | 4.89 ms | 23.89 ms | +19.09 ms | 80% |
| pi | 269.39 ms | 325.36 ms | +54.32 ms | 17% |
| zerostack | 53.37 ms | 79.64 ms | +26.96 ms | 34% |
| `zerostack --version` (cold start) | 6.36 ms | — | — | — |

Against the real endpoint configured here (n=15), the paired added cost was
+119ms for fast-acp, +48ms for pi and +19ms for zerostack; model wait was
1.2-1.5s per request, so the wrapper was 10%, 3% and 1% of a real turn.

An earlier date-timed run with a stub put terat's floor at 95ms and zerostack
through terat at 136ms with Exa off; those absolute numbers came from a
different terat and paid for `date` twice per sample. The fix that mattered was
still zerostack's default Exa MCP server, described below.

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
from 1405ms to **136ms** in that older run, which was terat's own 95ms plus about
40ms of zerostack at the time.

That makes the honest answer to "is it faster" a qualified yes: as shipped it is
slow because of Exa. With Exa off it is quick — 53ms direct in the current
instant-endpoint run — but not the lightest: fast-acp is 5ms direct and 24ms
through terat, while pi is slower at 269ms and 325ms. zerostack's wrapper share
(34%) sits between fast-acp's (80%) and pi's (17%).

### Measure the harness before you measure the thing

A first attempt reported 6.4s for an instant model. That was not zerostack. The
fake server had sent `Content-Length: 57` for a 46 byte body, so the client waited
for bytes that never came, and the number was the timeout. The fix was to build
the body first and send its real length. Recorded because a wrong harness produces
a confident wrong number, and this repo has lost time to exactly that before.

## Comparing agents

`test/bench-agents.sh` runs each of fast-acp, pi and zerostack directly and
through terat, alternating the order, and prints median and minimum per path,
the added cost and the wrapper share, plus each agent's cold start:

```sh
TERAT_URL=http://127.0.0.1:8934/v1 TERAT_KEY=sk-probe TERAT_MODEL=fake \
    test/bench-agents.sh fast-acp pi zerostack
TERAT_BENCH_RUNS=15 test/bench-agents.sh fast-acp pi zerostack
```

Point it at a local server to measure process and wrapper overhead with the model
removed, or at a real endpoint to measure what a user waits for. fast-acp, pi and
zerostack are installed on this machine and now have direct-vs-terat numbers;
`claude`, `codex`, `opencode` and `dsh` are still not installed, so they cannot be
included in that table yet.

## Verdict

Worth keeping as a seventh agent. With Exa off it is quick (53ms direct in the
instant turn) and it takes the endpoint, key and model from terat with nothing to
configure by hand. It is not the smallest overhead: fast-acp is lighter both
directly and through terat, while pi is slower on this endpoint. The missing
comparison now exists for fast-acp, pi and zerostack; claude, codex, opencode and
dsh are still not installed, so they remain unmeasured.

```sh
TERAT_URL=http://127.0.0.1:8934/v1 TERAT_KEY=sk-probe TERAT_MODEL=fake \
    sh test/bench-agents.sh fast-acp pi zerostack
```
