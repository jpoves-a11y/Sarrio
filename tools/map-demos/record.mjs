// Graba un clip de una variante del mapa: cada fotograma se coloca, se espera a que el mapa esté
// completo y se captura; luego ffmpeg lo une en un mp4.
//   node record.mjs <variante> <segundos> <fps> <carpeta de salida>
import { chromium } from 'playwright';
import { execFileSync } from 'node:child_process';
import { mkdirSync, readFileSync } from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const [variant = 'current', seconds = '10', fps = '24', out = 'out'] = process.argv.slice(2);
const token = process.env.MAPBOX_TOKEN;
if (!token) throw new Error('Falta MAPBOX_TOKEN');
const here = path.dirname(fileURLToPath(import.meta.url));
const frames = Math.round(Number(seconds) * Number(fps));
const dir = path.join(out, `frames-${variant}`);
mkdirSync(dir, { recursive: true });

// La página se sirve por http (con file:// el navegador no deja leer route.json)
const server = http.createServer((req, res) => {
  const file = path.join(here, decodeURIComponent(new URL(req.url, 'http://x').pathname));
  if (!file.startsWith(here)) { res.writeHead(403).end(); return; }
  try {
    const type = file.endsWith('.html') ? 'text/html' : file.endsWith('.json') ? 'application/json' : 'application/octet-stream';
    res.writeHead(200, { 'content-type': type }).end(readFileSync(file));
  } catch {
    res.writeHead(404).end();
  }
}).listen(0, '127.0.0.1');
await new Promise((r) => server.once('listening', r));
const port = server.address().port;

const browser = await chromium.launch({
  args: ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist', '--enable-webgl'],
});
const page = await browser.newPage({ viewport: { width: 720, height: 1280 }, deviceScaleFactor: 1 });
page.on('console', (m) => console.log(`[${variant}] ${m.type()}: ${m.text()}`));
page.on('pageerror', (e) => console.log(`[${variant}] error: ${e.message}`));
await page.goto(`http://127.0.0.1:${port}/index.html?variant=${variant}&token=${encodeURIComponent(token)}`);
await page.waitForFunction(() => window.ready === true, null, { timeout: 180000 });

const t0 = Date.now();
for (let i = 0; i < frames; i++) {
  // Un recorrido del 5 % al 95 % de la subida
  const f = 0.05 + 0.9 * (i / Math.max(1, frames - 1));
  await page.evaluate((f) => window.setFrame(f), f);
  await page.screenshot({ path: path.join(dir, `${String(i).padStart(4, '0')}.png`) });
  if (i % 24 === 0) console.log(`[${variant}] ${i}/${frames} (${((Date.now() - t0) / 1000).toFixed(0)} s)`);
}
await browser.close();
server.close();

execFileSync('ffmpeg', ['-y', '-loglevel', 'error', '-framerate', fps, '-i', path.join(dir, '%04d.png'),
  '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-crf', '20', '-movflags', '+faststart', path.join(out, `${variant}.mp4`)]);
console.log(`[${variant}] listo: ${path.join(out, `${variant}.mp4`)}`);
