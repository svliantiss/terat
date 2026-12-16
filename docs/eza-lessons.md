# What eza teaches, and what it does not

eza is worth studying because it won a fight that looks impossible: it displaced a
command that ships with every Unix in the world and that nobody has a reason to
think about. How it did that is a template. What it did *not* do is the more
useful half of the lesson, because the obvious reading of "eza replaced `ls`, so
we replace `zsh`" is wrong, and the wrongness is structural rather than a matter
of effort.

## What eza did

Its own README states the project in one line:

> **eza** is a modern alternative for the venerable file-listing command-line
> program `ls` ... It's **small**, **fast**, and just **one single binary**.

And about compatibility, quoting Douglas Adams:

> eza's options are almost, but not quite, entirely unlike `ls`'s.

That second line is the interesting one. eza broke flag compatibility on purpose,
where breaking it bought something, and then documented precisely where. Adoption
costs one line in a shell config (`alias ls=eza`) and nothing else changes.

## The distinction that decides everything

`ls` is a **leaf**. It is a pure function of its arguments and environment:
invoked, writes to stdout, exits, carries no state into the next call.

`zsh` is the **root**. It owns the line editor, job control, history, expansion,
builtins, signal handling, and it is the process that spawns everything else.

Replacing a leaf is rewriting one function. Replacing the root means replacing the
runtime that every other thing is loaded *into*. There is no `alias zsh=eza` that
leaves the rest working: the moment the shell is not zsh, every zle widget, every
completion function, starship's prompt, `zsh-autosuggestions`, and terat's own ask
mode stop being loadable at all.

eza's trick works *because* it stays inside the shell. It is a better leaf, not a
new root.

## The four lessons that do transfer

| eza | terat today |
| --- | --- |
| One single binary, no runtime | `sh` + `awk` only, no build step |
| Better defaults, not more flags | terat hints on by default |
| One config file in XDG, env still wins | `~/.config/terat/settings`, `TERAT_*` wins |
| Documented deviation from `ls` | encoded in `agent_cmd`; the call table is in [`harnesses.md`](harnesses.md), with stale rows still to fix |

### 1. Stay inside the host, and hand it back cleanly

This is the eza shape applied to a shell: terat registers zle widgets and gives
the line back, rather than replacing the prompt.

```zsh
# terat.zsh:350
zle -N _terat_tab
bindkey '^I' _terat_tab
```

The harder half of staying inside is yielding control when terat is *not* active.
Ask mode takes over the prompt region, so it has to suppress the host's plugins
while it is on, and restore exactly what the user had when it is off:

```zsh
# terat.zsh:231
_terat_plugins() {
	if (( TERAT_MODE )); then
		_terat_hl=${(j: :)ZSH_HIGHLIGHT_HIGHLIGHTERS-}
		_terat_as=${(j: :)ZSH_AUTOSUGGEST_STRATEGY-}
		ZSH_HIGHLIGHT_HIGHLIGHTERS=()
		ZSH_AUTOSUGGEST_STRATEGY=()
		POSTDISPLAY=
		region_highlight=()
		unsetopt histexpand
	else
		[[ -n $_terat_hl ]] && ZSH_HIGHLIGHT_HIGHLIGHTERS=(${=_terat_hl})
		[[ -n $_terat_as ]] && ZSH_AUTOSUGGEST_STRATEGY=(${=_terat_as})
```

**Measured gap, 2026-12-16:** the shipped hints extension does not yet satisfy
this section. Sourced by default, it rebinds `^I` without saving the previous
widget, so completion stops (`echo #hel<Tab>` stays `#hel`), and it replaces
`zle-line-pre-redraw` instead of chaining, so syntax highlighting is lost. That
is the "extension that fights the host" failure this essay warns against, and
it is the first fix before feature work: save and chain the previous Tab widget,
chain the pre-redraw hook, or do not bind `^I` at all when there is no fix.

An extension that fights the host loses. eza is a separate process and cannot
fight; terat shares the shell and therefore has to be disciplined about it.

### 2. No runtime is a feature, not a shortcut

`AGENTS.md` calls this the constraint that must not break: no `node`, no `python`,
no `jq`, no package manager, no build step. eza's equivalent is a static binary.
Both answers exist because the tool has to work on a machine where nothing has
been installed for it.

```sh
# terat:1
#!/bin/sh
```

The cost is real and measured elsewhere: the answer extraction itself is one
`awk` ([`docs/speed.md`](speed.md)), but a full run still starts the shell and
the utilities around it. The 2026-12-16 audit measured about eleven external
processes for a trivial stub question under a full PATH shim, while the zsh
prompt path was cut to under 0.2 ms when nothing failed. Read "one process" in
`docs/speed.md` as the extraction step, not the whole run; those numbers need a
fresh measurement before they are quoted. eza pays a compiler once; terat pays the kernel
every time. That trade is deliberate, and `docs/fx-performance.md` records what it
buys and what it costs. It is not something to "fix" by adding a runtime.

### 3. Better defaults beat more flags

eza shows colours and file types by default; `ls` does not. The feature is not new
capability, it is not making the user ask. terat moved the same way when the
terat hints stopped being an opt-in extra:

```sh
# install.sh:319
want_hints=1
[ -n "${TERAT_NO_HINTS:-}" ] && want_hints=''
```

Default on, one environment variable to leave it out. The default is the product.

### 4. One config file, and the environment wins

eza reads `theme.yml` from `$XDG_CONFIG_HOME/eza`, and keeps environment variables
taking precedence for backwards compatibility. terat reached the same design
independently: one `key=value` file, now read once by a builtin `read` loop in
`cfg_load` (line 97), so no awk process is needed for the common path.

```sh
# terat:97 (cfg_load)
while IFS= read -r _cfg || [ -n "$_cfg" ]; do
	case $_cfg in
	*=*)
		case ${_cfg%%=*} in
		url) cfg_url=${_cfg#*=} ;;
		key) cfg_key=${_cfg#*=} ;;
		model) cfg_model=${_cfg#*=} ;;
		esac ;;
	esac
done <"$terat_cfg"
```

with the environment layered on top so a one-off run needs no file edit
(line 1272):

```sh
cfg_url=${TERAT_URL:-$cfg_url}
cfg_key=${TERAT_KEY:-$cfg_key}
cfg_model=${TERAT_MODEL:-$cfg_model}
```

Environment-wins is also a loader rule, not just these three lines: the `.env`
tracing loader must not override a value the caller already exported; that is
not guaranteed by the current loader and is an open fix.

### 5. The gap: document where terat deviates

eza documents its divergences from `ls`. terat's divergences from each agent's
native CLI are encoded in one function and have a first table in
[`harnesses.md`](harnesses.md). That table and its agent counts are stale in
places and still lack the reason behind each flag; this is the current case:

```sh
# terat:63
agent_cmd() {
	case $1 in
	pi) echo 'pi -p --mode json' ;;
	claude) echo 'claude -p' ;;
	codex) echo 'codex exec --skip-git-repo-check' ;;
	opencode) echo 'opencode run' ;;
	grok) echo 'grok -p {}' ;;
	zerostack) echo 'zerostack -p {}' ;;
	dsh) echo 'dsh --profile headless {}' ;;
	fast-acp) echo 'fast-acp -p {}' ;;
	*) return 1 ;;
	esac
}
```

Every line there is a decision about how to get machine-readable output out of a
tool that was not designed to be driven. That is the most reusable knowledge in
the repo; writing the reason for each flag, not only the flag, is the docs pass.

## Why "replace zsh" is the one lesson eza does not teach

Replacing the shell is a different order of problem: a language, an interactive
protocol (prompt redraw, cursor position, line editing, escape sequences), job
control, and a plugin ecosystem that expects to be loaded by *this* shell.

This repo already researched it and closed the question. `docs/shells.md` holds the
measured compatibility matrix; `docs/shell-ask-mode-research.md` holds the
porting analysis. The outcome: the `terat` command works in fish and nushell, ask
mode is zsh-only, and the decision was to skip both. The reason is not effort. It
is that nushell has a permanent capability gap, no edit action can write a string
into the line buffer, which makes `!cmd` and `@file` impossible there rather than
merely unfinished.

Per `AGENTS.md`, that question is settled and should not be reopened without new
evidence. Nothing in eza is new evidence: eza replaced a leaf.

## The useful reframing

The transferable move is not "replace the shell". It is "be present at the moments
people type most often, and be a leaf while doing it". `ls` is typed constantly and
does nothing clever. eza made the constant thing better.

terat's equivalent is that a question to an agent is now a keystroke rather than a
new terminal, a `cd`, and a CLI incantation. That is a leaf-shaped improvement made
from inside the shell, which is exactly the eza pattern, and it is already done.

What is left is smaller and real: document the deviations, keep defaults good, and
keep every extension loadable from one config with an escape hatch.

## Sources

- eza README: https://github.com/eza-community/eza
- `docs/harnesses.md` for the agent call table (the facts there are being
  refreshed in the next docs pass)
- `docs/shells.md` for the measured fish and nushell matrix
- `docs/shell-ask-mode-research.md` for the porting analysis and `TERAT_SHELL_BIN`
- `docs/fx-performance.md` for what the no-runtime choice costs per run
- `AGENTS.md` for the constraint, and for which questions are already settled
