#!/usr/bin/env node
// CLI for the demo recorder. Reads a demo spec and produces the film.
//
//   node record.mjs <demo-dir> [--scene <name>] [--assemble] [--tts edge|piper]
//
//   <demo-dir>   a directory containing demo.mjs (the spec, default export)
//   --scene X    record only scene X (prints its mp4; no stitch) - for iterating
//   --assemble   skip recording; mux any scene recorded but not muxed (from its
//                work/<scene>-meta.json), then re-stitch deck segments + scene mp4s
//   --tts T      override OM_DEMO_TTS for this run
//
// Config comes from the environment (./om demo sets it): OM_DEMO_URL,
// OM_DEMO_USER, OM_DEMO_PASSWORD, OM_DEMO_OUT, OM_DEMO_WORK, OM_DEMO_TTS,
// OM_DEMO_VOICE, OM_DEMO_RATE, OM_DEMO_PIPER_MODEL.
//
// Spec shape (demo.mjs default export):
//   { name?, deck?: { html, narration }, scenes: [scene...],
//     order: [ { deck: '01-07' } | { deck: '03' } | { scene: 'fleet' }, ... ] }
// A scene is { name, title?, url, settle?, noLogin?, setup?, login?, beats }; give
// `url` as a function (() => url('/path')) so loading the spec never needs the target.
// An order step may carry `title` (the whole step is one chapter) or `chapter: false`
// (it joins the chapter before it).
import { resolve, basename } from 'node:path';
import { existsSync, readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const args = process.argv.slice(2);
const demoArg = args.find((a) => !a.startsWith('--'));
const optVal = (name) => { const i = args.indexOf(name); return i >= 0 ? args[i + 1] : undefined; };
const only = optVal('--scene');
const assemble = args.includes('--assemble');
const ttsOpt = optVal('--tts');
if (ttsOpt) process.env.OM_DEMO_TTS = ttsOpt;

if (!demoArg) {
  console.error('usage: node record.mjs <demo-dir> [--scene <name>] [--assemble] [--tts edge|piper]');
  process.exit(2);
}
const demoDir = resolve(demoArg);
const specPath = resolve(demoDir, 'demo.mjs');
if (!existsSync(specPath)) { console.error(`no spec at ${specPath}`); process.exit(2); }

// Default work/out into the demo dir unless the environment placed them.
if (!process.env.OM_DEMO_WORK) process.env.OM_DEMO_WORK = resolve(demoDir, 'work');
if (!process.env.OM_DEMO_OUT) process.env.OM_DEMO_OUT = resolve(demoDir, 'out');

const { recordScene, concatScenes, assembleFromMeta } = await import('./engine.mjs');
const { buildDeck, deckTitles } = await import('./deck.mjs');
const { WORK, OUT } = await import('./lib.mjs');
const spec = (await import(pathToFileURL(specPath).href)).default;
const name = spec.name || basename(demoDir);

function expandRange(spec) { // '01-07' -> ['01'..'07']; '03' -> ['03']
  const m = String(spec).match(/^(\d+)(?:-(\d+))?$/);
  if (!m) throw new Error(`bad deck range: ${spec}`);
  const a = Number(m[1]); const b = m[2] ? Number(m[2]) : a;
  const out = [];
  for (let i = a; i <= b; i++) out.push(String(i).padStart(2, '0'));
  return out;
}
const deckSeg = (id) => resolve(WORK, `deck-seg-${id}.mp4`);
const sceneMp4 = (n) => resolve(OUT, `${n}.mp4`);

// --- record one scene and stop -------------------------------------------
if (only) {
  const scene = (spec.scenes || []).find((s) => s.name === only);
  if (!scene) { console.error(`no scene named '${only}' in the spec`); process.exit(2); }
  const out = await recordScene(scene);
  console.error(`OUT ${out}`);
  process.exit(0);
}

// --- full build (or assemble) --------------------------------------------
if (spec.deck && !assemble) {
  await buildDeck({ name: 'deck', html: resolve(demoDir, spec.deck.html), narration: spec.deck.narration && resolve(demoDir, spec.deck.narration) });
}
if (!assemble) {
  for (const scene of spec.scenes || []) {
    console.error(`== recording scene: ${scene.name} ==`);
    await recordScene(scene);
  }
}

// A take whose muxing failed still has its raw video and metadata: mux it now.
if (assemble) {
  for (const scene of spec.scenes || []) {
    const meta = resolve(WORK, `${scene.name}-meta.json`);
    if (!existsSync(sceneMp4(scene.name)) && existsSync(meta)) {
      console.error(`== muxing recorded scene: ${scene.name} ==`);
      assembleFromMeta(scene.name, JSON.parse(readFileSync(meta, 'utf8')));
    }
  }
}

// stitch per order
const order = spec.order || (spec.scenes || []).map((s) => ({ scene: s.name }));
// Chapters: a step with a `title` is one chapter; otherwise each scene is one (its
// `title`, else its name) and so is each slide whose narration heading has a (Title).
// An untitled slide, or a step with `chapter: false`, joins the chapter before it.
const slideTitles = spec.deck?.narration ? deckTitles(readFileSync(resolve(demoDir, spec.deck.narration), 'utf8')) : {};
const sceneTitle = (n) => (spec.scenes || []).find((s) => s.name === n)?.title || n.replace(/[-_]+/g, ' ').replace(/^./, (c) => c.toUpperCase());
const pieces = []; const chapters = [];
const chapter = (title) => chapters.push({ title, first: pieces.length });
for (const step of order) {
  const own = step.chapter !== false;
  if (own && step.title) chapter(step.title);
  if (step.deck) {
    for (const id of expandRange(step.deck)) {
      if (own && !step.title && (slideTitles[id] || !chapters.length)) chapter(slideTitles[id] || `Slide ${id}`);
      pieces.push(deckSeg(id));
    }
  } else if (step.scene) {
    if (own && !step.title) chapter(sceneTitle(step.scene));
    pieces.push(sceneMp4(step.scene));
  }
}
const missing = pieces.filter((p) => !existsSync(p));
if (missing.length) { console.error(`missing pieces for stitch:\n  ${missing.join('\n  ')}`); process.exit(1); }
const out = resolve(OUT, `${name}.mp4`);
concatScenes(pieces, out, chapters);
console.error(`OUT ${out}`);
