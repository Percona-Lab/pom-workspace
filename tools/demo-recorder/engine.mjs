// The demo engine: records a scene with a visible cursor, supports narrated beats
// and fast-forward (time-lapse) windows for long operations, then overlays
// narration muxed to MP4. Text-to-speech is pluggable: edge-tts (default, online)
// or piper (offline), chosen by OM_DEMO_TTS.
import { chromium } from 'playwright';
import { execFileSync } from 'node:child_process';
import { mkdirSync, rmSync, existsSync, writeFileSync } from 'node:fs';
import { resolve, basename } from 'node:path';
import ffmpegPath from 'ffmpeg-static';
import { VIEWPORT, CURSOR_INIT, login as defaultLogin, WORK, OUT, AUDIO, clickAt } from './lib.mjs';

export { clickAt };

const PAD = Number(process.env.OM_DEMO_PAD || '0.4');

// --- text to speech -------------------------------------------------------
const TTS = (process.env.OM_DEMO_TTS || 'edge').toLowerCase();
const VENV = resolve(new URL('.', import.meta.url).pathname, '.venv', 'bin');
const EDGE = resolve(VENV, 'edge-tts');
const PIPER = resolve(VENV, 'piper');
const VOICE = process.env.OM_DEMO_VOICE || 'en-US-GuyNeural';
const RATE = process.env.OM_DEMO_RATE || '-4%';

// Synthesize `text` to an audio file whose base path is `outBase` (no extension);
// returns the path written. edge-tts emits mp3, piper emits wav - both mux fine.
export function tts(text, outBase) {
  if (TTS === 'piper') {
    const model = process.env.OM_DEMO_PIPER_MODEL;
    if (!model) throw new Error('OM_DEMO_TTS=piper needs OM_DEMO_PIPER_MODEL (a .onnx voice model)');
    const out = `${outBase}.wav`;
    execFileSync(PIPER, ['-m', model, '-f', out], { input: text, stdio: ['pipe', 'ignore', 'ignore'] });
    return out;
  }
  const out = `${outBase}.mp3`;
  execFileSync(EDGE, ['--voice', VOICE, `--rate=${RATE}`, '--text', text, '--write-media', out], { stdio: 'ignore' });
  return out;
}

// --- helpers --------------------------------------------------------------
const dir = (p) => { mkdirSync(p, { recursive: true }); return p; };
dir(WORK); dir(OUT); dir(AUDIO);

function parseDur(s) { const m = s.match(/Duration:\s*(\d+):(\d+):(\d+\.\d+)/); return m ? (+m[1]) * 3600 + (+m[2]) * 60 + parseFloat(m[3]) : 0; }
export function probe(file) {
  try { execFileSync(ffmpegPath, ['-i', file], { stdio: ['ignore', 'ignore', 'pipe'] }); }
  catch (e) { return parseDur((e.stderr || '').toString()); }
  return 0;
}

// Map an old-timeline second to the retimed timeline given speedup windows.
function mapTime(t, windows) {
  let nt = t;
  for (const w of windows) {
    if (t <= w.start) continue;
    if (t >= w.end) nt -= (w.end - w.start) * (1 - 1 / w.speed);
    else nt -= (t - w.start) * (1 - 1 / w.speed);
  }
  return nt;
}

// Build a retimed video: each window [start,end] played at `speed`x. Skips empty
// segments (e.g. a window reaching the very end of the video), which otherwise
// leaves an empty trailing trim and crashes ffmpeg.
const EPS = 0.08;
function retime(inPath, windows, outPath, total) {
  if (!windows.length) return inPath;
  const sorted = [...windows].sort((a, b) => a.start - b.start).map((w) => ({ ...w, end: Math.min(w.end, total) }));
  const parts = []; const labels = []; let cursor = 0; let n = 0;
  for (const w of sorted) {
    if (w.start > cursor + EPS) { parts.push(`[0:v]trim=${cursor.toFixed(3)}:${w.start.toFixed(3)},setpts=PTS-STARTPTS[v${n}]`); labels.push(`[v${n}]`); n++; }
    if (w.end > w.start + EPS) { parts.push(`[0:v]trim=${w.start.toFixed(3)}:${w.end.toFixed(3)},setpts=(PTS-STARTPTS)/${w.speed}[v${n}]`); labels.push(`[v${n}]`); n++; }
    cursor = w.end;
  }
  if (total > cursor + EPS) { parts.push(`[0:v]trim=${cursor.toFixed(3)},setpts=PTS-STARTPTS[v${n}]`); labels.push(`[v${n}]`); n++; }
  if (n === 0) return inPath;
  const filter = `${parts.join(';')};${labels.join('')}concat=n=${n}:v=1:a=0[outv]`;
  execFileSync(ffmpegPath, ['-y', '-i', inPath, '-filter_complex', filter, '-map', '[outv]',
    '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'veryfast', '-crf', '23', outPath], { stdio: 'ignore' });
  return outPath;
}

// Mux narration (and retime) onto a recorded webm from persisted metadata, so a
// crash in post-processing never forces a re-record.
export function assembleFromMeta(name, meta) {
  const total = probe(meta.raw);
  const windows = (meta.windows || []).map((w) => ({ ...w, end: Math.min(w.end, total) }));
  const retimed = retime(meta.raw, windows, resolve(WORK, `${name}-retimed.mp4`), total);
  const out = resolve(OUT, `${name}.mp4`);
  const idxs = Object.keys(meta.audio || {}).map(Number);
  if (!idxs.length) {
    // A silent track, so the stitch (which concatenates audio too) still takes this scene.
    execFileSync(ffmpegPath, ['-y', '-i', retimed, '-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo',
      '-map', '0:v', '-map', '1:a', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'veryfast', '-crf', '23',
      '-c:a', 'aac', '-b:a', '160k', '-shortest', '-movflags', '+faststart', out], { stdio: 'ignore' });
    return out;
  }
  const inputs = ['-i', retimed]; idxs.forEach((i) => inputs.push('-i', meta.audio[i].file));
  const delays = idxs.map((i, k) => { const ms = Math.round(mapTime(meta.beatOffset[i], windows) * 1000); return `[${k + 1}:a]adelay=${ms}|${ms}[a${k}]`; });
  const mixIn = idxs.map((_, k) => `[a${k}]`).join('');
  const filter = `${delays.join(';')};${mixIn}amix=inputs=${idxs.length}:normalize=0[aout]`;
  execFileSync(ffmpegPath, ['-y', ...inputs, '-filter_complex', filter, '-map', '0:v', '-map', '[aout]',
    '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'veryfast', '-crf', '23',
    '-c:a', 'aac', '-b:a', '160k', '-shortest', '-movflags', '+faststart', out], { stdio: 'inherit' });
  return out;
}

// Record one scene: { name, url, settle?, noLogin?, setup?, login?, beats }.
export async function recordScene(scene) {
  const name = scene.name;
  const audio = {}; // beatIndex -> {file,dur}
  scene.beats.forEach((b, i) => {
    const say = b.say || (b.fastForward && b.fastForward.say);
    if (say) { const f = tts(say, resolve(AUDIO, `${name}-${i}`)); audio[i] = { file: f, dur: probe(f) }; }
  });

  const browser = await chromium.launch({ headless: true });
  let state;
  if (!scene.noLogin) {
    const prep = await browser.newContext({ viewport: VIEWPORT, ignoreHTTPSErrors: true, colorScheme: 'dark' });
    const pp = await prep.newPage();
    await (scene.login || defaultLogin)(pp);
    if (scene.setup) await scene.setup(pp);
    state = await prep.storageState(); await prep.close();
  }

  // One directory per scene: the raw take stays until that scene is recorded again,
  // so --assemble can still mux it after later scenes ran.
  const videoDir = resolve(WORK, 'video', name);
  if (existsSync(videoDir)) rmSync(videoDir, { recursive: true, force: true });
  const ctxOpts = { viewport: VIEWPORT, ignoreHTTPSErrors: true, deviceScaleFactor: 1, colorScheme: 'dark', recordVideo: { dir: videoDir, size: VIEWPORT } };
  if (state) ctxOpts.storageState = state;
  const ctx = await browser.newContext(ctxOpts);
  await ctx.addInitScript(CURSOR_INIT);
  const page = await ctx.newPage();
  const t0 = Date.now();
  const now = () => (Date.now() - t0) / 1000;
  const sceneUrl = typeof scene.url === 'function' ? scene.url() : scene.url;
  await page.goto(sceneUrl, { waitUntil: 'domcontentloaded' });
  await page.waitForTimeout(scene.settle ?? 4200);
  await page.waitForLoadState('networkidle', { timeout: 12000 }).catch(() => {});
  await page.mouse.move(640, 360, { steps: 5 });

  const beatOffset = {}; const windows = [];
  for (let i = 0; i < scene.beats.length; i++) {
    const b = scene.beats[i];
    console.error(`[beat ${i}] ${(b.say || (b.fastForward && b.fastForward.say) || '').slice(0, 45)}`);
    if (b.fastForward) {
      beatOffset[i] = now();
      if (b.fastForward.before) await b.fastForward.before(page);
      if (audio[i]) await page.waitForTimeout((audio[i].dur + PAD) * 1000);
      const ws = now();
      const ff = b.fastForward;
      const deadline = Date.now() + (ff.maxWait ?? 360000);
      while (Date.now() < deadline) {
        if (ff.tick) await ff.tick(page);
        let done = false; try { done = await ff.until(page); } catch {}
        if (done) break;
        await page.waitForTimeout(ff.poll ?? 3000);
      }
      const we = now();
      if (we - ws > 1.5) windows.push({ start: ws, end: we, speed: ff.speed ?? 8 });
      if (ff.after) await ff.after(page);
    } else {
      beatOffset[i] = now();
      const bs = Date.now();
      if (b.do) await b.do(page);
      const minDur = (audio[i] ? audio[i].dur : (b.hold ?? 1.5)) + PAD;
      const spent = (Date.now() - bs) / 1000;
      if (spent < minDur) await page.waitForTimeout((minDur - spent) * 1000);
    }
  }
  await page.waitForTimeout(900);
  const vobj = page.video(); await ctx.close(); const raw = await vobj.path(); await browser.close();

  // Persist metadata FIRST so a post-processing crash never loses the recording.
  const meta = { raw, beatOffset, windows, audio };
  writeFileSync(resolve(WORK, `${name}-meta.json`), JSON.stringify(meta, null, 1));
  console.error(`[recorded] ${raw}`);
  return assembleFromMeta(name, meta);
}

// Concatenate finished MP4s into one film (re-encode for a safe concat). Each chapter
// { title, first } starts at piece `first`; the film carries them as MP4 chapters, and
// <film>.chapters.txt (YouTube) and <film>.chapters.vtt (web players) list them too.
export function concatScenes(mp4s, outPath, chapters = []) {
  const inputs = []; mp4s.forEach((m) => inputs.push('-i', m));
  const v = mp4s.map((_, i) => `[${i}:v][${i}:a]`).join('');
  const filter = `${v}concat=n=${mp4s.length}:v=1:a=1[v][a]`;
  const marks = chapterMarks(mp4s, chapters);
  const meta = { input: [], map: [] };
  if (marks.length) {
    const f = resolve(WORK, `${basename(outPath, '.mp4')}.ffmeta`);
    writeFileSync(f, ffmetadata(marks));
    meta.input = ['-f', 'ffmetadata', '-i', f];
    meta.map = ['-map_chapters', String(mp4s.length)];
  }
  execFileSync(ffmpegPath, ['-y', ...inputs, ...meta.input, '-filter_complex', filter, '-map', '[v]', '-map', '[a]', ...meta.map,
    '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-preset', 'veryfast', '-crf', '23', '-c:a', 'aac', '-b:a', '160k', '-movflags', '+faststart', outPath], { stdio: 'inherit' });
  if (marks.length) writeChapterLists(marks, outPath);
  return outPath;
}

// --- chapters -------------------------------------------------------------
// Start and end of each chapter in ms, from the lengths of the pieces before it.
function chapterMarks(mp4s, chapters) {
  if (!chapters.length) return [];
  const starts = [0];
  mp4s.forEach((m, i) => { starts[i + 1] = starts[i] + probe(m) * 1000; });
  const total = Math.round(starts[mp4s.length]);
  const marks = chapters.map((c, i) => ({ title: c.title, start: Math.round(starts[i ? c.first : 0]) }));
  marks.forEach((m, i) => { m.end = i + 1 < marks.length ? marks[i + 1].start : total; });
  return marks;
}

function ffmetadata(marks) {
  const esc = (t) => t.replace(/[=;#\\\n]/g, (c) => `\\${c}`);
  return [';FFMETADATA1', ...marks.flatMap((m) => ['[CHAPTER]', 'TIMEBASE=1/1000', `START=${m.start}`, `END=${m.end}`, `title=${esc(m.title)}`]), ''].join('\n');
}

function writeChapterLists(marks, outPath) {
  const long = marks[marks.length - 1].end >= 3600000;
  const yt = (ms) => { const s = Math.floor(ms / 1000); const mm = Math.floor(s / 60) % 60; const ss = String(s % 60).padStart(2, '0');
    return long ? `${Math.floor(s / 3600)}:${String(mm).padStart(2, '0')}:${ss}` : `${Math.floor(s / 60)}:${ss}`; };
  const vtt = (ms) => new Date(ms).toISOString().slice(11, 23);
  const base = outPath.replace(/\.mp4$/, '');
  writeFileSync(`${base}.chapters.txt`, marks.map((m) => `${yt(m.start)} ${m.title}`).join('\n') + '\n');
  writeFileSync(`${base}.chapters.vtt`, ['WEBVTT', '', ...marks.flatMap((m, i) => [String(i + 1), `${vtt(m.start)} --> ${vtt(m.end)}`, m.title, ''])].join('\n'));
  // YouTube shows chapters only for three or more, each at least 10 s long.
  if (marks.length < 3) console.error(`chapters: ${marks.length} of them; YouTube shows chapters only from three`);
  for (const m of marks) if (m.end - m.start < 10000) console.error(`chapters: '${m.title}' lasts ${((m.end - m.start) / 1000).toFixed(1)} s; YouTube drops every chapter when one is under 10 s`);
}
