// Offline harness for scripts/drive-html-viewer.gs (2026-09-27).
//
//   node test/drive-viewer/viewer-gs.mjs                 the asserting suite
//   node test/drive-viewer/viewer-gs.mjs --verdicts a b  "name<TAB>0|1" per name:
//        isMachineFolder_'s verdict, which sidecars.sh compares with the
//        folders html-sidecars.sh really prunes
//
// The .gs file runs unmodified inside a vm context whose Apps Script services
// (Session, DriveApp, the Advanced Drive service, CacheService, HtmlService,
// ScriptApp) are small fakes that record what they were asked. What this can
// NOT show is Google's own behaviour: whether Session.getActiveUser() names the
// owner under a given access setting, the sandbox the page is served in, or
// the real Drive API. Those need the deployed viewer and a signed-in browser.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
// VIEWER_GS points the suite at a mutated copy, to prove a check can fail.
const GS = process.env.VIEWER_GS || path.join(here, '..', '..', 'scripts', 'drive-html-viewer.gs');
const SRC = fs.readFileSync(GS, 'utf8');
const OWNER = 'owner@example.com';
const EXEC = 'https://script.google.com/macros/s/AKfycbTEST/exec';

function makeFile(f) {
  return {
    getId: () => f.id, getName: () => f.name, getSize: () => f.size ?? (f.body ?? '').length,
    getBlob: () => { if (f.blobThrows) throw new Error('Service error: Drive (secret folder/bank.html)'); return { getDataAsString: () => f.body ?? '' }; },
    getLastUpdated: () => new Date(f.t ?? 0),
    getParents: () => iter(f.parentObj ? [f.parentObj] : []),
    isTrashed: () => !!f.trashed, getMimeType: () => f.mime ?? 'text/html',
    getOwner: () => (f.owner === null ? null : { getEmail: () => f.owner ?? OWNER }),
  };
}

// Utilities as Apps Script has it: computeHmacSha256Signature returns Java's
// SIGNED bytes (-128..127), and base64EncodeWebSafe keeps the "=" padding.
// Node's crypto is the reference HMAC here; signing.sh compares the shell
// implementation with both.
const Utilities = {
  computeHmacSha256Signature: (value, key) => Array.from(
    crypto.createHmac('sha256', Buffer.from(String(key), 'utf8')).update(Buffer.from(String(value), 'utf8')).digest(),
  ).map(b => (b > 127 ? b - 256 : b)),
  base64EncodeWebSafe: (bytes) => Buffer.from(bytes.map(b => b & 255)).toString('base64').replace(/\+/g, '-').replace(/\//g, '_'),
};
function iter(list) { let i = 0; return { hasNext: () => i < list.length, next: () => list[i++] }; }

// A small Drive: folders by id, pages with parents, plus files that must NOT
// be listed (an octet-stream zip, a trashed page is simply absent).
function fixture(extraPages = []) {
  const folders = [
    { id: 'F1', name: '[01] Personal', parents: ['ROOT'] },
    { id: 'F2', name: '[07] Customisations', parents: ['F1'] },
    { id: 'F3', name: 'Sapphire Dashboard source', parents: ['F2'] },
    { id: 'F4', name: 'design', parents: ['F3'] },
    { id: 'F5', name: '[05] Backups', parents: ['ROOT'] },
    { id: 'F6', name: 'testhost', parents: ['F5'] },
    { id: 'F7', name: '[05] Media & Chats', parents: ['F1'] },
    { id: 'F8', name: 'Messages Backup', parents: ['F7'] },
    { id: 'F9', name: 'export', parents: ['F8'] },
    { id: 'FA', name: '[09] Artifacts & Reports', parents: ['F1'] },
    { id: 'FB', name: '[06] Plans', parents: ['F1'] },
  ];
  const pages = [
    { id: 'P1', name: 'overview.html', parents: ['F4'], modifiedTime: '2026-09-20T10:00:00Z', size: '100', mimeType: 'text/html' },
    { id: 'P2', name: 'old.htm', parents: ['F4'], modifiedTime: '2026-09-01T10:00:00Z', size: '50', mimeType: 'text/html' },
    { id: 'P3', name: 'snapshot.html', parents: ['F6'], modifiedTime: '2026-09-25T10:00:00Z', size: '10', mimeType: 'text/html' },
    { id: 'P4', name: 'chat 42.html', parents: ['F9'], modifiedTime: '2026-09-26T10:00:00Z', size: '10', mimeType: 'text/html' },
    { id: 'P5', name: 'Nebula Teardown (2026-09-07).html', parents: ['F1'], modifiedTime: '2026-09-07T10:00:00Z', size: '1676693', mimeType: 'application/octet-stream' },
    { id: 'P6', name: 'installer.zip', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'application/octet-stream' },
    { id: 'P7', name: 'root page.html', parents: ['ROOT'], modifiedTime: '2026-09-10T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'P8', name: '.hidden.html', parents: ['F2'], modifiedTime: '2026-09-11T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'P9', name: 'shared.html', parents: ['NOT_MINE'], modifiedTime: '2026-09-12T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'PA', name: 'Filing Audit (2026-09-27).html', parents: ['FA'], modifiedTime: '2026-09-27T09:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'PB', name: 'master-plan.html', parents: ['FB'], modifiedTime: '2026-09-18T09:00:00Z', size: '5', mimeType: 'text/html' },
    ...extraPages,
  ];
  return { folders, pages };
}

function world(opts = {}) {
  const calls = { list: [], cachePut: 0, cacheGet: 0, props: [], getById: [] };
  const store = new Map();
  const fx = opts.fixture ?? fixture();
  const byId = new Map();
  // Folder objects with their parent chains, so a page's getParents() walks
  // up to the root the way DriveApp's does.
  const rootObj = { getId: () => 'ROOT', getName: () => 'My Drive', getParents: () => iter([]) };
  const folderObjs = new Map();
  const folderObj = (id) => {
    if (id === 'ROOT') return rootObj;
    if (folderObjs.has(id)) return folderObjs.get(id);
    const f = fx.folders.find(x => x.id === id);
    if (!f) return null;
    const o = { getId: () => f.id, getName: () => f.name, getParents: () => { const up = folderObj(f.parents[0]); return iter(up ? [up] : []); } };
    folderObjs.set(id, o);
    return o;
  };
  for (const p of fx.pages) byId.set(p.id, { id: p.id, name: p.name, body: opts.bodies?.[p.id] ?? `<html><title>${p.name}</title>body of ${p.id}</html>`, size: opts.sizes?.[p.id], mime: p.mimeType, trashed: p.trashed, blobThrows: p.blobThrows, owner: p.owner, get parentObj() { return folderObj((p.parents || [])[0]); } });
  const Drive = {
    Files: {
      get: (id) => { if (id !== 'root') throw new Error('unexpected get ' + id); return { id: 'ROOT' }; },
      list: (args) => {
        calls.list.push(args);
        if (opts.driveThrows) throw new Error('Drive API has not been used in project 123 before or it is disabled');
        if (opts.endless) return { files: [], nextPageToken: 'more' };
        let src;
        if (/vnd\.google-apps\.folder/.test(args.q)) src = fx.folders;
        else if (/text\/html/.test(args.q) && /octet-stream/.test(args.q)) src = fx.pages.filter(p => p.mimeType === 'text/html' || p.mimeType === 'application/octet-stream');
        else throw new Error('unexpected query ' + args.q);
        // Two per page, so the paging loop is exercised.
        const start = args.pageToken ? Number(args.pageToken) : 0;
        const chunk = src.slice(start, start + 2);
        const res = { files: chunk.map(x => ({ ...x })) };
        if (start + 2 < src.length) res.nextPageToken = String(start + 2);
        return res;
      },
    },
  };
  const cache = {
    get: (k) => { calls.cacheGet++; return store.has(k) ? store.get(k) : null; },
    getAll: (keys) => { const o = {}; for (const k of keys) if (store.has(k)) o[k] = store.get(k); return o; },
    putAll: (m) => {
      calls.cachePut++;
      for (const [k, v] of Object.entries(m)) {
        if (Buffer.byteLength(String(v), 'utf8') > 100 * 1024) throw new Error('value over 100 KB for ' + k);
        // Stored as UTF-8, as a real cache would: a lone surrogate comes back
        // as U+FFFD, which is what a chunk cut through a pair would suffer.
        store.set(k, Buffer.from(String(v), 'utf8').toString('utf8'));
      }
    },
  };
  const out = (html) => {
    const o = { html, title: '', meta: {}, xfo: null };
    o.setTitle = (t) => { o.title = t; return o; };
    o.addMetaTag = (k, v) => { o.meta[k] = v; return o; };
    o.setXFrameOptionsMode = (m) => { o.xfo = m; return o; };
    return o;
  };
  const sandbox = {
    // opts.noUserinfoScope: Session as the deployed viewer has it. The
    // manifest asks for Drive only, and without userinfo.email both calls
    // throw (the Session reference, "Authorization"), which is how the first
    // signed deploy refused every signed link on 2026-09-27.
    Session: {
      getActiveUser: () => { if (opts.noUserinfoScope) throw new Error('You do not have permission to call Session.getActiveUser'); return { getEmail: () => opts.active ?? '' }; },
      getEffectiveUser: () => { if (opts.noUserinfoScope) throw new Error('You do not have permission to call Session.getEffectiveUser'); return { getEmail: () => OWNER }; },
    },
    DriveApp: {
      getFileById: (id) => { calls.getById.push(id); const f = byId.get(id); if (!f) throw new Error('no file ' + id); return makeFile(f); },
      // The index walks ROOT_PATH from here: a chain of folders by name whose
      // last holds opts.indexFiles (ids from the fixture).
      getRootFolder: () => {
        const leaf = { getFiles: () => iter((opts.indexFiles ?? []).map(id => makeFile(byId.get(id)))), getFolders: () => iter([]) };
        // opts.rootOwner: who owns My Drive's root (the account, by default;
        // null when Drive does not say), which is how the viewer knows itself.
        const chain = (depth) => ({
          getId: () => 'ROOT',
          getFoldersByName: () => iter([depth >= 1 ? leaf : chain(depth + 1)]),
          getOwner: () => (opts.rootOwner === null ? null : { getEmail: () => opts.rootOwner ?? OWNER }),
        });
        return chain(0);
      },
      searchFiles: () => iter(opts.searchFiles ?? []),
    },
    CacheService: { getScriptCache: () => cache },
    PropertiesService: { getScriptProperties: () => ({ getProperty: (k) => { calls.props.push(k); return (opts.props ?? {})[k] ?? null; } }) },
    Utilities,
    HtmlService: { createHtmlOutput: out, XFrameOptionsMode: { ALLOWALL: 'ALLOWALL', DEFAULT: 'DEFAULT' } },
    ScriptApp: { getService: () => ({ getUrl: () => EXEC }) },
    Date, JSON, Math, Object, String, Number, Error, RegExp, Array,
  };
  if (!opts.noAdvancedDrive) sandbox.Drive = Drive;
  const ctx = vm.createContext(sandbox);
  // opts.keysGs: the Keys.gs drive-viewer-deploy renders at push time, loaded
  // as Apps Script would load a second file into the same global scope --
  // after Code.gs by default, before it with opts.keysFirst, since the order
  // is Google's to choose and the answer must not depend on it.
  if (opts.keysGs && opts.keysFirst) vm.runInContext(opts.keysGs, ctx, { filename: 'Keys.gs' });
  vm.runInContext(SRC, ctx, { filename: 'drive-html-viewer.gs' });
  if (opts.keysGs && !opts.keysFirst) vm.runInContext(opts.keysGs, ctx, { filename: 'Keys.gs' });
  // What drive-viewer-deploy substitutes per account; the source's own value
  // (true) stands unless a case says otherwise.
  if (opts.requireSigned !== undefined) ctx.REQUIRE_SIGNED = opts.requireSigned;
  return { ctx, calls, store, set active(v) { opts.active = v; } };
}

// The reference signature (node crypto), independent of the .gs code.
const KEY = 'k'.repeat(64);
const OWNERKEY = 'o'.repeat(48);
const PROPS = { DRIVE_VIEWER_SIGNING_KEY: KEY, DRIVE_VIEWER_OWNER_KEY: OWNERKEY };
function refSig(key, id) { return crypto.createHmac('sha256', key).update('v1:' + id).digest('base64url').slice(0, 22); }
const isNotFound = (r) => r && r.title === 'Not found' && /id="dv-nf"/.test(r.html);
// An owner token as artifact-url mints it: "<expiry>.<hmac22(owner key, 'pk1:' + expiry)>".
function refToken(key, exp) { return `${exp}.` + crypto.createHmac('sha256', key).update('pk1:' + exp).digest('base64url').slice(0, 22); }
const nowS = () => Math.floor(Date.now() / 1000);
// The page inside sandboxed_'s wrapper: the JSON literal its script assigns to srcdoc.
function pageOf(r) {
  const m = /document\.getElementById\("dv-page"\)\.srcdoc = (".*");<\/script>/s.exec(r && r.html || '');
  return m ? JSON.parse(m[1]) : null;
}

// The link script sandboxed_ and pickerRender append to every framed page
// (2026-11-17): a framed page as served is its body unchanged, then that
// script once, last.
const MARK = 'data-dv="frame-links"';
const marks = (s) => String(s ?? '').split(MARK).length - 1;
const shimOf = (page, body) => (typeof page === 'string' && page.startsWith(body) ? page.slice(body.length) : null);
function framedAs(page, body) {
  const tail = shimOf(page, body);
  return tail !== null && marks(body) === 0 && marks(page) === 1 && /^<script data-dv="frame-links">[\s\S]*<\/script>$/.test(tail);
}

function pageData(html) {
  const line = html.split('\n').find(l => l.startsWith('var DATA = '));
  if (!line) throw new Error('no DATA line in the picker page');
  return JSON.parse(line.slice('var DATA = '.length, -1));
}

if (process.argv[2] === '--sign') {
  // The viewer's own signId_, for signing.sh's parity check.
  const w = world();
  process.stdout.write(w.ctx.signId_(process.argv[3], process.argv[4]));
  process.exit(0);
}

if (process.argv[2] === '--token-ok') {
  // The viewer's own ownerTokenOk_ with this owner key, for signing.sh.
  const w = world({ props: { DRIVE_VIEWER_OWNER_KEY: process.argv[3] } });
  process.stdout.write(w.ctx.ownerTokenOk_(process.argv[4]) ? '1' : '0');
  process.exit(0);
}

if (process.argv[2] === '--keys-gs') {
  // A Keys.gs as drive-viewer-deploy really rendered it (test/drive-viewer/
  // deploy.sh captures the pushed copy), against stale properties of the same
  // names: "<signing ok> <owner ok> <functions it adds>", each ok 1 when
  // scriptKey_ answers the expected value in both load orders.
  const src = fs.readFileSync(process.argv[3], 'utf8');
  const [wantS, wantO] = [process.env.EXPECT_SIGNING || '', process.env.EXPECT_OWNER || ''];
  const stale = { DRIVE_VIEWER_SIGNING_KEY: 's'.repeat(64), DRIVE_VIEWER_OWNER_KEY: 'p'.repeat(48) };
  let sOk = 1, oOk = 1;
  for (const keysFirst of [false, true]) {
    const w = world({ props: stale, keysGs: src, keysFirst });
    if (w.ctx.scriptKey_('DRIVE_VIEWER_SIGNING_KEY') !== wantS) sOk = 0;
    if (w.ctx.scriptKey_('DRIVE_VIEWER_OWNER_KEY') !== wantO) oOk = 0;
  }
  const bare = world(), keyed = world({ keysGs: src });
  const fns = Object.keys(keyed.ctx).filter(k => typeof keyed.ctx[k] === 'function' && typeof bare.ctx[k] !== 'function');
  process.stdout.write(`${sOk} ${oOk} ${fns.length}`);
  process.exit(0);
}

if (process.argv[2] === '--sandboxed') {
  // sandboxed_(name, the text of a file): the exact wrapper a signed link
  // serves, for loading a fixture in a real browser.
  process.stdout.write(world().ctx.sandboxed_(process.argv[3], fs.readFileSync(process.argv[4], 'utf8')));
  process.exit(0);
}

if (process.argv[2] === '--verdicts') {
  const w = world();
  for (const n of process.argv.slice(3)) process.stdout.write(`${n}\t${w.ctx.isMachineFolder_(n) ? 1 : 0}\n`);
  process.exit(0);
}

let pass = 0, fail = 0;
function ok(name, cond, extra = '') {
  if (cond) { pass++; console.log(`  PASS  ${name}`); } else { fail++; console.log(`  FAIL  ${name}${extra ? ' -- ' + extra : ''}`); }
}

console.log('================ the owner gate ================');
{
  const w = world({ active: '', requireSigned: false });
  const r = w.ctx.doGet({ parameter: { view: 'all' } });
  ok('without signing, an anonymous visitor gets the owner-only page', /Owner only/.test(r.html) && r.title === 'Owner only');
  ok('... and nothing was listed or cached', w.calls.list.length === 0 && w.calls.cacheGet === 0);
  ok('... and the page names no account', !r.html.includes(OWNER));
  let threw = '';
  try { w.ctx.pickerRender('P1'); } catch (e) { threw = String(e.message); }
  ok('pickerRender refuses an anonymous caller with no signature', threw === 'not found');
}
{
  const w = world({ active: 'someone.else@example.com', requireSigned: false });
  const r = w.ctx.doGet({ parameter: { view: 'all' } });
  ok('another signed-in account is refused', /Owner only/.test(r.html) && w.calls.list.length === 0);
}
{
  const w = world({ active: 'Owner@Example.com' });
  const r = w.ctx.doGet({ parameter: { view: 'all' } });
  ok('the owner (any letter case) gets the picker', r.title === 'All pages' && /id="pick"/.test(r.html));
  ok('the picker keeps the default frame protection', r.xfo === null);
  ok('the picker sets a mobile viewport', r.meta.viewport === 'width=device-width, initial-scale=1');
}

console.log('================ the listing ================');
{
  const w = world({ active: OWNER });
  const d = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html);
  const idx = d.index;
  const byName = Object.fromEntries(idx.files.map(r => [r[1], r]));
  const folderOf = (n) => idx.folders[byName[n][2]];
  ok('the base URL is the web app\'s own', d.base === EXEC);
  ok('the Drive API was asked for folders and for text/html + octet-stream pages', w.calls.list.some(a => /folder/.test(a.q)) && w.calls.list.some(a => /text\/html/.test(a.q) && /octet-stream/.test(a.q) && /'me' in owners/.test(a.q) && /trashed = false/.test(a.q)));
  ok('every page of each query was read (paging)', w.calls.list.filter(a => a.pageToken).length >= 4);
  ok('an octet-stream page named .html is listed', !!byName['Nebula Teardown (2026-09-07).html']);
  ok('an octet-stream zip is not', !byName['installer.zip']);
  ok('.htm counts as a page', !!byName['old.htm']);
  ok('a folder path is computed from the folder map', folderOf('overview.html') === '[01] Personal/[07] Customisations/Sapphire Dashboard source/design');
  ok('a page at the My Drive root has the empty path', folderOf('root page.html') === '');
  ok('a parent outside the map is labelled, not dropped', folderOf('shared.html') === '(outside My Drive)');
  ok('files come newest first', idx.files.every((r, i, a) => i === 0 || a[i - 1][3] >= r[3]));
  ok('a Backups page is flagged machine-written', byName['snapshot.html'][5] === 1);
  ok('a Messages Backup export page is flagged', byName['chat 42.html'][5] === 1);
  ok('a hidden page is flagged', byName['.hidden.html'][5] === 1);
  ok('a filed page is not flagged', byName['overview.html'][5] === 0 && byName['root page.html'][5] === 0);
  ok('an artifact and the master plan are shown, not hidden', byName['Filing Audit (2026-09-27).html'][5] === 0 && byName['master-plan.html'][5] === 0);
  ok('the listing says how it was made', idx.via === 'drive-api' && idx.partial === false);
}

console.log('================ escaping ================');
{
  const evil = '</script><img src=x onerror=alert(1)>.html';
  const dollar = 'a $& $1 b.html';
  const fx = fixture([
    { id: 'E1', name: evil, parents: ['F1'], modifiedTime: '2026-09-27T01:00:00Z', size: '1', mimeType: 'text/html' },
    { id: 'E2', name: dollar, parents: ['F1'], modifiedTime: '2026-09-27T02:00:00Z', size: '1', mimeType: 'text/html' },
    { id: 'E3', name: 'line\u2028sep.html', parents: ['F1'], modifiedTime: '2026-09-27T03:00:00Z', size: '1', mimeType: 'text/html' },
  ]);
  const w = world({ active: OWNER, fixture: fx });
  const html = w.ctx.doGet({ parameter: { view: 'all' } }).html;
  ok('a name cannot close the script element', !html.includes('</script><img'));
  ok('U+2028 in a name is escaped', !html.includes('\u2028'));
  const names = pageData(html).index.files.map(r => r[1]);
  ok('the hostile name round-trips exactly', names.includes(evil));
  ok('"$&" and "$1" in a name are not replacement patterns', names.includes(dollar));
  ok('the page writes names with textContent only', !/innerHTML/.test(html));
}

console.log('================ the cache ================');
{
  const w = world({ active: OWNER });
  w.ctx.doGet({ parameter: { view: 'all' } });
  const n1 = w.calls.list.length;
  w.ctx.doGet({ parameter: { view: 'all' } });
  ok('a second open is served from the cache', w.calls.list.length === n1);
  w.ctx.doGet({ parameter: { view: 'all', refresh: '1' } });
  ok('refresh=1 lists again', w.calls.list.length > n1);
}
{
  // Enough pages, with multi-byte names, to need several chunks.
  const extra = [];
  for (let i = 0; i < 900; i++) {
    extra.push({ id: 'X' + String(i).padStart(4, '0') + 'abcdefghijklmnopqrstuvwxyz', name: `Rapport — ünïcødé № ${i} (2026-09-${String(i % 28 + 1).padStart(2, '0')}).html`, parents: ['F2'], modifiedTime: new Date(Date.UTC(2026, 8, 1) + i * 60000).toISOString(), size: '1234', mimeType: 'text/html' });
  }
  const w = world({ active: OWNER, fixture: fixture(extra) });
  const first = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
  const chunks = Number(w.store.get('picker:v1:n'));
  ok('a large listing is split across cache entries', chunks > 1, `chunks=${chunks}`);
  const again = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
  ok('the chunks reassemble to the same listing', JSON.stringify(again) === JSON.stringify(first));
  // A lost chunk is a rebuild, never a broken page.
  w.store.delete('picker:v1:1');
  const before = w.calls.list.length;
  const rebuilt = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
  ok('a missing chunk makes it list again', w.calls.list.length > before && rebuilt.files.length === first.files.length);
}

{
  // Emoji (surrogate pairs) in every name, and the chunk size swept across a
  // range of small values, so that some cut is certain to land inside a pair.
  const extra = [];
  for (let i = 0; i < 6; i++) extra.push({ id: 'S' + i, name: '\u{1F4C8}\u{1F4C4}\u{1F9FE}\u{1F5C2} r' + i + '.html', parents: ['F2'], modifiedTime: new Date(Date.UTC(2026, 8, 1) + i * 60000).toISOString(), size: '1', mimeType: 'text/html' });
  let good = 0, tried = 0;
  for (let cs = 80; cs < 110; cs++) {
    const w = world({ active: OWNER, fixture: fixture(extra) });
    w.ctx.PICKER_CHUNK_CHARS = cs;
    const first = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
    if (!(Number(w.store.get('picker:v1:n')) > 1)) continue;
    tried++;
    const again = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
    if (JSON.stringify(again) === JSON.stringify(first) && !JSON.stringify(again).includes('\uFFFD')) good++;
  }
  ok('names with surrogate pairs survive a chunked, UTF-8 cache at every cut', tried > 20 && good === tried, `good ${good} of ${tried}`);
}

console.log('================ when the Drive API fails ================');
{
  const folderA = { getId: () => 'FA2', getName: () => '[02] Work', getParents: () => iter([{ getId: () => 'ROOT', getName: () => 'My Drive', getParents: () => iter([]) }]) };
  const w = world({ active: OWNER, driveThrows: true, searchFiles: [makeFile({ id: 'D9', name: 'z.html', t: 5, parentObj: folderA })] });
  const idx = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
  ok('a declared but disabled Drive API falls back to DriveApp', idx.via === 'driveapp' && idx.files.length === 1 && idx.folders[idx.files[0][2]] === '[02] Work');
}
{
  const w = world({ active: OWNER, endless: true });
  const idx = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
  ok('a listing cut off at the page cap says partial', idx.via === 'drive-api' && idx.partial === true);
}

console.log('================ rendering one page (pickerRender) ================');
{
  const fx = fixture([
    { id: 'R1aaaaaaaaaa', name: 'overview.html', parents: ['F4'], modifiedTime: '2026-09-20T10:00:00Z', size: '9', mimeType: 'text/html' },
    { id: 'M1aaaaaaaaaa', name: 'notes.md', parents: ['F1'], modifiedTime: '2026-09-01T00:00:00Z', size: '1', mimeType: 'text/markdown' },
  ]);
  const w = world({ active: OWNER, props: PROPS, fixture: fx, bodies: { R1aaaaaaaaaa: '<h1>hi</h1>' }, sizes: { BIGaaaaaaaaa: 1 } });
  const r = w.ctx.pickerRender('R1aaaaaaaaaa', refSig(KEY, 'R1aaaaaaaaaa'));
  ok('the owner gets a signed row\'s HTML, with the link script appended once', framedAs(r.html, '<h1>hi</h1>') && r.name === 'overview.html' && r.id === 'R1aaaaaaaaaa');
  let threw = '';
  try { w.ctx.pickerRender('R1aaaaaaaaaa'); } catch (e) { threw = String(e.message); }
  ok('... but not without the signature, owner or not (a page the owner opens could call it)', threw === 'not found');
  threw = '';
  try { w.ctx.pickerRender('M1aaaaaaaaaa', refSig(KEY, 'M1aaaaaaaaaa')); } catch (e) { threw = String(e.message); }
  ok('a Markdown file is refused even to the owner (the picker lists only pages)', threw === 'not found');
}

console.log('================ without the Advanced Drive service ================');
{
  const folderA = { getId: () => 'FA', getName: () => '[02] Work', getParents: () => iter([]) };
  const folderB = { getId: () => 'FB', getName: () => 'Reports', getParents: () => iter([folderA]) };
  // FA's parent chain ends at the root: give it the root as its parent.
  folderA.getParents = () => iter([{ getId: () => 'ROOT', getName: () => 'My Drive', getParents: () => iter([]) }]);
  const files = [makeFile({ id: 'D1', name: 'a.html', t: 2000, parentObj: folderB }), makeFile({ id: 'D2', name: 'b.html', t: 1000, parentObj: folderA })];
  const w = world({ active: OWNER, noAdvancedDrive: true, searchFiles: files });
  const idx = pageData(w.ctx.doGet({ parameter: { view: 'all' } }).html).index;
  ok('DriveApp answers when the service is off', idx.via === 'driveapp' && idx.files.length === 2);
  ok('... with the folder paths walked up', idx.folders[idx.files[0][2]] === '[02] Work/Reports' && idx.folders[idx.files[1][2]] === '[02] Work');
}

console.log('================ the routes that were there before ================');
{
  const w = world({ active: '', requireSigned: false });
  const r = w.ctx.doGet({ parameter: { id: 'P1' } });
  ok('without signing, ?id= still renders for whoever the deployment lets in', r.title === 'overview.html' && pageOf(r) !== null);
  ok('... but is no longer frameable (one origin: a framed route is a readable one)', r.xfo === null);
  const baked = world({ active: '', requireSigned: false, bodies: { P1: '<script>var BAKED_STATE = {};</script>' } }).ctx.doGet({ parameter: { id: 'P1' } });
  ok('without signing, a self-saving page is served bare, told its id (a write-back page)', pageOf(baked) === null && baked.html.includes('window.__DRIVE_FILE_ID="P1"'));
  const src = SRC;
  ok('the index links to the picker', src.includes("'\" target=\"_top\" rel=\"noreferrer\">every page in this Drive</a>"));
  const idx = world({ active: OWNER, indexFiles: ['P1'] }).ctx.doGet({ parameter: {} });
  ok('... and the owner\'s index renders with that link', idx.title === 'Published artifacts' && idx.html.includes(`${EXEC}?view=all"`));
}

console.log('================ signed links: everything an anonymous request can reach ================');
// The deployment the owner chose (2026-09-27): anonymous access, REQUIRE_SIGNED,
// both keys in the script properties. Every route is asked for anonymously.
{
  const extra = [
    { id: 'M1aaaaaaaaaa', name: 'notes.md', parents: ['F1'], modifiedTime: '2026-09-01T00:00:00Z', size: '1', mimeType: 'text/markdown' },
    { id: 'T1aaaaaaaaaa', name: 'gone.html', parents: ['F1'], modifiedTime: '2026-09-01T00:00:00Z', size: '1', mimeType: 'text/html', trashed: true },
    { id: 'K1aaaaaaaaaa', name: 'bank.p12', parents: ['F1'], modifiedTime: '2026-09-01T00:00:00Z', size: '1', mimeType: 'application/x-pkcs12' },
    { id: 'G1aaaaaaaaaa', name: 'disguised.html', parents: ['F1'], modifiedTime: '2026-09-01T00:00:00Z', size: '1', mimeType: 'application/pdf' },
    { id: 'P1aaaaaaaaaa', name: 'overview.html', parents: ['F4'], modifiedTime: '2026-09-20T10:00:00Z', size: '100', mimeType: 'text/html' },
    { id: 'P5aaaaaaaaaa', name: 'Nebula (2026-09-07).html', parents: ['F1'], modifiedTime: '2026-09-07T10:00:00Z', size: '9', mimeType: 'application/octet-stream' },
    { id: 'P6aaaaaaaaaa', name: 'installer.zip', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'application/octet-stream' },
    { id: 'BIGaaaaaaaaa', name: 'huge.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'ERRaaaaaaaaa', name: 'flaky.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html', blobThrows: true },
    // The review's finding 4: the signer trusts a copyable xattr and cannot
    // see a folder's owner, so the viewer checks both itself.
    { id: 'OTHaaaaaaaaa', name: 'theirs.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html', owner: 'someone@else.com' },
    { id: 'NOOaaaaaaaaa', name: 'shared-drive.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html', owner: null },
    { id: 'BLKaaaaaaaaa', name: 'blank-owner.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html', owner: '' },
    { id: 'BKPaaaaaaaaa', name: 'snapshot.html', parents: ['F6'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'MSGaaaaaaaaa', name: 'chat 42.html', parents: ['F9'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'HIDaaaaaaaaa', name: '.hidden.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'REVaaaaaaaaa', name: 'withdrawn.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'ARTaaaaaaaaa', name: 'Audit (2026-09-27).html', parents: ['FA'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'text/html' },
  ];
  const anon = (params, o = {}) => {
    const w = world({ active: '', props: { ...PROPS, DRIVE_VIEWER_REVOKED_IDS: 'Xaaaaaaaaaaa, REVaaaaaaaaa\nYaaaaaaaaaaa' }, fixture: fixture(extra), sizes: { BIGaaaaaaaaa: 11 * 1024 * 1024 }, bodies: { P1aaaaaaaaaa: '<h1>the page</h1>' }, indexFiles: ['P1aaaaaaaaaa', 'M1aaaaaaaaaa'], ...o });
    return { w, r: w.ctx.doGet({ parameter: params }) };
  };
  const good = refSig(KEY, 'P1aaaaaaaaaa');

  let { w, r } = anon({});
  ok('the bare index: Not found', isNotFound(r));
  ok('... and Drive was not touched', w.calls.getById.length === 0 && w.calls.list.length === 0);
  ok('the Not found page names no file and no folder', !/overview|Artifacts|Personal|Owner only/.test(r.html));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa' }));
  ok('?id= with no signature: Not found, the file never opened', isNotFound(r) && w.calls.getById.length === 0);
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: 'A'.repeat(22) }));
  ok('?id= with a wrong signature: Not found, the file never opened', isNotFound(r) && w.calls.getById.length === 0);
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good.slice(0, 21) }));
  ok('a truncated signature: Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good.slice(0, 21) + (good[21] === 'A' ? 'B' : 'A') }));
  ok('a signature one character off: Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P5aaaaaaaaaa', s: good }));
  ok('a valid signature for ANOTHER file: Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }));
  ok('a valid signature: the page, whole, frameable', r.title === 'overview.html' && framedAs(pageOf(r), '<h1>the page</h1>') && r.xfo === 'ALLOWALL');
  ok('... inside a sandboxed frame WITHOUT allow-same-origin (no google.script.run, no reach into the script)',
    /<iframe id="dv-page"[^>]*sandbox="allow-scripts[^"]*"/.test(r.html) && !/allow-same-origin/.test(r.html));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }, { bodies: { P1aaaaaaaaaa: '</script><script>parent.BAD=1</script>\u2028' } }));
  ok('... and a page cannot close the wrapper\'s script element', framedAs(pageOf(r), '</script><script>parent.BAD=1</script>\u2028') && (r.html.match(/<\/script>/g) || []).length === 1);
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }, { bodies: { P1aaaaaaaaaa: '<script>var BAKED_STATE = {};</script>' } }));
  ok('under signing even a self-saving page is sandboxed, and not told its id', pageOf(r) !== null && !r.html.includes('__DRIVE_FILE_ID'));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }, { noUserinfoScope: true }));
  ok('a valid signature where Session needs a scope the manifest lacks (production): the page', r.title === 'overview.html' && framedAs(pageOf(r), '<h1>the page</h1>'));
  ({ w, r } = anon({ id: 'OTHaaaaaaaaa', s: refSig(KEY, 'OTHaaaaaaaaa') }, { noUserinfoScope: true }));
  ok('... another account\'s page, correctly signed, still Not found there', isNotFound(r));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }, { noUserinfoScope: true, rootOwner: null }));
  ok('... and with the account unknown (no root owner), Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }, { rootOwner: 'someone@else.com' }));
  ok('... and a root owned by another address than the page\'s owner, Not found', isNotFound(r));
  // Two blanks must not compare equal: a page whose owner reports no address,
  // with the account itself unknown, is refused (the review of #143).
  ({ w, r } = anon({ id: 'BLKaaaaaaaaa', s: refSig(KEY, 'BLKaaaaaaaaa') }, { noUserinfoScope: true, rootOwner: null }));
  ok('... and a page whose owner has no address, with the account unknown, Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P5aaaaaaaaaa', s: refSig(KEY, 'P5aaaaaaaaaa') }));
  ok('an octet-stream .html that is signed: served', r.title === 'Nebula (2026-09-07).html');
  for (const [id, what] of [['M1aaaaaaaaaa', 'a Markdown file'], ['T1aaaaaaaaaa', 'a trashed page'], ['K1aaaaaaaaaa', 'a .p12'],
    ['G1aaaaaaaaaa', 'a PDF named .html'], ['P6aaaaaaaaaa', 'an octet-stream .zip'], ['BIGaaaaaaaaa', 'a page over MAX_BYTES'],
    ['NOPEaaaaaaaa', 'an id Drive does not know'], ['OTHaaaaaaaaa', 'a page another account owns'],
    ['NOOaaaaaaaaa', 'a page with no owner (a shared drive)'], ['BKPaaaaaaaaa', 'a page under [05] Backups'],
    ['MSGaaaaaaaaa', 'a page under Messages Backup'], ['HIDaaaaaaaaa', 'a hidden page'],
    ['REVaaaaaaaaa', 'a page in DRIVE_VIEWER_REVOKED_IDS']]) {
    ({ w, r } = anon({ id, s: refSig(KEY, id) }));
    ok(`${what}, correctly signed: Not found, no error text`, isNotFound(r) && !/<pre/.test(r.html));
  }
  ({ w, r } = anon({ id: 'ARTaaaaaaaaa', s: refSig(KEY, 'ARTaaaaaaaaa') }));
  ok('a page in the artifacts folder (shown, not a machine tree) is served', r.title === 'Audit (2026-09-27).html');
  ({ w, r } = anon({ id: 'ERRaaaaaaaaa', s: refSig(KEY, 'ERRaaaaaaaaa') }));
  ok('a Drive error while serving a signed page: Not found, the message never shown', isNotFound(r) && !/secret folder/.test(r.html));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good, path: '/[01] Personal/x.html' }));
  ok('a signed id with a ?path= beside it: refused whole', isNotFound(r));
  ({ w, r } = anon({ path: '/[01] Personal/[07] Customisations/overview.html' }));
  ok('?path=/ browsing: Not found', isNotFound(r) && w.calls.getById.length === 0);
  ({ w, r } = anon({ path: 'overview.html' }));
  ok('?path= under the artifacts root: Not found', isNotFound(r));
  ({ w, r } = anon({ name: 'overview.html' }));
  ok('?name=: Not found', isNotFound(r));
  ({ w, r } = anon({ view: 'all' }));
  ok('?view=all without the owner key: Not found, nothing listed', isNotFound(r) && w.calls.list.length === 0);
  ({ w, r } = anon({ view: 'all', k: OWNERKEY }));
  ok('?view=all with the RAW owner key: Not found (only a token opens it)', isNotFound(r));
  ({ w, r } = anon({ view: 'all', t: refToken(OWNERKEY, nowS() + 3600).slice(0, -1) + 'x' }));
  ok('?view=all with a wrong owner key: Not found', isNotFound(r) && w.calls.list.length === 0);
  ({ w, r } = anon({ view: 'all', t: refToken(OWNERKEY, nowS() - 1) }));
  ok('... an expired owner token: Not found', isNotFound(r));
  ({ w, r } = anon({ view: 'all', t: refToken(OWNERKEY, nowS() + 8 * 86400) }));
  ok('... a token claiming more than seven days: Not found', isNotFound(r));
  ({ w, r } = anon({ view: 'all', t: refToken(KEY, nowS() + 3600) }));
  ok('... or with the SIGNING key as the owner key: Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: good }, { props: {} }));
  ok('no signing key in the script properties: even a "valid" signature is Not found', isNotFound(r));
  ({ w, r } = anon({ id: 'P1aaaaaaaaaa', s: refSig('short', 'P1aaaaaaaaaa') }, { props: { DRIVE_VIEWER_SIGNING_KEY: 'short' } }));
  ok('a malformed signing key fails closed', isNotFound(r));
  ({ w, r } = anon({ view: 'all', t: refToken('', nowS() + 3600) }, { props: { DRIVE_VIEWER_OWNER_KEY: '' } }));
  ok('an unset owner key never matches an empty k', isNotFound(r));

  // google.script.run from any page the script serves.
  const run = (fn) => { try { return { v: fn() }; } catch (e) { return { e: String(e.message) }; } };
  ({ w } = anon({}));
  ok('pickerRender with a valid signature: the page', framedAs(run(() => w.ctx.pickerRender('P1aaaaaaaaaa', good)).v?.html, '<h1>the page</h1>'));
  ok('pickerRender with none: not found', run(() => w.ctx.pickerRender('P1aaaaaaaaaa')).e === 'not found');
  ok('pickerRender with a wrong one: not found', run(() => w.ctx.pickerRender('P1aaaaaaaaaa', 'A'.repeat(22))).e === 'not found');
  ok('pickerRender of a signed Markdown file: not found', run(() => w.ctx.pickerRender('M1aaaaaaaaaa', refSig(KEY, 'M1aaaaaaaaaa'))).e === 'not found');
  w.calls.getById.length = 0;
  ok('saveState from an anonymous page: view-only, before any file is opened', /^view-only/.test(run(() => w.ctx.saveState('P1aaaaaaaaaa', '{}')).e) && w.calls.getById.length === 0);
  const pub = Object.keys(w.ctx).filter(n => typeof w.ctx[n] === 'function' && /^[a-z]/.test(n) && !/_$/.test(n)).sort();
  ok('the functions google.script.run can reach are doGet, pickerRender, saveState', JSON.stringify(pub) === JSON.stringify(['doGet', 'pickerRender', 'saveState']), pub.join(','));

  // The owner key: the picker and the index, every page link signed.
  const tok = refToken(OWNERKEY, nowS() + 3600);
  ({ w, r } = anon({ view: 'all', t: tok }));
  ok('?view=all with a current owner token: the picker', r.title === 'All pages');
  const d = pageData(r.html);
  const rowOf = Object.fromEntries(d.index.files.map(x => [x[1], x]));
  ok('... every .html row carries its signature', rowOf['overview.html'][6] === good && rowOf['Nebula (2026-09-07).html'][6] === refSig(KEY, 'P5aaaaaaaaaa'));
  ok('... and the page keeps the TOKEN for its own "list again" link, never the key', d.t === tok && r.html.includes('"?view=all&refresh=1" + kq') && !r.html.includes(OWNERKEY));
  ok('... the signatures were not cached with the listing', ![...w.store.values()].some(v => v.includes(good)));
  ok('... the picker page asks for no referrer', r.html.includes('<meta name="referrer" content="no-referrer">'));
  ok('... and hands pickerRender the row\'s signature', r.html.includes('.pickerRender(id, sigOf[id] || "")'));
  ({ w, r } = anon({ t: tok }));
  ok('the index with the owner key: listed', r.title === 'Published artifacts');
  ok('... its page links are signed', r.html.includes(`?id=P1aaaaaaaaaa&amp;s=${good}"`));
  ok('... a Markdown artifact keeps a plain link', r.html.includes('?id=M1aaaaaaaaaa"'));
  ok('... and its picker link carries the token, not the key', r.html.includes(`?view=all&amp;t=${encodeURIComponent(tok)}"`) && !r.html.includes(OWNERKEY));
}
{
  // The owner, when Google names them, keeps every route.
  const w = world({ active: OWNER, props: PROPS });
  ok('a named owner: unsigned ?id= renders', w.ctx.doGet({ parameter: { id: 'P1' } }).title === 'overview.html');
  const e = w.ctx.doGet({ parameter: { path: '/nowhere/x.html' } });
  ok('a named owner still sees an error\'s text', /<pre/.test(e.html));
}
{
  const w = world();
  ok('safeEqual_: equal', w.ctx.safeEqual_('abc', 'abc') === true);
  ok('safeEqual_: same length, different', w.ctx.safeEqual_('abc', 'abd') === false);
  ok('safeEqual_: a prefix is not equal', w.ctx.safeEqual_('abc', 'ab') === false);
  ok('the source fails closed: REQUIRE_SIGNED is true until the deploy says otherwise', /^var REQUIRE_SIGNED = true;$/m.test(SRC));
  ok('no key is spelled in the source', !/DRIVE_VIEWER_SIGNING_KEY\s*[:=]\s*['"][A-Za-z0-9_-]{16,}/.test(SRC));
}

{
  // Keys rendered at push time (drive-viewer-deploy writes Keys.gs) beat a
  // script property of the same name, so a rotation delivered by a redeploy
  // wins over a stale paste; the property is the fallback for the old steps.
  const NEWKEY = 'n'.repeat(64), NEWOWNER = 'w'.repeat(40);
  const keysGs = `var RENDERED_KEYS_ = {"DRIVE_VIEWER_SIGNING_KEY": "${NEWKEY}", "DRIVE_VIEWER_OWNER_KEY": "${NEWOWNER}"};\n`;
  for (const keysFirst of [false, true]) {
    const w = world({ props: PROPS, keysGs, keysFirst });
    const order = keysFirst ? 'loaded before Code.gs' : 'loaded after Code.gs';
    ok(`the rendered signing key beats a stale property (${order})`, w.ctx.scriptKey_('DRIVE_VIEWER_SIGNING_KEY') === NEWKEY);
    ok(`the rendered owner key beats a stale property (${order})`, w.ctx.scriptKey_('DRIVE_VIEWER_OWNER_KEY') === NEWOWNER);
  }
  let w = world({ props: PROPS });
  ok('with no Keys.gs the script property is used', w.ctx.scriptKey_('DRIVE_VIEWER_SIGNING_KEY') === KEY && w.ctx.scriptKey_('DRIVE_VIEWER_OWNER_KEY') === OWNERKEY);
  w = world({ props: PROPS, keysGs: 'var RENDERED_KEYS_ = {"DRIVE_VIEWER_SIGNING_KEY": "short"};\n' });
  ok('a malformed rendered key falls back to the property', w.ctx.scriptKey_('DRIVE_VIEWER_SIGNING_KEY') === KEY);
  ok('... and a name Keys.gs lacks falls back too', w.ctx.scriptKey_('DRIVE_VIEWER_OWNER_KEY') === OWNERKEY);
  w = world({ props: {}, keysGs: 'var RENDERED_KEYS_ = {"DRIVE_VIEWER_SIGNING_KEY": "short"};\n' });
  ok('a malformed rendered key and no property: no key, fails closed', w.ctx.scriptKey_('DRIVE_VIEWER_SIGNING_KEY') === '');
  w = world({ props: PROPS, keysGs: 'var RENDERED_KEYS_ = null;\n' });
  ok('a null RENDERED_KEYS_ does not throw and falls back', w.ctx.scriptKey_('DRIVE_VIEWER_SIGNING_KEY') === KEY);
  w = world({ props: {}, keysGs });
  ok('an inherited property name is not a key', w.ctx.scriptKey_('constructor') === '' && w.ctx.scriptKey_('__proto__') === '');

  // End to end, anonymously: a link signed with the rendered key is served,
  // one signed with the stale property's key is refused.
  const exp = nowS() + 3600;
  // The Apps Script project itself is a Drive file too, and after a push its
  // source holds Keys.gs: here its "blob" is that source, to prove no route
  // renders it -- Google's own getBlob() answer for a script is unverified.
  const fx = fixture([{ id: 'P1aaaaaaaaaa', name: 'overview.html', parents: ['F4'], modifiedTime: '2026-09-20T10:00:00Z', size: '5', mimeType: 'text/html' },
    { id: 'SCRIPTaaaaaa', name: 'Drive HTML Viewer', parents: ['ROOT'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'application/vnd.google-apps.script' },
    { id: 'SCRIPThtml1', name: 'Drive HTML Viewer.html', parents: ['F1'], modifiedTime: '2026-09-27T10:00:00Z', size: '5', mimeType: 'application/vnd.google-apps.script' }]);
  const Pf = { active: '', props: PROPS, keysGs, fixture: fx, bodies: { P1aaaaaaaaaa: '<h1>p</h1>', SCRIPTaaaaaa: keysGs, SCRIPThtml1: keysGs }, indexFiles: ['P1aaaaaaaaaa'] };
  let r = world(Pf).ctx.doGet({ parameter: { id: 'P1aaaaaaaaaa', s: refSig(NEWKEY, 'P1aaaaaaaaaa') } });
  ok('anonymous: a link signed with the rendered key is served', r.title === 'overview.html');
  r = world(Pf).ctx.doGet({ parameter: { id: 'P1aaaaaaaaaa', s: refSig(KEY, 'P1aaaaaaaaaa') } });
  ok('... one signed with the stale property key is refused', isNotFound(r));
  r = world(Pf).ctx.doGet({ parameter: { view: 'all', t: refToken(NEWOWNER, exp) } });
  ok('... the picker opens with a token of the rendered owner key', r.title === 'All pages');
  r = world(Pf).ctx.doGet({ parameter: { view: 'all', t: refToken(OWNERKEY, exp) } });
  ok('... and not with one of the stale owner key', isNotFound(r));

  // No response carries a key: every route, anonymous and owner, signed and
  // unsigned deployments, error pages and pickerRender included.
  const leaks = [];
  const routes = [{}, { id: 'P1aaaaaaaaaa' }, { id: 'P1aaaaaaaaaa', s: refSig(NEWKEY, 'P1aaaaaaaaaa') }, { path: '/x' }, { name: 'x' },
    { view: 'all' }, { view: 'all', t: refToken(NEWOWNER, exp) }, { t: refToken(NEWOWNER, exp) }, { id: 'NOPEaaaaaaaa', s: 'A'.repeat(22) },
    { id: 'SCRIPTaaaaaa' }, { id: 'SCRIPThtml1' }, { id: 'SCRIPThtml1', s: refSig(NEWKEY, 'SCRIPThtml1') }];
  const leaked = (x) => { const t = JSON.stringify(x); return t.includes(NEWKEY) || t.includes(NEWOWNER); };
  for (const active of ['', OWNER]) {
    for (const requireSigned of [true, false]) {
      for (const q of routes) {
        let out;
        try { out = world({ ...Pf, active, requireSigned }).ctx.doGet({ parameter: q }); } catch (e) { out = String(e && e.message); }
        if (leaked(out)) leaks.push(`${active || 'anon'} ${requireSigned} ${JSON.stringify(q)}`);
      }
    }
    let pr;
    try { pr = world({ ...Pf, active }).ctx.pickerRender('P1aaaaaaaaaa', refSig(NEWKEY, 'P1aaaaaaaaaa')); } catch (e) { pr = String(e); }
    if (leaked(pr)) leaks.push(`${active || 'anon'} pickerRender`);
  }
  ok('no route, for anyone, returns a rendered key -- the project\'s own source included', leaks.length === 0, leaks.join('; '));
  const own = world({ ...Pf, active: OWNER }).ctx.doGet({ parameter: { id: 'SCRIPTaaaaaa' } });
  ok('... the owner asking for the script project by id gets an error, not its source', /<pre/.test(own.html) && !own.html.includes('RENDERED_KEYS_'));
}

console.log('================ links inside the sandboxed frame (2026-11-17) ================');
// In a srcdoc frame the document is about:srcdoc and Safari resolves
// href="#x" against the embedding page, so every framed page carries one
// link script; a page served bare does not, and neither do the viewer's own
// pages, which are not framed. Behaviour of the script: link-shim.mjs.
{
  const fx = fixture([
    { id: 'H1aaaaaaaaaa', name: 'nav.html', parents: ['F4'], modifiedTime: '2026-11-17T10:00:00Z', size: '9', mimeType: 'text/html' },
    { id: 'M1aaaaaaaaaa', name: 'notes.md', parents: ['F1'], modifiedTime: '2026-11-17T10:00:00Z', size: '1', mimeType: 'text/markdown' },
  ]);
  const body = '<!doctype html><html><body><a href="#two">two</a><section id="two">2</section>' +
    '<script>var s = "</script>"; var t = \'<\\/script>\';</script></body></html>';
  const base = { props: PROPS, fixture: fx, bodies: { H1aaaaaaaaaa: body, M1aaaaaaaaaa: '# notes' } };
  const signed = world({ ...base, active: '' }).ctx.doGet({ parameter: { id: 'H1aaaaaaaaaa', s: refSig(KEY, 'H1aaaaaaaaaa') } });
  const servedTail = shimOf(pageOf(signed), body);
  ok('a signed .html: the srcdoc is the page byte for byte, then the link script once', framedAs(pageOf(signed), body));
  // Inside the wrapper the srcdoc is a JSON literal, so the marker is there
  // with its quotes escaped, once, and nowhere else.
  ok('... the wrapper itself carries no second copy outside the srcdoc',
    signed.html.split('data-dv=\\"frame-links\\"').length === 2 && marks(signed.html) === 0 &&
    (signed.html.match(/<\/script>/g) || []).length === 1);
  ok('... and a page with "</script>" inside its own strings is unchanged up to its last byte', pageOf(signed).slice(0, body.length) === body);

  const md = world({ ...base, active: OWNER }).ctx.doGet({ parameter: { id: 'M1aaaaaaaaaa' } });
  ok('Markdown goes through the same frame and gets it once too', marks(pageOf(md)) === 1 && /<pre/.test(pageOf(md)));

  const baked = '<script>var BAKED_STATE = {};</script><a href="#x">x</a>';
  const bare = world({ ...base, active: '', requireSigned: false, bodies: { H1aaaaaaaaaa: baked } }).ctx.doGet({ parameter: { id: 'H1aaaaaaaaaa' } });
  ok('a self-saving page on an unsigned deployment is served bare and untouched (no link script)',
    pageOf(bare) === null && marks(bare.html) === 0 && bare.html.endsWith(baked));
  const bakedSigned = world({ ...base, active: '', bodies: { H1aaaaaaaaaa: baked } }).ctx.doGet({ parameter: { id: 'H1aaaaaaaaaa', s: refSig(KEY, 'H1aaaaaaaaaa') } });
  ok('... while under signing it is framed, and so carries it once', framedAs(pageOf(bakedSigned), baked));
  const unsigned = world({ ...base, active: '', requireSigned: false }).ctx.doGet({ parameter: { id: 'H1aaaaaaaaaa' } });
  ok('an ordinary page on an unsigned deployment is framed and carries it once', framedAs(pageOf(unsigned), body));

  const w = world({ ...base, active: '' });
  const pr = w.ctx.pickerRender('H1aaaaaaaaaa', refSig(KEY, 'H1aaaaaaaaaa'));
  ok('pickerRender: the page, then the link script once', framedAs(pr.html, body));
  ok('... the same script the ?id= route serves (one definition)', servedTail !== null && shimOf(pr.html, body) === servedTail);
  const picker = w.ctx.doGet({ parameter: { view: 'all', t: refToken(OWNERKEY, nowS() + 3600) } });
  ok('... and the picker page adds none of its own, so its frame holds exactly one', picker.title === 'All pages' && marks(picker.html) === 0);

  const nf = world({ ...base, active: '' }).ctx.doGet({ parameter: {} });
  ok('the Not found page is not framed and carries none', isNotFound(nf) && marks(nf.html) === 0);
  const idx = world({ ...base, active: OWNER, indexFiles: ['H1aaaaaaaaaa'] }).ctx.doGet({ parameter: {} });
  ok('... nor does the index', idx.title === 'Published artifacts' && marks(idx.html) === 0);
  ok('the script names no attribute the artifact dependency scan reads as a file reference',
    servedTail !== null && !/(src|href|poster|action)\s*=/i.test(servedTail));
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
