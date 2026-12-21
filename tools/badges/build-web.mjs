// Dibujos de los emblemas para la web (web/src/badges/art.json), desde badges.mjs: el SVG tal cual,
// porque el navegador ya tiene Geist. Con el mismo nombre que los assets de la app
// (`badge-<id>`, `challenge-<id>`). Lo llama build-assets.mjs; también se puede ejecutar solo:
//
//   node tools/badges/build-web.mjs
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { BADGES, CHALLENGE_MEDALS, badgeSVG } from "./badges.mjs";

export function buildWebBadges() {
  const here = path.dirname(fileURLToPath(import.meta.url));
  const out = path.join(here, "..", "..", "web", "src", "badges", "art.json");
  const art = {};
  for (const b of BADGES) art[`badge-${b.id}`] = badgeSVG(b).replace(/\s*\n\s*/g, " ");
  for (const c of CHALLENGE_MEDALS) art[`challenge-${c.id}`] = badgeSVG(c).replace(/\s*\n\s*/g, " ");
  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(out, JSON.stringify(art) + "\n");
  return { count: Object.keys(art).length, out };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { count, out } = buildWebBadges();
  console.log(`${count} dibujos → ${path.relative(process.cwd(), out)}`);
}
