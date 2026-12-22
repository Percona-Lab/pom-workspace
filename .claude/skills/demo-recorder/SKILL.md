---
name: demo-recorder
description: >-
  Produce a narrated screen-recording of a PMM feature with the demo-recorder
  engine (tools/demo-recorder, driven by ./om demo). Use when the user wants an
  offline/automated demo video of a feature: deck slides plus the real UI driven
  by Playwright, with spoken narration. Covers the demo-spec format, the beat
  model, the recon workflow, state reset, the publish rules for narration, and
  the offline-voice option.
---

# Recording a feature demo

The engine lives in `tools/demo-recorder/` and is run through `./om demo`. It
produces one MP4 = an optional narrated slide deck + live scenes (Playwright
drives the real PMM UI, with a visible cursor and spoken narration over the
action), stitched in order. You write a **demo spec** for the feature; the engine
and its primitives are generic and shipped once.

## Hard rules (read before writing a line of narration)

- **Demo content is never committed.** `pom-workspace` is a public repo. Specs,
  decks, narration, scenes, reset scripts and output stay untracked (under
  `demos/<name>/`, which is gitignored, or any path you pass to `./om demo`).
  Only the engine in `tools/demo-recorder/` is tracked.
- **Narration and on-screen text are published artifacts.** They must:
  - name no other vendor's product, its agent, its docs or its concepts;
  - make **no comparisons** of any kind, named or unnamed (no "unlike other
    tools", no "other solutions") - just show and explain what the feature does;
  - contain no internal hostnames or IPs, no colleagues' names, and no details of
    unfixed security issues.

## Run it

```
./om demo setup [--tts edge|piper]    # npm packages, Chromium, the TTS venv (needs node and npm)
./om demo <name|dir> [--host <chaos host>] [--scene X] [--assemble] [--tts edge|piper] [--no-reset]
```

`./om demo` sets every config var the engine reads and points it at the local
`./om` stack (or a CHAOS host with `--host`), takes the local stack's lease when it
records locally, runs the demo's reset (skipped by `--no-reset` and `--assemble`),
then records. The engine itself reads only the environment:

| var | meaning |
|---|---|
| `OM_DEMO_URL` / `OM_DEMO_USER` / `OM_DEMO_PASSWORD` | target app + login |
| `OM_DEMO_OUT` / `OM_DEMO_WORK` | output and scratch dirs (default `<dir>/out`, `<dir>/work`) |
| `OM_DEMO_TTS` | `edge` (default, online) or `piper` (offline) |
| `OM_DEMO_VOICE` / `OM_DEMO_RATE` | edge voice + rate |
| `OM_DEMO_PIPER_MODEL` | path to a `.onnx` voice model when `--tts piper` |

Iterate on one scene with `--scene <name>` (records just that scene). `--assemble`
records nothing: it muxes any scene whose take was recorded but not muxed (its
`work/<scene>-meta.json`), then re-stitches.

### Online or offline voice

`edge` (the default) sends every narration line to Microsoft's online TTS service.
`--tts piper` speaks offline, with a Piper voice model (`.onnx`) you download once
and name in `OM_DEMO_PIPER_MODEL`; pick it when the narration should not leave the
machine.

## The demo spec (`<dir>/demo.mjs`)

Default-export an object:

```js
// The path is relative to the spec: from demos/<name>/ it is ../../tools/demo-recorder/.
import { url, clickAt, hover, terminalType, terminalClose, killModal } from '../../tools/demo-recorder/lib.mjs';

const fleet = {
  name: 'overview',
  title: 'The overview page',        // optional chapter title; defaults to the name
  url: () => url('/some/path'),      // a FUNCTION, so loading the spec needs no target
  settle: 4200,                      // ms to let the page settle before beat 0
  // noLogin: true,                  // for a page that needs no login
  // setup: async (page) => {...},   // runs once, logged in, before recording
  // login: async (page) => {...},   // override the default PMM login
  beats: [ /* see below */ ],
};

export default {
  name: 'my-feature',                // optional; defaults to the dir name
  deck: { html: 'deck.html', narration: 'narration.txt' },   // optional
  scenes: [fleet /*, ... */],
  order: [ { deck: '01-03' }, { scene: 'overview' }, { deck: '04' } ],
};
```

`order` interleaves deck slides and scenes in the final film. `{ deck: '01-03' }`
is a slide range; `{ deck: '04' }` a single slide; `{ scene: 'overview' }` a
recorded scene (matched by `name`). Omit `order` to just play the scenes in order.

### Chapters

The film carries chapter markers, the way YouTube marks its slider:

- each scene is one chapter, titled by the scene's `title` (else its `name`);
- each slide whose narration heading has a `(Title)` starts a chapter with that
  title; an untitled slide joins the chapter before it;
- a step's own `title` (`{ deck: '01-03', title: 'Why' }`) makes the whole step one
  chapter, and `chapter: false` makes it join the chapter before it.

Besides `out/<name>.mp4` with the chapters embedded (mpv, VLC and QuickTime show them),
the stitch writes `out/<name>.chapters.txt`, one `m:ss Title` line per chapter to
paste into a YouTube description or under a shared link, and `out/<name>.chapters.vtt`
for a web page's player. It warns when YouTube would ignore them: fewer than three
chapters, or one shorter than 10 s. `--assemble` adds chapters to a film already
recorded. Chapter titles are on-screen text: the hard rules above bind them.

## The beat model

A scene's `beats` is an array. Each beat is one of:

```js
// narrated beat: narration starts at the beat's start and overlaps the action;
// the beat lasts at least (narration length + a small pad), or `hold` seconds.
{ say: 'We open the panel and pick an option.',
  do: async (page) => { await clickAt(page, page.getByRole('button', { name: /open/i })); },
  hold: 2 }

// fast-forward beat: time-lapse a long operation. `before` runs at normal speed,
// then poll `until()` (the window is sped up `speed`x in the final video).
{ fastForward: {
    say: 'It runs through its steps; we fast-forward the wait.',
    before: async (page) => { await clickAt(page, page.getByRole('button', { name: /start/i })); },
    until: async (page) => (await page.getByText(/done/i).count()) > 0,
    tick:  async (page) => { await page.mouse.wheel(0, 120); await page.waitForTimeout(120); await page.mouse.wheel(0, -120); },
    speed: 10, poll: 4000, maxWait: 420000,
} }
```

Primitives from `lib.mjs`: `url(path)`, `clickAt` (moves the visible cursor then
clicks, and THROWS on a miss), `hover`, `terminalType`/`terminalClose` (an
on-screen terminal overlay - the real command runs off-screen, in your reset or a
beat's `do`), `killModal` (dialog-safe: dismisses only a PMM update modal).

## Recon: write selectors from the running UI

Don't guess selectors and don't use fixed coordinates. Drive the real UI first
(Playwright, or the browser tools), read the roles/text, then write
**role/text-based** selectors: `getByRole('button', { name: /install/i })`,
`getByText(/ready/i)`, a row located by its text. They survive layout changes;
pixel coordinates do not.

## State reset is the real work

A scene assumes a starting state (an object in a particular status, a page showing
particular data). Between takes that state drifts. Put the feature's starting
state in a **`reset.sh`** in the demo dir:

- idempotent: safe to run repeatedly; it brings the stack to the demo's start;
- it receives the same environment `./om demo` set, and `./om demo` runs it before
  recording;
- it does the off-screen work the demo depicts (e.g. creating or clearing records,
  cancelling a stuck operation, seeding fixtures).

This is usually the largest part of a demo and the first thing to get right.

## Gotchas (already handled by the engine, keep them in mind)

- Recording is 1920x1080 - you see what a user sees; write scenes for that size.
- The engine paints a dark ground before the page loads (no white flash) and uses
  a dark color scheme.
- Keep each beat's `do` close in length to its narration; trailing waits after the
  narration ends are dead air.
- Expand and scroll long lists (steps, tables) so every row is shown.
- A deck slide must fill the frame: author `deck.html` so slides use the full
  width, and it is rendered at 1920x1080.
- The engine persists metadata before muxing, so a post-processing crash never
  forces a re-record; re-run with `--assemble`.

## Deck HTML contract (optional)

If the demo has a deck, `deck.html` is a self-contained page that:

- shows slide N (1-based) when loaded with the URL hash `#<n>`, and slide 1 by
  default;
- sets `window.__deckSlides` to the total slide count.

`narration.txt` has one block per slide, each headed `## slide-NN`, optionally
followed by a `(Title)` that names the slide's chapter and is never read aloud; a
`## ---` line separates sections and is never read aloud.

### A minimal made-up deck (illustrative only - not a real demo)

```html
<!doctype html><meta charset="utf-8">
<style>
  html,body{margin:0;height:100%;background:#0b0e14;color:#e7edf5;font:28px/1.4 system-ui}
  .slide{display:none;width:1920px;height:1080px;box-sizing:border-box;padding:120px}
  .slide.on{display:block}
  h1{font-size:72px;margin:0 0 24px}
</style>
<div class="slide" data-n="1"><h1>Feature name</h1><p>One line of what it is.</p></div>
<div class="slide" data-n="2"><h1>How it works</h1><p>A second point.</p></div>
<script>
  const slides=[...document.querySelectorAll('.slide')];
  window.__deckSlides=slides.length;
  function show(){const n=Math.max(1,Math.min(slides.length,parseInt(location.hash.slice(1))||1));
    slides.forEach((s,i)=>s.classList.toggle('on',i===n-1));}
  addEventListener('hashchange',show);show();
</script>
```

```
## slide-01 (Feature name)
This is the feature. Here is what it does in one sentence.

## slide-02 (How it works)
And here is the second point, narrated while the slide is shown.
```

Every example here is made up. Never copy narration, slides or scenes from an
existing demo into a committed file.
