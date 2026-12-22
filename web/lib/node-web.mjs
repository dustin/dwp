// The web's components (web/lib/components) under Node, for code that must
// agree with the site without a copy of its math: the bot's achievements
// (bot/achievements.mjs) and publish's app JSON (db/app-json.mjs).
//
//   const { d3, component } = await loadWeb();
//   const { fetchMeta } = await component('data.js');
//
// The components import npm:d3, npm:htl, npm:@observablehq/plot and
// observablehq:stdlib, which mean something only to Observable Framework,
// so a loader hook maps npm:d3 to d3's UMD bundle (DWP_D3, set by the nix
// wrappers; else fetched once from jsDelivr into ~/.cache/dwp) and the rest
// to stubs: code that draws can be imported, just not called.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { createRequire, register } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';

const COMPONENTS = path.join(path.dirname(fileURLToPath(import.meta.url)), 'components');
const D3_URL = 'https://cdn.jsdelivr.net/npm/d3@7.9.0/dist/d3.min.js';

async function d3Path() {
  if (process.env.DWP_D3) return process.env.DWP_D3;
  const cached = path.join(os.homedir(), '.cache', 'dwp', 'd3-7.9.0.min.js');
  if (!fs.existsSync(cached)) {
    const res = await fetch(D3_URL);
    if (!res.ok) throw new Error(`${D3_URL}: ${res.status}`);
    fs.mkdirSync(path.dirname(cached), { recursive: true });
    fs.writeFileSync(cached, Buffer.from(await res.arrayBuffer()));
  }
  return cached;
}

const STUBS = {
  'npm:htl': 'const no = () => { throw new Error("no htl in node"); }; export const html = no, svg = no; export default { html, svg };',
  'npm:@observablehq/plot': 'export {};',
  'observablehq:stdlib': 'export const FileAttachment = () => { throw new Error("no FileAttachment in node"); };',
};

const hooks = `
let names, stubs;
export function initialize(data) { names = data.names; stubs = data.stubs; }
export function resolve(spec, ctx, next) {
  if (spec === 'npm:d3' || spec in stubs)
    return { url: 'dwp-shim:' + spec, shortCircuit: true };
  return next(spec, ctx);
}
export function load(url, ctx, next) {
  if (url === 'dwp-shim:npm:d3') {
    return { format: 'module', shortCircuit: true, source:
      'const d3 = globalThis.dwpD3; export const { ' + names.join(', ') + ' } = d3; export default d3;' };
  }
  if (url.startsWith('dwp-shim:'))
    return { format: 'module', shortCircuit: true, source: stubs[url.slice('dwp-shim:'.length)] };
  return next(url, ctx);
}
`;

let loaded = null;

export function loadWeb() {
  loaded ??= (async () => {
    process.env.TZ ||= 'Pacific/Honolulu'; // streaks, months and splits' clocks are local
    globalThis.location ??= new URL('https://dustin.downwind.pro/'); // data.js reads it
    const d3 = (globalThis.dwpD3 = createRequire(import.meta.url)(await d3Path()));
    register('data:text/javascript,' + encodeURIComponent(hooks), {
      data: { names: Object.keys(d3).filter(k => /^[A-Za-z_$][\w$]*$/.test(k)), stubs: STUBS },
    });
    return { d3, component: name => import(pathToFileURL(path.join(COMPONENTS, name))) };
  })();
  return loaded;
}
