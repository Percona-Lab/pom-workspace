// Generic deck builder: renders an HTML slide deck to PNGs with the bundled
// Playwright chromium, then narrates each slide and muxes PNG + audio into one
// segment per slide. Returns a map of slide id -> segment mp4 path.
//
// Deck HTML contract (documented in the skill):
//   - showing slide N (1-based) via the URL hash `#<n>`, slide 1 by default;
//   - setting `window.__deckSlides` to the total number of slides.
// Narration file: one block per slide, each headed `## slide-NN`, optionally followed
// by a "(Title)" that names the slide's chapter and is never read aloud. A `## ---`
// line separates sections and is never read aloud.
import { chromium } from 'playwright';
import { execFileSync } from 'node:child_process';
import { readFileSync, mkdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import ffmpegPath from 'ffmpeg-static';
import { VIEWPORT, WORK, AUDIO } from './lib.mjs';
import { tts, probe } from './engine.mjs';

function pad2(n) { return String(n).padStart(2, '0'); }

function parseNarration(text) {
  const byId = {};
  const re = /^##\s+slide-(\d+)\b[^\n]*$/gim;
  const marks = [];
  let m;
  while ((m = re.exec(text))) marks.push({ id: pad2(Number(m[1])), start: m.index, headEnd: re.lastIndex });
  for (let i = 0; i < marks.length; i++) {
    const end = i + 1 < marks.length ? marks[i + 1].start : text.length;
    let body = text.slice(marks[i].headEnd, end);
    body = body.replace(/^##\s+-{2,}.*$/gim, '').trim(); // drop section separators
    byId[marks[i].id] = body;
  }
  return byId;
}

// Slide id -> the "(Title)" of its narration heading, for slides that have one.
export function deckTitles(text) {
  const titles = {};
  for (const m of text.matchAll(/^##\s+slide-(\d+)\b[^(\n]*\((.+)\)\s*$/gim)) titles[pad2(Number(m[1]))] = m[2].trim();
  return titles;
}

export async function buildDeck({ html, narration, name = 'deck' }) {
  mkdirSync(WORK, { recursive: true });
  mkdirSync(AUDIO, { recursive: true });
  const fileUrl = pathToFileURL(resolve(html)).href;
  const narr = narration ? parseNarration(readFileSync(resolve(narration), 'utf8')) : {};

  const browser = await chromium.launch({ headless: true });
  const ctx = await browser.newContext({ viewport: VIEWPORT, deviceScaleFactor: 1, colorScheme: 'dark' });
  const page = await ctx.newPage();
  await page.goto(fileUrl, { waitUntil: 'networkidle' });
  const count = await page.evaluate(() => window.__deckSlides || 1);

  const pngs = {};
  for (let i = 1; i <= count; i++) {
    const id = pad2(i);
    await page.goto(`${fileUrl}#${i}`, { waitUntil: 'domcontentloaded' });
    await page.waitForTimeout(400);
    const png = resolve(WORK, `${name}-slide-${id}.png`);
    await page.screenshot({ path: png });
    pngs[id] = png;
  }
  await ctx.close(); await browser.close();

  const segs = {};
  for (const id of Object.keys(pngs)) {
    const say = narr[id];
    const seg = resolve(WORK, `${name}-seg-${id}.mp4`);
    if (say) {
      const a = tts(say, resolve(AUDIO, `${name}-slide-${id}`));
      const d = Math.max(probe(a), 1.5) + 0.6;
      execFileSync(ffmpegPath, ['-y', '-loop', '1', '-i', pngs[id], '-i', a,
        '-t', d.toFixed(2), '-vf', 'scale=1920:1080:flags=lanczos,fps=25',
        '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'veryfast', '-crf', '23',
        '-c:a', 'aac', '-b:a', '160k', '-shortest', seg], { stdio: 'ignore' });
    } else {
      execFileSync(ffmpegPath, ['-y', '-loop', '1', '-i', pngs[id], '-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo',
        '-t', '3', '-vf', 'scale=1920:1080:flags=lanczos,fps=25',
        '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'veryfast', '-crf', '23',
        '-c:a', 'aac', '-b:a', '160k', '-shortest', seg], { stdio: 'ignore' });
    }
    segs[id] = seg;
  }
  return segs;
}
