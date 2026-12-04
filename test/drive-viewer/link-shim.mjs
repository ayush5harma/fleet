// What the link script every framed page carries does when a link is clicked
// (2026-11-17).
//
//   node test/drive-viewer/link-shim.mjs
//
// The script is taken from what sandboxed_() really serves (the .gs run in a
// vm, VIEWER_GS honoured so mutants.sh can point it at a mutated copy) and run
// against a hand-written fake DOM: just enough Element and Document for the
// calls it makes, and a window whose forbidden members (parent, top,
// postMessage, storage, network, google) record any access. What this cannot
// show is Safari itself: that a prevented click inside the real sandboxed
// srcdoc frame keeps the document, and that a _blank link escapes the
// sandbox. The fixture page in the PR is for that.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const here = path.dirname(fileURLToPath(import.meta.url));
const GS = process.env.VIEWER_GS || path.join(here, '..', '..', 'scripts', 'drive-html-viewer.gs');

let pass = 0, fail = 0;
function ok(name, cond, extra = '') {
  if (cond) { pass++; console.log(`  PASS  ${name}`); } else { fail++; console.log(`  FAIL  ${name}${extra ? ' -- ' + extra : ''}`); }
}

// The script as served: the srcdoc of sandboxed_'s wrapper, minus the page.
function servedShim() {
  const ctx = vm.createContext({});
  vm.runInContext(fs.readFileSync(GS, 'utf8'), ctx, { filename: 'drive-html-viewer.gs' });
  const body = '<p>page</p>';
  const m = /document\.getElementById\("dv-page"\)\.srcdoc = (".*");<\/script>/s.exec(ctx.sandboxed_('t.html', body));
  if (!m) return null;
  const page = JSON.parse(m[1]);
  const s = /^<p>page<\/p><script data-dv="frame-links">([\s\S]*)<\/script>$/.exec(page);
  return s ? s[1] : null;
}

class Node_ {
  constructor(nodeName, parent) { this.nodeName = nodeName; this.parentNode = parent || null; this.nodeType = 1; }
}
class El extends Node_ {
  constructor(tag, attrs, parent, doc) {
    super(tag.toUpperCase(), parent);
    this.attrs = Object.assign({}, attrs);
    this.open = false;
    this.scrolled = 0;
    doc.all.push(this);
  }
  getAttribute(n) { return Object.prototype.hasOwnProperty.call(this.attrs, n) ? this.attrs[n] : null; }
  setAttribute(n, v) { this.attrs[n] = String(v); }
  closest(sel) {
    if (sel !== 'a[href]') throw new Error('unexpected selector ' + sel);
    for (let n = this; n instanceof El; n = n.parentNode) if (n.nodeName === 'A' && n.getAttribute('href') !== null) return n;
    return null;
  }
  scrollIntoView() { this.scrolled++; }
}

// One page: nav links, a collapsed <details> holding the target, an element
// that is itself a <details>, a legacy <a name>, and a non-ASCII id.
function page() {
  const doc = new Node_('#document', null);
  doc.nodeType = 9;
  doc.all = [];
  doc.listeners = [];
  doc.addEventListener = (type, fn, capture) => doc.listeners.push({ type, fn, capture });
  doc.getElementById = (id) => doc.all.find(e => e.attrs.id === id) || null;
  doc.getElementsByName = (n) => doc.all.filter(e => e.attrs.name === n);
  const html = new El('html', {}, doc, doc);
  const body = new El('body', {}, html, doc);
  const nav = new El('nav', {}, body, doc);
  const det = new El('details', {}, body, doc);
  const two = new El('section', { id: 'two' }, det, doc);
  const ownDet = new El('details', { id: 'more' }, body, doc);
  const legacy = new El('a', { name: 'legacy' }, body, doc);
  const cafe = new El('h2', { id: 'café' }, body, doc);
  const a = (attrs) => new El('a', attrs, nav, doc);
  return { doc, det, two, ownDet, legacy, cafe, a, body };
}

// A window for the script: document and scrollTo, plus traps on everything
// it must never touch.
function frame(shim, p, runs = 1) {
  const touched = [];
  const scrolls = [];
  const sandbox = { document: p.doc, scrollTo: (x, y) => scrolls.push([x, y]) };
  for (const n of ['parent', 'top', 'opener', 'frames', 'postMessage', 'localStorage', 'sessionStorage', 'indexedDB',
    'fetch', 'XMLHttpRequest', 'WebSocket', 'navigator', 'location', 'google', 'open']) {
    Object.defineProperty(sandbox, n, { get() { touched.push(n); return undefined; }, configurable: true });
  }
  sandbox.window = sandbox;
  const ctx = vm.createContext(sandbox);
  for (let i = 0; i < runs; i++) vm.runInContext(shim, ctx, { filename: 'frame-links.js' });
  return { touched, scrolls };
}

function click(p, target, o = {}) {
  const ev = {
    type: 'click', button: o.button ?? 0, target, defaultPrevented: !!o.prevented, prevented: 0,
    preventDefault() { this.defaultPrevented = true; this.prevented++; },
  };
  let threw = null;
  for (const l of p.doc.listeners) if (l.type === 'click') { try { l.fn.call(p.doc, ev); } catch (e) { threw = e; } }
  return { ev, threw };
}

const shim = servedShim();
ok('sandboxed_ serves the link script after the page', typeof shim === 'string' && shim.length > 0);
if (!shim) { console.log(`\n${pass} passed, ${fail} failed`); process.exit(1); }

{
  const p = page();
  const f = frame(shim, p, 2);
  const clicks = p.doc.listeners.filter(l => l.type === 'click');
  ok('run twice, it listens once', clicks.length === 1);
  ok('... on the document, in the bubble phase', clicks.length === 1 && !clicks[0].capture);

  let r = click(p, p.a({ href: '#two' }));
  ok('#two: the navigation is prevented', r.ev.prevented === 1 && !r.threw);
  ok('... the target is scrolled into view', p.two.scrolled === 1);
  ok('... and its collapsed <details> is opened', p.det.open === true);

  const link = p.a({ href: '#two' });
  const text = { nodeType: 3, nodeName: '#text', parentNode: link };
  p.two.scrolled = 0;
  r = click(p, text);
  ok('a click on the text inside the link counts as a click on the link', r.ev.prevented === 1 && p.two.scrolled === 1);

  p.two.scrolled = 0;
  r = click(p, p.a({ href: ' #two\n' }));
  ok('whitespace around the href is ignored, as the browser ignores it', r.ev.prevented === 1 && p.two.scrolled === 1);

  r = click(p, p.a({ href: '#more' }));
  ok('a target that is itself a <details> is opened', r.ev.prevented === 1 && p.ownDet.open === true && p.ownDet.scrolled === 1);

  r = click(p, p.a({ href: '#legacy' }));
  ok('#name falls back to <a name>', r.ev.prevented === 1 && p.legacy.scrolled === 1);

  r = click(p, p.a({ href: '#caf%C3%A9' }));
  ok('a percent-encoded fragment is decoded', r.ev.prevented === 1 && p.cafe.scrolled === 1);

  f.scrolls.length = 0;
  r = click(p, p.a({ href: '#' }));
  ok('#: prevented, scrolls to the top', r.ev.prevented === 1 && JSON.stringify(f.scrolls) === '[[0,0]]');
  f.scrolls.length = 0;
  r = click(p, p.a({ href: '#top' }));
  ok('#top with no such id: prevented, scrolls to the top', r.ev.prevented === 1 && JSON.stringify(f.scrolls) === '[[0,0]]');

  f.scrolls.length = 0;
  const nowhere = p.a({ href: '#nowhere' });
  const before = p.doc.all.map(e => e.scrolled).join();
  r = click(p, nowhere);
  ok('a fragment with no target: prevented, nothing scrolled, nothing thrown',
    r.ev.prevented === 1 && !r.threw && f.scrolls.length === 0 && p.doc.all.map(e => e.scrolled).join() === before);
  r = click(p, p.a({ href: '#%E0%A4%A' }));
  ok('a malformed % fragment: prevented, nothing thrown', r.ev.prevented === 1 && !r.threw);

  let a = p.a({ href: 'https://example.com/x' });
  r = click(p, a);
  ok('https:// with no target: opened as _blank, the default not prevented', a.attrs.target === '_blank' && r.ev.prevented === 0 && !r.ev.defaultPrevented);
  ok('... with noopener and noreferrer in rel', /(^| )noopener( |$)/.test(a.attrs.rel) && /(^| )noreferrer( |$)/.test(a.attrs.rel));
  a = p.a({ href: 'HTTP://example.com/', rel: 'author', target: '_self' });
  r = click(p, a);
  ok('http:// (any case) with target _self: _blank, its own rel kept', a.attrs.target === '_blank' && a.attrs.rel === 'author noopener noreferrer' && r.ev.prevented === 0);
  for (const t of ['_parent', '_top']) {
    a = p.a({ href: 'https://example.com/', target: t });
    click(p, a);
    ok(`target ${t}: _blank`, a.attrs.target === '_blank');
  }
  a = p.a({ href: '//cdn.example.com/x' });
  click(p, a);
  ok('a protocol-relative link: _blank', a.attrs.target === '_blank');
  a = p.a({ href: 'https://example.com/', rel: 'noopener', target: '' });
  click(p, a);
  ok('an empty target counts as none; noopener is not doubled', a.attrs.target === '_blank' && a.attrs.rel === 'noopener noreferrer');

  for (const attrs of [{ href: 'https://example.com/', target: '_blank' }, { href: 'https://example.com/', target: 'side' }]) {
    a = p.a(attrs);
    const was = JSON.stringify(a.attrs);
    r = click(p, a);
    ok(`target="${attrs.target}" already set: unchanged`, JSON.stringify(a.attrs) === was && r.ev.prevented === 0);
  }
  for (const href of ['mailto:a@example.com', 'tel:+100', 'page2.html', '../up.html', '?q=1', 'javascript:void 0', 'data:text/plain,x', 'blob:https://x/y', '']) {
    a = p.a({ href });
    const was = JSON.stringify(a.attrs);
    r = click(p, a);
    ok(`"${href}": untouched, not prevented`, JSON.stringify(a.attrs) === was && r.ev.prevented === 0 && !r.threw);
  }

  p.two.scrolled = 0; p.det.open = false;
  r = click(p, p.a({ href: '#two' }), { prevented: true });
  ok('a click the page already prevented: ignored', r.ev.prevented === 0 && p.two.scrolled === 0 && p.det.open === false);
  a = p.a({ href: 'https://example.com/' });
  click(p, a, { prevented: true });
  ok('... an external link included', a.attrs.target === undefined);
  r = click(p, p.a({ href: '#two' }), { button: 1 });
  ok('a middle click: ignored', r.ev.prevented === 0 && p.two.scrolled === 0);
  a = p.a({ href: 'https://example.com/' });
  click(p, a, { button: 2 });
  ok('a right click on an external link: ignored', a.attrs.target === undefined);
  r = click(p, p.body);
  ok('a click outside any link: nothing', r.ev.prevented === 0 && !r.threw);
  r = click(p, p.a({ name: 'anchor-without-href' }));
  ok('an <a> without href: nothing', r.ev.prevented === 0 && !r.threw);

  ok('it touched nothing but the document and scrollTo (no parent, top, postMessage, storage, network, google)',
    f.touched.length === 0, f.touched.join(','));
}

console.log(`\n${pass} passed, ${fail} failed`);
process.exit(fail ? 1 : 0);
