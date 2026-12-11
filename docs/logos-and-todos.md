# Agent logos before the name, and a one line todo display

Two more extensions on top of terat, both following the same rule as
`docs/actions-and-hints.md`: the base stays as it is, and nothing is added that
needs a new runtime.

No middle dots and no em dashes are used in this document.

## Part one: the agent logo

### Where it goes

The name is printed in exactly one place, and it is a two branch `case`:

```sh
label() {
	case ${ans%%[![:space:]]*} in
	'') printf '%s: %s\n' "${TERAT_NAME:-Pi}" "$ans" ;;
	*) printf '%s:%s\n' "${TERAT_NAME:-Pi}" "$ans" ;;
	esac
}
```

`TERAT_NAME` is already resolved from the agent before this runs:

```sh
TERAT_NAME=${TERAT_NAME:-$(agent_name "$agent")}
```

so a logo needs no new plumbing. It is a prefix inside `label()`, and the agent
identity is already in `$agent`, `$TERAT_AGENT` and `$TERAT_NAME`.

`agent_name` already knows every agent terat supports: `pi` gives `Pi`, `claude`
gives `Claude`, `codex` gives `Codex`, `opencode`, `grok`, `dsh`. That is the
exact switch a logo table keys off.

### The one real problem: `fold` counts characters, not columns

The answer is wrapped before printing:

```sh
label | fold -s -w $((cols - 1))
```

`fold` counts differently depending on the locale, and a terminal always renders
**columns**. Measured on this machine, and the second row is the surprise:

```
LC_ALL=C:       4 block chars -> wc -m = 12   fold -w 2 leaves the line intact
LC_ALL=*.UTF-8: 4 block chars -> wc -m = 4    fold -w 2 gives ██ / ██
```

Under `LC_ALL=C`, `fold` counts bytes, so a two glyph line already exceeds a
small `-w` and gets emitted unsplit: the answer silently stops wrapping at all
instead of wrapping wrong. Under UTF-8 it counts characters and wraps correctly.

So in a `C` locale the failure mode is **no wrapping**, not mojibake. That still
matters, because an unwrapped long answer is what produces the stray row after
the answer, which is the defect already tracked. The conclusion is unchanged: a
multi byte logo needs the locale to be known, and the tool must not assume it.
That is the rule terat already applies to its own spinner:

```sh
case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
*[Uu][Tt][Ff]*8*) frames='⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏' ;;
*)                frames='- \ | /' ;;
esac
```

A logo must follow the same rule: a real mark only in a UTF-8 locale, an ASCII
fallback otherwise. That is not a new convention, it is the existing one.

Beyond the locale, there are two independent constraints.

- Colour has to be excluded from the width calculation. Measured:

```
$ printf '\033[32mPi\033[0m: a long answer...' | fold -s -w 20
^[[32mPi^[[0m: a long
```

`fold` counted the escape as 7 characters, so `Pi` was treated as 9 columns wide
instead of 2. Any coloured logo therefore reduces the wrap width by the length of
its escape codes. Either emit the logo outside the folded region, or compute the
width yourself.

- Any glyph that is not one **column** makes the line render wider than `fold`
  believes, so a long answer wraps one column late and the trailing text can push
  the terminal to wrap on its own, which is how a single stray row appears after
  the answer. That defect is already tracked; this feature must not add to it.

The clean shape is to logo the **label only**, and fold only the answer:

```sh
logo() { ... }              # prints the coloured mark, no newline
label() { printf '%s' "$(logo)$name: "; printf '%s\n' "$ans"; }
```

and pre shrink the answer by the visible width of the logo before folding. Since
the prefix is a known constant, that is one subtraction, not a width library.

## Why not the real SVG

This is the obvious question, and the answer is not "SVG is hard", it is that a
terminal cannot consume an SVG at all.

An SVG is a document, not pixels. Ghostty, Kitty and iTerm2 speak the Kitty or
iTerm inline image protocol, and those protocols transmit **raster** data (PNG,
or raw RGB), base64 encoded, in band. Measured cost of the smallest honest case:

| approach | bytes on the wire |
| --- | --- |
| Nerd Font codepoint | 4 bytes of UTF-8 |
| 16x16 RGB inline image | about 1064 bytes base64 |

So a one cell logo as an image costs roughly 250 times a codepoint, needs the
terminal to support the protocol, needs the image transmitted on every repaint,
and lands in the middle of a line whose width terat computes in characters. It
is the wrong tool for a two character prefix.

### What is actually available, in order of fit

**1. Nerd Font codepoints, when the font has the brand.** The user's terminal here
is `Cascadia Code` backed by `CaskaydiaCoveNerdFont-Regular.ttf`, which contains
3500 private use glyphs. Measured advances are exactly one column:

```
fa-robot        advance=1200 / unitsPerEm=2048 -> 0.59 em, one column
cod-sparkle     advance=1200                   -> 0.59 em, one column
md-pi           U+F03FF (plane 15)             -> 0.59 em, one column
```

That is the ideal shape: a real brand mark, one column, four bytes, no protocol
support needed. The catch is coverage, and it is asymmetric. Grepping the font's
14724 glyph names:

| brand | glyph present |
| --- | --- |
| github | yes, 16 spellings |
| python | yes, 5 spellings |
| apple | yes, 21 spellings |
| linux | yes, 137 spellings |
| **claude / anthropic** | **none** |
| **openai** | **none** |
| **opencode / grok / codex / dsh** | **none** |

So Nerd Fonts give real logos for the big consumer brands but **not** for any of
the six agents terat drives. `md-pi` is the Greek letter pi from Material Design
icons, not a Pi agent mark. A Nerd Font logo table would therefore be honest for
terat's own favicon and empty for five of its six agents.

**2. A bundled asset set, shipped with the installer.** Since text cannot carry a
brand mark that the font lacks, the only way to show the real Claude or Codex
logo is to ship pixels. That is possible and it is not absurd: a 16x16 PNG per
agent is under 100 bytes raw, and there are six agents. But it means:

- the installer gains an assets directory, so terat stops being two scripts
- the logo only appears on terminals that implement an image protocol, so the
  fallback is still needed for every other terminal, including over SSH
- the image has to be positioned mid line, which fights the `fold` width model
- a licence question per brand mark

That is a genuine feature and a genuine cost. It is defensible if the exact brand
artwork is the point, and the honest framing is "an optional image mode", not
"the logo".

**3. Inline half blocks rendered from the real logo at install time.** A 2x3 or
3x3 cell rendering produced once, from the brand SVG, and pasted into the script
as text. This keeps everything in the two files, keeps the width at one column per
glyph, and gives a recognisable silhouette rather than a symbol. It costs a small
ASCII art table per agent, and it degrades to the ASCII fallback or to nothing in
a non UTF-8 locale. For a terminal tool, this is the best real-logo option: it is
the trick neofetch and btop use, and it needs no protocol, no asset file, and no
network.

Recommended: **3 for a real logo, 1 for anything with a Nerd Font glyph, and a
plain ASCII letter as the universal fallback.** Ship the shape table, gate it on
the locale, and let `NO_COLOR` strip the colour. Do not ship SVGs, because no
terminal reads them, and do not ship PNGs by default, because that turns a two
file program into a program with an asset pipeline.


### The logo table

A `case` on `$agent` returning a short string. Two tiers, because the coverage is
not uniform: a Nerd Font glyph where one exists, an inline block silhouette
otherwise, and a plain letter if neither is safe.

| agent | tier | mark | why |
| --- | --- | --- | --- |
| `pi` | block silhouette | `▄█` | the two leg bar mark already used in `demo.sh`; `md-pi` is the Greek letter, not this agent |
| `claude` | block silhouette | 3x2 shape | no Nerd Font glyph exists for claude or anthropic |
| `codex` | block silhouette | 3x2 shape | no Nerd Font glyph exists for openai |
| `opencode` | block silhouette | 3x2 shape | no Nerd Font glyph |
| `grok` | block silhouette | 3x2 shape | no Nerd Font glyph |
| `dsh` | block silhouette | 3x2 shape | no Nerd Font glyph |

The Nerd Font tier is available for terat itself or for any future agent whose
brand does have a glyph (`github`, `python`, `apple`, `linux` all do), but for the
current six, the block silhouette is the only tier that produces a real mark.

Cost: about 12 lines of shell plus one short shape string per agent, one `case`,
no data file, no asset directory. Colour is optional and should be off by
default so a pipe stays clean:

```sh
[ -t 1 ] || return 0        # no logo when not a terminal
[ -n "${NO_COLOR:-}" ] && return 0
case ${LC_ALL:-${LC_CTYPE:-${LANG:-}}} in
*[Uu][Tt][Ff]*8*) ;;        # real mark
*) mark='>' ;;              # ASCII fallback, same rule as the spinner
esac
```

That guard matters here specifically. `terat` is used in pipes and in
`$(...)`, and a coloured block mark in a captured string is corruption. There is
no `NO_COLOR` or `TERAT_PLAIN` handling anywhere in the codebase today, so this
would be the first use of the convention, and it should be honoured properly
when it is introduced.

### What the logo must not do

- It must not change the number of lines the answer occupies. A logo is a prefix,
  not a new row, or every downstream gate about blank rows needs revisiting.
- It must not appear in the ACP path. That path emits `agent_message_chunk` with
  the answer text, and a logo would end up inside an editor's chat buffer. Logo
  only where the answer is printed to a terminal, which is `label`, and `label` is
  already terminal only.

## Part two: one todo item at a time, numbered

### The blocking fact, measured first

The screenshot shows a client rendering a structured todo list with counts. I ran
the real agent and read the actual event stream rather than assuming the shape.

```
$ printf 'Create a todo list with 3 items...' | pi -p --mode json > raw.jsonl
```

Every top level event type in that capture:

| type | count |
| --- | --- |
| `message_update` | 45 |
| `message_start` | 5 |
| `message_end` | 5 |
| `turn_start` | 2 |
| `turn_end` | 2 |
| `session` | 1 |
| `agent_start` | 1 |
| `tool_execution_start` | 1 |
| `tool_execution_end` | 1 |
| `agent_end` | 1 |
| `agent_settled` | 1 |

There is **no todo event and no plan event.** Grepping the whole capture for
`todo`, `task`, `tasks`, `plan` or `steps` as keys returns nothing. The only
thing that happened is that the agent called its ordinary `write` tool, seven
times, and wrote a file:

```
toolName: write
args: {'path': '/private/tmp/todo/todo.md', 'content': '# Bookshelf Organisation\n\n- [ ] Clear the shelves...'}
```

So in this harness there is nothing to display. A todo panel here would have to
be built from either the `write` tool's content, which is guessing, or from
`tool_execution_start` names, which is a different feature.

Note also that `claude` and `codex` do not even give structured output under
terat. Only `pi` is invoked with machine readable output:

```sh
pi)     echo 'pi -p --mode json' ;;
claude) echo 'claude -p' ;;
codex)  echo 'codex exec --skip-git-repo-check' ;;
```

`claude` supports `--output-format stream-json`, but terat does not pass it. So
for every agent except `pi`, `$tmp` is human text and there are no events to read
at all. That is the honest scope of this part: it can only work for `pi` until
the other commands are given a structured mode, which is a separate change with
its own risk.

The screenshot's rendering is therefore a client side product fed by an agent
that does emit plan updates, which `pi` under terat does not. Reproducing the
screenshot is not a display problem here, it is a missing event source.

### What can be built today, honestly

Given `$tmp` is being written incrementally (measured: created at 09:19:53, last
written at 09:20:02, so it is a live file, not a single write at the end), and
given `tool_busy` already reads it mid run:

```sh
s=$(grep -c '"type":"tool_execution_start"' "$tmp")
e=$(grep -c '"type":"tool_execution_end"' "$tmp")
```

a numbered activity line is possible without any new event type. One item at a
time, numbered, no decoration:

```
1 Bash
```

and as each tool finishes, the number advances:

```
2 write
```

That is the requested shape, using the data that actually exists: sequence of
tools. It is not a todo list, and it should not be labelled as one, because the
agent never said what its plan was.

The display slot is the spinner line, which already exists and already polls. No
repaint, no cursor arithmetic, no new row.

### If a real todo list is wanted

It needs the agent to emit the events. Three options, in order of honesty:

1. **Ask `pi` for a plan tool.** If `pi-bridge` or a plan extension exposes a
   todo tool, its calls arrive as `tool_execution_start` with a `toolName` of
   that tool and the items in `args`. Then the display is a parse of `args`, and
   the numbered format is trivial. This was not verified, because the installed
   extension list shows only `pi-bridge` and no todo tool appeared in the run.
2. **Parse the `write` tool.** When the agent writes a markdown checklist, read
   its `content` and count `- [ ]`. This works today with the data in hand, and
   it is a real trick, not a hack: the agent does write such a file. But it only
   fires if the user asked for a file, and it shows a snapshot rather than
   progress.
3. **Derive it from tool calls.** Not a todo list. Just the numbered activity
   line described above.

Option 1 is the only one that produces the screenshot honestly.

### Numbering, and the house style

The requested format, one item, numbered, no middle dots and no em dashes:

```
1 Bash
2 write
3 Bash
```

If the item is currently running, mark it without a second column of decoration:

```
2 write ...
```

rather than a bullet or a separator. The existing spinner owns the animation, so
the number plus name is enough, and the ellipsis is plain ASCII.

## How these stay on top of terat

Same recommendation as `docs/actions-and-hints.md`, and it applies to both
features:

```zsh
(( $+functions[_terat_on_action] )) && _terat_on_action "$@"
```

one guarded line at the spinner tick, and the logo behind a single check inside
`label()`. Neither needs a new installed file, neither touches the installer, and
a user who defines nothing sees no change.

For the logo specifically there is a second, smaller option because `label()` is
already a self contained function: ship it as an environment variable,
`TERAT_LOGO=1`, read once at the top of `label()`. One `if`, no hook, nothing to
document beyond one line in the manual.

## Effort

| piece | size | risk |
| --- | --- | --- |
| logo prefix in `label()`, uncoloured | about 10 lines | low, but wrap width must be adjusted |
| coloured logo with correct width | about 25 lines | medium, `fold` counts escapes |
| locale gate plus ASCII fallback | about 6 lines | low, copies the spinner's existing rule |
| block silhouette table, six agents | about 20 lines of shape data | low, but each shape must be checked at one column per glyph |
| Nerd Font glyph tier | about 5 lines | low, but no glyph exists for any current agent |
| bundled PNG assets plus image protocol | about 120 lines plus an asset dir | high, breaks the two file shape and only works on some terminals |
| numbered tool activity in spinner | about 15 lines | low, reuses the polling loop |
| todo from a plan tool | blocked | needs the agent to emit one |
| todo from `write` content | about 30 lines | medium, only fires on file writes |

## What to build first

The numbered tool activity, because it uses data that exists and has already been
measured, and the uncoloured logo, because the width subtraction is one line.

Do not build a todo panel until an event source exists. Writing one against the
current stream means either inventing progress the agent never reported or
scraping a file the user may not have asked for, and both would be a feature that
looks right in a demo and lies in use.

## Verification notes

Run, not read:

- A real `pi -p --mode json` run captured to a file, 65 events, 11 distinct types,
  none of them todo or plan related.
- The one tool actually called was `write`, with a markdown checklist as its
  content.
- `fold` measured on ASCII, block glyphs and escape sequences: it counts
  characters, and a coloured two character word costs nine.
- `fold` measured again under both locales, because the first measurement was
  taken with `LC_ALL` unset and gave the wrong answer. Under `LC_ALL=C` it counts
  bytes and leaves a short line unsplit, so the effect is no wrapping rather than
  mojibake. Under UTF-8 it counts characters and wraps correctly. An earlier draft
  of this document claimed codepoint splitting, which was wrong and was corrected
  by reading the bytes with `od`.
- The installed font was opened with a real TrueType reader, not assumed:
  `CaskaydiaCoveNerdFont-Regular.ttf`, 14724 glyphs, 3500 private use glyphs,
  every measured brand glyph is `1200/2048` em, exactly one column.
- Glyph names grepped for every agent terat drives. `claude`, `anthropic`,
  `openai`, `opencode`, `grok`, `codex` and `dsh` all returned **zero** matches.
  `md-pi` exists but is the Greek letter from Material Design icons, and lives at
  `U+F03FF` in plane 15.
- Inline image cost computed from a real encoded buffer: 1024 base64 characters
  for a 16x16 RGB image against 4 bytes for a codepoint.
- `$tmp` confirmed incrementally written, so mid run reads are meaningful, and
  `tool_busy` already does exactly that.
- `agent_cmd` read directly: only `pi` gets a JSON mode.
- The locale gate quoted in this document is copied from `terat:1327`, which
  already does exactly this for the spinner, so the pattern is existing
  behaviour rather than a new convention.
