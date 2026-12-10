// Records the demo: one question from the dashboard, then one Claude Code turn
// driven by a local model through Ollama. Needs `joule serve` running.
//   node demo/record.mjs /path/to/node_modules/playwright
import { spawn } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
import path from 'node:path';
import fs from 'node:fs';

const here = path.dirname(fileURLToPath(import.meta.url));
const { chromium } = createRequire(import.meta.url)(process.argv[2] || 'playwright');
const MODEL = process.env.JOULE_DEMO_MODEL || 'qwen3:8b-24k';
const size = { width: 1440, height: 810 };

// JOULE_DEMO_CHROME: a Chromium binary to use instead of the one Playwright expects.
const browser = await chromium.launch(process.env.JOULE_DEMO_CHROME ? { executablePath: process.env.JOULE_DEMO_CHROME } : {});
const context = await browser.newContext({ viewport: size, deviceScaleFactor: 2 });
const page = await context.newPage();

// Frames come from Chrome's screencast, one per repaint, with their timestamps.
// demo/out/frames.txt is an ffmpeg concat list that keeps the real timing.
const out = path.join(here, 'out');
fs.rmSync(out, { recursive: true, force: true }); fs.mkdirSync(out, { recursive: true });
const frames = [];
const cdp = await context.newCDPSession(page);
cdp.on('Page.screencastFrame', f => {
  const name = `f${String(frames.length).padStart(6, '0')}.jpg`;
  fs.writeFileSync(path.join(out, name), Buffer.from(f.data, 'base64'));
  frames.push([name, f.metadata.timestamp]);
  cdp.send('Page.screencastFrameAck', { sessionId: f.sessionId }).catch(() => {});
});
const t0 = Date.now(), mark = label => console.log(((Date.now() - t0) / 1000).toFixed(1), label);
const finished = n => page.waitForFunction(k => document.querySelectorAll('.card:not(.run)').length >= k, n, { timeout: 600000 });

await page.goto('http://127.0.0.1:7777/');
await cdp.send('Page.startScreencast', { format: 'jpeg', quality: 92, maxWidth: size.width * 2, maxHeight: size.height * 2 });
await page.waitForTimeout(3000);
await page.selectOption('#model', MODEL);
await page.click('#q');
await page.keyboard.type('How many joules does it take to boil a cup of water? One sentence.', { delay: 38 });
await page.waitForTimeout(400);
await page.keyboard.press('Enter');
mark('asked');
await finished(1);
mark('answered');
await page.waitForTimeout(2500);

const claude = spawn('claude', ['-p', 'Run python3 primes.py and tell me the result in one sentence.',
  '--model', MODEL, '--tools', 'Bash', '--allowedTools', 'Bash', '--setting-sources', 'project'], {
  cwd: path.join(here, 'project'), stdio: ['ignore', 'inherit', 'inherit'],
  env: { ...process.env, ANTHROPIC_BASE_URL: 'http://127.0.0.1:11434', ANTHROPIC_AUTH_TOKEN: 'ollama', ANTHROPIC_API_KEY: '' },
});
mark('claude code started');
await new Promise(done => claude.on('exit', done));
await finished(2);
mark('claude code finished');
await page.waitForTimeout(3500);

await cdp.send('Page.stopScreencast');
const list = frames.map(([name, t], i) => `file '${name}'\nduration ${Math.max(0.01, (frames[i + 1]?.[1] ?? t + 0.1) - t).toFixed(3)}`).join('\n');
fs.writeFileSync(path.join(out, 'frames.txt'), list + `\nfile '${frames.at(-1)[0]}'\n`);
console.log('frames', frames.length, 'seconds', (frames.at(-1)[1] - frames[0][1]).toFixed(1));
await context.close();
await browser.close();
