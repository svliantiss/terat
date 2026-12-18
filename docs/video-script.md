# terat — “Say Hello World”

### 60-second AI video script

**Format:** 16:9 master (1920×1080), 24 fps. Optional 9:16 reframe (1080×1920) for Shorts/Reels; keep the terminal top-third and the feature caption bottom-third.

**Tone:** one window, one prompt, one clean answer. No desktop clutter, no code storms, no split-screen chaos. The product is the prompt you already use; the answer is ordinary stdout that stays in scrollback.

---

## The look

- A single modern terminal window floating over a deep charcoal field (`#0B0D10`), with a soft warm edge light and a very shallow depth of field. No visible desktop, dock, browser, menu bar, or notifications.
- Terminal text is real screen capture, or a crisp composite recorded through a real terminal. AI generation supplies the atmosphere, hardware transitions, light, and motion plates; it must never be the source of readable terminal text.
- Prompt in plain shell: `~/demo ❯`
- Prompt in AI mode: `~/demo ✦` (`TERAT_SYMBOL='✦'`, `TERAT_GLYPH='❯'`)
- Monospace font: SF Mono or JetBrains Mono, 26–30 px at 1080p. Terminal window shows roughly 14 lines, with generous padding and only the lines for the current beat.
- One accent colour for type-on text and the glyph: warm amber. Everything else is off-white on charcoal. Emoji are the only colour explosion, and only in the weather answer.
- Every terminal beat starts clean: `clear`, cursor at a fresh prompt, no leftover command. Type-on speed is 16–20 characters per second with natural tiny pauses.

---

## Audio direction

**No voiceover.** The film is music-led. Optional micro-captions outside the terminal (bottom-left, 11 px, letter-spaced) name a feature once; never caption every line.

Music builds in one layer per terminal:

| Time | Music / sound |
| --- | --- |
| 0:00–0:02 | Warm analog hum, one low piano note, soft tape hiss. |
| 0:02–0:04 | Muted synth arpeggio enters. |
| 0:04–0:05.3 | Light shaker joins; pulse quickens a little. |
| 0:05.3–0:06.3 | Final layer + riser. Peak tension on the Ghostty frame. |
| **0:06.3** | **Hard filter-out: every music element sweeps out as the Rex terminal flashes in. One clean bell ping (sine around 1.2 kHz, short octave shimmer, 0.35 s decay).** |
| 0:06.3–0:06.8 | Ping tail, then 0.4 s of near silence. Cursor blinks in Rex. |
| 0:06.8–0:16 | Warm pad returns under the answer and weather beat. |
| 0:16–0:26 | Pad + gentle pulse under the five provider cuts. No whooshes; cut on the beat. |
| 0:26–0:50 | Thinner pulse for the `@`, `@@`, and Tab beats. Only tiny, dry key ticks; no extra chimes. The Rex ping stays unique. |
| 0:50–1:00 | Pad resolves to the tonic under the end card; clean tail. |

**AI music prompt:** minimal cinematic electronic spot, 72 BPM: warm analog pad and felt piano, adding soft arpeggio, shaker, and a rising texture over six seconds; abrupt low-pass/filter sweep to silence at 6.3 seconds with a single bright bell ping; soft pad returns; resolve warm at 60 seconds; no vocals, no drums drop, no whooshes.

---

## Shot list

| Time | Picture / transition | Terminal action (exact) | Sound |
| --- | --- | --- | --- |
| **0:00–0:02.3** | Cold open. An early Apple Terminal window with aqua pinstripes and brushed-metal chrome glows in warm tungsten light. Slow push-in. The same window geometry will carry through every terminal change. | Prompt `~/demo ✦`. Type `Say`. (Ask mode is already on for the opening take; the line is clean and empty before typing.) | Warm hum + first piano note. |
| **0:02.3–0:04.0** | Match cut on the cursor: current macOS Terminal.app, dark profile, modern title bar. The text already typed remains: `Say`. | Type ` Hello`. | Synth arpeggio enters. |
| **0:04.0–0:05.3** | Match cut: iTerm2, dark and lean, tabs hidden. Same window geometry and text. | Type ` World`. | Shaker enters. |
| **0:05.3–0:06.3** | Match cut: Ghostty, native dark chrome, angular and fast. The line is complete: `Say Hello World`. Cursor blinks once. | Hold. Do not press Return yet. | Final layer + riser at peak. |
| **0:06.3–0:06.8** | **The Rex flash.** The frame snaps to Rex: a brief, bright terminal-card flash (Rex mark or clean white pulse), then resolves to a dark Rex terminal. All music is gone. The full frame is calm and quiet. | Prompt `~/demo ✦ Say Hello World`; cursor blinks. | **Filter-out + one ping.** Then near-silence. |
| **0:06.8–0:07.2** | Hold Rex terminal. No cut. | Press Return. | Near-silence; only key tick. |
| **0:07.2–0:11.5** | Clean reveal, lines appear as if streamed, with a soft cursor tail. Nothing else on screen. Hold. | Answer, two lines:<br>`Terat: Hello world, I’m Terat 👋`<br>`How can I help you today?` | Warm pad returns. Hold to 0:11.5. |
| **0:11.5–0:16.0** | Same window; temperature of the light warms slightly. Clean weather beat. | Clear; prompt `~/demo ✦`. Type `Whats the weather today`; Return.<br>Answer (record in Amsterdam, or use the live Amsterdam result):<br>`Terat: ☀️ Amsterdam: 12°C, light breeze 🍃`<br>Record-day note: replace the sample value with the actual live line. | Pad continues. No extra chime. |
| **0:16.0–0:18.0** | Provider 1/5. Normal terminal chrome; title bar reads `Claude`. No extra UI. | `~/demo ✦` Type `Explain this function.`; Return.<br>`Claude: It reads the flags, builds a command, and returns it.` | Beat 1 of provider pulse. |
| **0:18.0–0:20.0** | Provider 2/5. Title bar reads `Codex`. Hard cut on the beat, same window position. | Type `Why is this test flaky?`; Return.<br>`Codex: It shares one temp file between tests. Use a unique temp dir.` | Pulse continues. |
| **0:20.0–0:22.0** | Provider 3/5. Title bar reads `Pi`. | Type `Where is logging configured?`; Return.<br>`Pi: In config/log.toml, one level per module.` | Pulse continues. |
| **0:22.0–0:24.0** | Provider 4/5. Title bar reads `DeepSeek Harness`. | Type `What does this stack trace mean?`; Return.<br>`DeepSeek Harness: A nil map lookup in plan.go:42.` | Pulse continues. |
| **0:24.0–0:26.0** | Provider 5/5. Title bar reads `OpenCode`. Then a clean cut back to an empty plain shell. | Type `Find the auth entry point.`; Return.<br>`OpenCode: src/auth/mod.rs: authenticate().` | Last pulse beat; cut clean. |
| **0:26.0–0:31.5** | Plain shell, no AI mode. Small outer caption fades in bottom-left: **`@` one question, no mode**. | Prompt `~/demo ❯`. Type `@what does this project do?`; Return.<br>`Terat: It asks your coding agent from the shell you already use.`<br>Prompt returns as plain `~/demo ❯`. | Thin pulse. |
| **0:31.5–0:38.0** | Plain shell. Small outer caption: **`@@` AI mode**. Hold two beats on the prompt change. | Prompt `~/demo ❯`. Type `@@` (no Return). The prompt glyph morphs from `❯` to `✦` with a tiny amber bloom; no extra row appears. Type `What should I read first?`; Return.<br>`Terat: Start with README.md, then docs/speed.md.`<br>Press empty Return (or Ctrl+C). The glyph morphs back to `❯`. | Music opens slightly; no new SFX. |
| **0:38.0–0:44.0** | Plain shell. Caption: **auto-suggestion + Tab**. | Prompt `~/demo ❯`. Type `gti status`; Return.<br>Error: `zsh: command not found: gti`<br>A dim suggestion appears after the cursor: `git status`. Hold 0.5 s. Press Tab; the line becomes `git status`; the suggestion disappears. Return.<br>Clean output:<br>`On branch main`<br>`nothing to commit, working tree clean` | Dry key ticks only. |
| **0:44.0–0:50.0** | Plain shell. Caption: **error → right command → Tab → works**. | Prompt `~/demo ❯`. Type `mkdir build/video`; Return.<br>Error: `mkdir: build: No such file or directory`<br>Suggestion: `mkdir -p build/video`<br>Press Tab; the line becomes `mkdir -p build/video`; Return. Prompt returns cleanly.<br>Type `ls build`; Return.<br>`video` | Dry key ticks only. |
| **0:50.0–1:00.0** | Terminal fades to charcoal; clean end card. No terminal chrome, no icons. | Large lowercase wordmark: **terat**<br>Line: **Ask from the shell you already use.**<br>Small line: `@ one question · @@ AI mode · Tab to fix`<br>URL: **terat.abslm.nl**<br>Hold 4 seconds. | Pad resolves; clean final tail. |

---

## On-screen micro-captions

Keep these outside the terminal, lower-left, small and quiet, fading in for 1.5 s and out before the next beat. If the edit feels busier with them, remove all except the three feature names:

- `@` one question, no mode
- `@@` AI mode
- auto-suggestion + Tab
- error → right command → Tab → works

No other captions. No arrows. No emoji in captions.

---

## Production notes: recording the real thing

- Install terat with the installer or checkout, source `terat.zsh` and the default Tab hints.
- Film styling: `TERAT_SYMBOL='✦'`, `TERAT_GLYPH='❯'`, minimal prompt `~/demo ❯`, dark terminal profile, one window, tabs hidden, 26–30 px type.
- Intro and weather: set `TERAT_NAME=Terat` so the answer label matches the brand story. Enter ask mode with `@@` and clear the line before the opening take; press Ctrl+C to leave ask mode for the plain-shell beats.
- Weather: record in Amsterdam (or ask for Amsterdam explicitly if the model needs the location). The line in the script is a sample; use the live output of `terat "Whats the weather today"` from the recording day. If the live answer has more than one line, keep only the clean one-sentence version on screen.
- Providers: each vignette is recorded with that provider configured. Use `terat set agent claude`, then `codex`, `pi`, `dsh`, `opencode` (and return to the desired default afterwards). Leave `TERAT_NAME` unset for those takes so the answer prefix and title bar show the provider name; the prompt glyph `✦` still marks terat. The questions and replies in the script are demo copy; keep the recorded replies to one short sentence each.
- `@` beat: use a plain shell prompt, single `@`, no ask mode. The leading `@` is the one-question gesture, not part of the question.
- `@@` beat: start from plain `~/demo ❯`; type `@@`; the second `@` enters ask mode and the glyph changes to `✦`; ask one question; leave with empty Return or Ctrl+C and show the glyph changing back.
- Tab beats: run in a clean temporary directory. `gti status` must be an unknown command for the typo hint; `mkdir build/video` must fail because `build` does not exist. Tab-to-fix is deterministic, local, and uses no model or network. After recording, clean up the demo directory off-camera.
- For a believable clean look, record each beat separately with `clear` between them and cut in the edit; do not record one long session.
- Screen capture at 60 fps and conform to 24 fps; keep the cursor visible and disable terminal bell sounds.

## AI generation notes

Use AI video for the **world around the terminal**, not for the terminal transcript. The text must stay legible; generated lettering will not.

**Global look prompt:** “cinematic product film, deep charcoal studio void with soft warm rim light, a single floating glass-like terminal window, shallow depth of field, subtle film grain, calm and precise, no desk clutter, no browser chrome, no icons, no extra windows.”

**Negative prompt:** readable fake text, garbled letters, extra menu bars, desktop icons, notifications, split screens, hands, keyboards, cables, code storms, blue neon hacker aesthetic, fast camera whips, glitch effects, watermarks.

**Per-scene generation prompts:**

1. **Old Apple Terminal:** “Early-2000s Apple Terminal window, aqua pinstriped title bar and brushed metal chrome, centered in a warm tungsten pool of light, slow push-in, 16:9, cinematic, blank screen plate for compositing.”
2. **Modern Terminal:** “Current macOS Terminal window, dark profile, clean modern title bar, centered in a deep charcoal void, soft cool rim light, same camera position, 16:9.”
3. **iTerm2:** “Minimal dark iTerm2 window, slim chrome, tabs hidden, centered, deep charcoal void, soft warm edge light, same framing.”
4. **Ghostty:** “Native dark Ghostty terminal window, angular clean chrome, centered, deep charcoal void, light catching the title bar, same framing.”
5. **Rex flash:** “Instant white-to-charcoal terminal flash with a minimal Rex mark resolving into a dark terminal window, centered, same framing, one clean light pulse, no glitch noise.”
6. **End card:** “Empty charcoal field with warm vignette, subtle film grain, space for a centered lowercase wordmark, calm final frame.”

Composite the actual recorded terminal text into those plates, or use them as backgrounds behind real screen capture. The result should feel like one continuous window changing its shell, not four different products.

---

## Final copy

> **terat**
> Ask from the shell you already use.
> `@` one question · `@@` AI mode · Tab to fix
> terat.abslm.nl
