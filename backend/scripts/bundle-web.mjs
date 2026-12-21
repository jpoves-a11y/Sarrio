// Empaqueta la web compilada (web/dist) en un solo archivo, backend/.web/bundle.bin, que el
// Worker importa y sirve (src/lib/webBundle.ts). Lo ejecuta el [build] de wrangler.toml.
//
//   node scripts/bundle-web.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const here = path.dirname(fileURLToPath(import.meta.url));
const dist = path.join(here, "..", "..", "web", "dist");
const out = path.join(here, "..", ".web", "bundle.bin");

if (!fs.existsSync(path.join(dist, "index.html"))) {
  console.error(`No está la web compilada en ${dist}: ejecuta antes «npm --prefix ../web run build».`);
  process.exit(1);
}

const files = [];
const walk = (dir) => {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name))) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full);
    else if (!entry.name.endsWith(".map")) files.push(full);
  }
};
walk(dist);

const header = { files: {} };
const parts = [];
let offset = 0;
for (const file of files) {
  const data = fs.readFileSync(file);
  header.files["/" + path.relative(dist, file).split(path.sep).join("/")] = [offset, data.length];
  parts.push(data);
  offset += data.length;
}
const json = Buffer.from(JSON.stringify(header));
const length = Buffer.alloc(4);
length.writeUInt32LE(json.length);
fs.mkdirSync(path.dirname(out), { recursive: true });
fs.writeFileSync(out, Buffer.concat([length, json, ...parts]));
console.log(`web: ${files.length} archivos, ${(offset / 1024 / 1024).toFixed(1)} MB → ${path.relative(process.cwd(), out)}`);
