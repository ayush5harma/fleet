/**
 * Drive HTML Viewer — render artifacts stored in Google Drive as real web pages.
 *
 * WHY THIS EXISTS
 * Google Drive will not render an .html file: opening one shows source or
 * downloads it, and a "share link" to it is therefore useless for anyone you
 * send it to. Every Artifact published from a Claude session is copied into
 * Drive as a standalone .html by scripts/archive-conversation.sh, so without a
 * viewer those files are dead weight. This Apps Script web app reads a file out
 * of Drive and serves its HTML, which turns each artifact into a shareable URL.
 *
 * The work account has had this as
 * "Drive HTML Viewer.gscript" at its My Drive root since 2026-08; the
 * personal account gets the same project.
 *
 * SETUP, SCRIPTED (2026-09-05): `drive-viewer-deploy [--work|--personal|--all]`
 * (scripts/drive-viewer-deploy.sh) pushes this file and its manifest through
 * clasp (Google's Apps Script CLI), reuses the project already at the My Drive
 * root, creates or updates the web-app deployment, verifies the index
 * renders, and stores the /exec URL as DRIVE_VIEWER_URL_WORK / _PERSONAL in
 * secrets.env.age. Two human steps per account, once per Mac, which `pending`
 * names: switch "Google Apps Script API" ON at script.google.com/home/
 * usersettings, and `drive-viewer-deploy --login --<account>` (a browser
 * consent). Either Mac can do either account; the URLs travel in the repo.
 *
 * SETUP BY HAND (the fallback the script replaces, once per account)
 *   1. Sign in to script.google.com as the target account.
 *   2. New project; name it "Drive HTML Viewer".
 *   3. Replace Code.gs with this file's contents. Save.
 *   4. Deploy > New deployment > type "Web app".
 *        Execute as:      Me
 *        Who has access:  "Anyone with the link"  (public rendering) or
 *                         "Only myself"           (private, sign-in required)
 *      Authorize when prompted (it asks for read-only Drive scope, below).
 *   5. Copy the /exec URL. That is VIEWER_URL below.
 *
 * USE
 *   <VIEWER_URL>                     index of every artifact, newest first
 *   <VIEWER_URL>?view=all            every .html in the account's My Drive in one
 *                                    searchable drop-down, rendered on selection
 *                                    (owner only; see THE PICKER below)
 *   <VIEWER_URL>?id=<driveFileId>&s=<sig>  one file by id, SIGNED (what the
 *                                    viewer-link .txt sidecars of
 *                                    scripts/html-sidecars.sh and artifact-url
 *                                    write); the only route an anonymous
 *                                    visitor has under REQUIRE_SIGNED
 *   <VIEWER_URL>?view=all&t=<owner token>  the picker, for whoever holds a current token
 *   <VIEWER_URL>?id=<driveFileId>    render one file by id, unsigned: the owner,
 *                                    or a deployment without REQUIRE_SIGNED
 *   <VIEWER_URL>?path=project/x.html render one file by path under ROOT_PATH
 *   <VIEWER_URL>?path=/[01] Personal/... a leading "/" resolves from My Drive root
 *   (the index, the picker and both ?path= forms are the owner's only under
 *   REQUIRE_SIGNED -- the index and the picker also with &t=<owner token>)
 *
 * WHO CAN OPEN IT. Until 2026-09-27 that was the deployment's access setting
 * alone: under "anyone with the link" every route above except ?view=all
 * served whoever held the /exec URL, and ?id= and ?path=/ reached ANY file in
 * the account's Drive (bank statements, a .p12), so one leaked link read
 * everything. The owner's decision that day was to keep public links and
 * close that with SIGNED LINKS (below); REQUIRE_SIGNED turns them on.
 *
 * SIGNED LINKS (2026-09-27). With REQUIRE_SIGNED, a visitor this script cannot
 * identify as the owner (isOwner_: always, under anonymous access) reaches
 * exactly two things:
 *   <VIEWER_URL>?id=<fileId>&s=<sig>   one file, when sig is
 *        base64url(HMAC-SHA256(signing key, "v1:" + fileId)), first 22
 *        characters, compared in constant time, and the file is an .html/.htm
 *        of type text/html (or octet-stream, as Drive types some pages), not
 *        trashed, under MAX_BYTES, OWNED by this account, outside the trees
 *        the machine writes (isMachineFolder_ on every parent) and not listed
 *        in the DRIVE_VIEWER_REVOKED_IDS script property
 *   <VIEWER_URL>?view=all&t=<owner token>  the picker (and the bare index with
 *        &t=), whose every link is a signed link. The token is
 *        "<expiry>.<hmac22(owner key, 'pk1:' + expiry)>", at most
 *        OWNER_TOKEN_MAX_S ahead, minted by `artifact-url --picker`: the owner
 *        key itself never goes into a URL, since a URL lands in browser
 *        history and in any tab listing an agent reads.
 * Every page is served inside a sandboxed frame without allow-same-origin
 * (sandboxed_), because every page this script serves shares one
 * googleusercontent origin and google.script.run: a page rendered bare could
 * call the script with its visitor's session. Only a self-saving page on a
 * deployment without REQUIRE_SIGNED (the work allocator) is served bare.
 * Everything else -- an unsigned or wrongly signed ?id=, any ?path= or ?name=,
 * the bare index, a Markdown file, any error -- is one neutral "Not found"
 * page that names no file and no folder. The owner reaches the picker and the
 * index through an owner token (?t=), not by being recognised: naming the
 * visitor needs Session and the userinfo.email scope, which the manifest does
 * not request, so isOwner_ is false on every deployment this script produces
 * (it fails closed; measured 2026-09-27). scripts/lib/viewer-sign.sh
 * is the shell half (html-sidecars, artifact-url); test/drive-viewer holds the
 * two to the same vectors.
 *   The keys are never in this file: DRIVE_VIEWER_SIGNING_KEY and
 * DRIVE_VIEWER_OWNER_KEY, 32 to 64 characters of [A-Za-z0-9_-].
 * `drive-viewer-keys generate` makes them once and stores them in
 * secrets.env.age, and drive-viewer-deploy renders them into a generated
 * Keys.gs in its local staging directory just before `clasp push` and
 * deletes it right after (scriptKey_): clasp cannot set script properties and
 * `clasp run` needs a GCP project of the owner's own, so pushing them as
 * source is the one way a deploy can deliver them without a paste. They then
 * sit in the project's source and in every version snapshot, so anyone the
 * project FILE is shared with, even view-only, can read them or copy the
 * project with them -- more than a script property allows: keep the project
 * unshared. renderFile_ refuses every Google-native file, this project
 * included, so no route of the viewer reads its own source. A key in the project's
 * SCRIPT PROPERTIES of the same name is the fallback (the old paste step,
 * `drive-viewer-keys copy`). No key, no file: a missing or malformed signing
 * key refuses every signed link, it never falls open.
 *   Relative assets are not served, and never were: a page reaches the
 * browser inside Google's sandbox frame on googleusercontent.com, so a
 * relative src resolves there, not in Drive. A signed link grants its one
 * file and nothing beside it, which is what makes the signature per file.
 *   Rotation: `drive-viewer-keys rotate` replaces the signing key; every link
 * signed with the old one stops working the moment `drive-viewer-deploy
 * --redeploy` deploys the new one, and the next html-sidecars run rewrites
 * every sidecar it recognises.
 *   google.script.run can call any top-level function whose name does not
 * end in "_", from any page this script serves (the Not found page included),
 * so every helper is private and the three public entry points -- doGet,
 * pickerRender, saveState -- gate themselves; pickerRender demands a valid
 * signature from everyone, the owner included (the security review of
 * 2026-09-27: an owner branch there let any page the owner opened read any
 * file). Per-file revocation: add the id to the DRIVE_VIEWER_REVOKED_IDS
 * script property (any separator); rotating the signing key revokes all.
 *
 * THE PICKER (?view=all, 2026-09-27). One URL for every page in the Drive, not
 * one link per file: a drop-down grouped by folder, newest first, with a search
 * box, that renders the chosen page beneath it. It is OWNER ONLY whatever the
 * deployment's access, because it lists file names from the whole Drive: the
 * listing and pickerRender() both refuse unless Session.getActiveUser() is the
 * account the script runs as (isOwner_). Under "anyone" access Google may not
 * tell a script who is visiting at all, and then the picker refuses the owner
 * too -- it fails closed, never open. The list comes from the Drive API
 * (Advanced Drive service v3, enabled in the manifest drive-viewer-deploy
 * writes): one query for the text/html files the account owns, one for the
 * application/octet-stream ones whose name ends .html (Drive typed 2 of the
 * personal account's 1,199 pages that way, measured 2026-09-27 in the DriveFS
 * metadata db), and one for the folders, so every page's folder path is
 * computed from one map instead of a getParents() call per file. The result is
 * cached per user for PICKER_TTL_SECONDS in chunks under CacheService's 100 KB
 * per key ceiling; "?view=all&refresh=1" rebuilds it. Folders the machine
 * writes -- backups, the Claude hive and transcripts, Messages Backup, inboxes,
 * app bundles, [99] Archive -- are hidden until the page's checkbox shows them
 * (MACHINE_NAMES, kept in step with scripts/html-sidecars.sh); the artifacts
 * folder and historical Plans pages are shown. Plans stopped being the Master
 * Plan in 2026-10-16; browsing old pages does not update them.
 *
 * FRAME LINKS (2026-11-17). Inside a sandboxed srcdoc frame the document's URL
 * is about:srcdoc, and Safari resolves a plain href="#section" against the
 * EMBEDDING page's URL, so clicking any in-page link (a sticky nav, a table of
 * contents) navigated the frame to a blank page: the owner's report that day,
 * reproduced with a local harness using the same sandbox attributes (after a
 * synthetic click the framed document was replaced; with preventDefault and
 * scrollIntoView it stayed at about:srcdoc and scrolled). A link to another
 * site without a target loads inside the frame, where most sites refuse to be
 * framed. So every page this script frames -- sandboxed_ and pickerRender,
 * through one definition (FRAME_LINK_SHIM, withFrameLinks_) -- gets a small
 * script appended after its last byte. A click on a link whose RAW href starts
 * with "#" is handled in place: the element by id, else by name, its <details>
 * ancestors opened, scrolled into view; "#" and an unmatched "#top" scroll to
 * the top; a fragment with no target does nothing. An absolute http(s) or
 * protocol-relative link with no target, or _self/_parent/_top, gets
 * target=_blank and rel noopener noreferrer, which allow-popups-to-escape-
 * sandbox already lets out. What it deliberately does NOT do: act on a click
 * the page already prevented or on any but the primary button; touch mailto:,
 * tel:, javascript:, data:, blob: or relative links (relative assets were
 * never served, above); set location.hash, so :target styles and history do
 * not follow a jump; reach parent, top, postMessage, storage, the network or
 * google.script; or add any capability to the sandbox. A page served bare
 * (the self-saving page on an unsigned deployment) is left untouched, and a
 * page that ends inside an unclosed comment, <script>, <textarea> or
 * <plaintext> swallows the script, which then does not run. Proved offline
 * against a fake DOM (test/drive-viewer/link-shim.mjs); Safari's own click in
 * the deployed viewer is not.
 *
 * Every request re-reads the file from Drive, so a link always serves the
 * file's CURRENT content — Drive keeps a file's id when a local tool rewrites
 * it in place (verified 2026-09-02 for the sprint allocator, a page the
 * flake no longer ships), and a ?path= link does not even depend on the id.
 *
 * WRITE-BACK (2026-09-02). Pages that carry their own editable state — the
 * sprint allocator — call google.script.run.saveState(fileId, json) on every
 * edit. The viewer stores that JSON as "<page>.state.current.json" beside the
 * page (created if missing; only editors of the page can write, others get a
 * "view-only" error the page shows as "edits stay in this browser") and
 * injects window.__DRIVE_FILE_ID so the page knows it is being served here.
 * A local agent can pick the JSON up through Drive for Desktop; the
 * flake's own (allocator-sync) was removed 2026-11-30. This needs the WRITE scope
 * on the deployment that serves such pages:
 *   "https://www.googleapis.com/auth/drive"
 * A deployment that only ever renders artifacts can stay on drive.readonly;
 * saveState then fails closed (the page keeps working, edits stay local).
 *
 * The index is the useful entry point: it walks the artifacts folder and lists
 * every .html/.md with a rendered-view link, so a published artifact is one
 * click from a shareable URL.
 *
 * @OnlyCurrentDoc is deliberately ABSENT: the script must read files it does
 * not own the container of. The narrowest scope that works is drive.readonly,
 * declared in appsscript.json (Project Settings > "Show appsscript.json"):
 *   "oauthScopes": [
 *     "https://www.googleapis.com/auth/drive.readonly",
 *     "https://www.googleapis.com/auth/script.external_request"
 *   ]
 * Read-only matters: a viewer that could write is a viewer that can be abused
 * into writing. It never needs more.
 */

/**
 * Folder the index walks. Matches SC_ARTIFACTS_DIR in
 * /etc/system-config/paths.env for THE ACCOUNT THIS COPY IS DEPLOYED TO.
 *
 * The two accounts do not share this path: the work account keeps
 * "[01] Work"/"[04] Artifacts & Reports", the personal one has held
 * "[01] Personal"/"[09] Artifacts & Reports" since 2026-09-20 (flake.nix
 * `claudeFolders`). scripts/drive-viewer-deploy.sh replaces this WHOLE
 * assignment with the deployed account's own, read from paths.env, so a
 * deployment can never walk a folder that account does not have. The value
 * below is only what an unsubstituted copy would use; the deploy script
 * matches the line by its "var ROOT_PATH = [" prefix, so editing the line's
 * shape means editing that substitution too.
 */
var ROOT_PATH = ['[01] Personal', '[09] Artifacts & Reports'];

/** Largest file rendered inline. Drive will happily hand back something huge. */
var MAX_BYTES = 10 * 1024 * 1024;

/**
 * Signed links only, for anyone this script cannot name as the owner (SIGNED
 * LINKS in the header). True here so an unsubstituted copy fails closed;
 * scripts/drive-viewer-deploy.sh rewrites the WHOLE line (matched by its
 * "var REQUIRE_SIGNED = " prefix) per account: true for the personal one,
 * false for the work one until that account has keys of its own.
 */
var REQUIRE_SIGNED = true;

var SIG_VERSION = 'v1';
var SIG_CHARS = 22;
var SIGNING_KEY_PROP = 'DRIVE_VIEWER_SIGNING_KEY';
var OWNER_KEY_PROP = 'DRIVE_VIEWER_OWNER_KEY';

/**
 * The owner's picker token lives at most this long. It is minted by
 * `artifact-url --picker` from the owner key, which itself never goes into a
 * URL: a URL lands in browser history, synced history and any tab listing an
 * agent reads (the security review of 2026-09-27).
 */
var OWNER_TOKEN_MAX_S = 7 * 86400;
var REVOKED_PROP = 'DRIVE_VIEWER_REVOKED_IDS';

function doGet(e) {
  var p = (e && e.parameter) || {};
  var owner = false;
  try {
    owner = isOwner_();
    var keyed = owner || ownerTokenOk_(p.t);
    var t = (!owner && keyed) ? String(p.t) : '';
    if (p.view === 'all') {
      if (keyed) return renderPicker_(p.refresh === '1', t);
      return REQUIRE_SIGNED ? notFound_() : ownerOnlyPage_();
    }
    if (!REQUIRE_SIGNED || owner) {
      // The routes as they were: the owner's own, or a deployment that has
      // not turned signing on (the work account's, for its teammates). Not
      // frameable: every page this script serves shares one origin, so a
      // framed ?path= would be readable by whatever page framed it.
      if (p.id)   return renderFile_(DriveApp.getFileById(p.id), false);
      if (p.path) return renderFile_(resolvePath_(p.path), false);
      if (p.name) return renderFile_(resolveName_(p.name), false);
      return renderIndex_(t);
    }
    // Signed links only. A request carrying anything else besides is refused
    // whole rather than half-served.
    if (p.id && p.s && !p.path && !p.name) {
      var f = signedFile_(p.id, p.s);
      if (f) return renderFile_(f, true);
      return notFound_();
    }
    if (keyed && !p.id && !p.path && !p.name) return renderIndex_(t);
    return notFound_();
  } catch (err) {
    // An error message names files and folders ("file not found: <path>"),
    // so only the owner, or a deployment without signing, sees one.
    if (REQUIRE_SIGNED && !owner) return notFound_();
    return HtmlService.createHtmlOutput(
      '<pre style="font:13px ui-monospace,Menlo,monospace;padding:24px;color:#b00">' +
      escapeHtml_(String(err && err.message ? err.message : err)) + '</pre>');
  }
}

/**
 * The one page an unsigned request gets: no file name, no folder, no hint of
 * what exists. HtmlService cannot set an HTTP status (every answer is a 200),
 * so "dv-nf" is the marker drive-viewer-deploy's probe looks for.
 */
function notFound_() {
  return HtmlService.createHtmlOutput(
    '<!doctype html><meta charset="utf-8"><title>Not found</title>' +
    '<div id="dv-nf" style="font:15px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;' +
    'max-width:560px;margin:12vh auto;padding:0 16px"><h1 style="font-size:20px">Not found</h1>' +
    '<p>There is nothing at this address.</p></div>')
    .setTitle('Not found');
}

/**
 * A key of the accepted shape, else ''. The copy drive-viewer-deploy rendered
 * into Keys.gs at push time (RENDERED_KEYS_, a global object with the key
 * names as properties) comes first, so a rotation delivered by a redeploy
 * always beats a stale script property; the property is the fallback, so a
 * key pasted by hand under the old steps keeps working. Keys.gs exists only
 * in the pushed project, never in the repo, and is absent from a push with
 * signing off -- hence typeof, not a declaration here, which would also make
 * the answer depend on the order Apps Script loads the two files in. A key
 * is only ever an HMAC input: no route puts one into a response.
 */
function scriptKey_(name) {
  var ok = /^[A-Za-z0-9_-]{32,64}$/, v = '';
  try {
    if (typeof RENDERED_KEYS_ === 'object' && RENDERED_KEYS_ !== null &&
        Object.prototype.hasOwnProperty.call(RENDERED_KEYS_, name)) {
      v = String(RENDERED_KEYS_[name] || '');
      if (ok.test(v)) return v;
    }
  } catch (e) { v = ''; }
  try { v = String(PropertiesService.getScriptProperties().getProperty(name) || ''); } catch (e) { v = ''; }
  return ok.test(v) ? v : '';
}

/** Equal strings, in time that depends on the length only. */
function safeEqual_(a, b) {
  a = String(a); b = String(b);
  if (a.length !== b.length) return false;
  var d = 0;
  for (var i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

/** base64url(HMAC-SHA256(key, message)), first SIG_CHARS characters. */
function hmac22_(key, message) {
  var bytes = Utilities.computeHmacSha256Signature(message, key);
  return Utilities.base64EncodeWebSafe(bytes).slice(0, SIG_CHARS);
}

/** The signature of one file id: see SIGNED LINKS. */
function signId_(key, id) { return hmac22_(key, SIG_VERSION + ':' + id); }

function validId_(id) { return /^[A-Za-z0-9_-]{10,200}$/.test(String(id)); }

/** The signature for a picker row or an index link, or '' without a key. */
function sigFor_(key, id) { return key && validId_(id) ? signId_(key, id) : ''; }

/**
 * ?t= is an owner token, "<expiry, epoch seconds>.<hmac22(owner key,
 * "pk1:" + expiry)>": not expired, and not good for more than
 * OWNER_TOKEN_MAX_S from now whatever expiry it claims.
 */
function ownerTokenOk_(t) {
  var m = /^(\d{10})\.([A-Za-z0-9_-]{22})$/.exec(typeof t === 'string' ? t : '');
  if (!m) return false;
  var exp = Number(m[1]), now = Math.floor(Date.now() / 1000);
  if (!(exp > now) || exp > now + OWNER_TOKEN_MAX_S) return false;
  var key = scriptKey_(OWNER_KEY_PROP);
  return !!key && safeEqual_(hmac22_(key, 'pk1:' + m[1]), m[2]);
}

/** Ids the owner has withdrawn one at a time (a script property, any separator). */
function revoked_(id) {
  var v = '';
  try { v = String(PropertiesService.getScriptProperties().getProperty(REVOKED_PROP) || ''); } catch (e) { v = ''; }
  return v.split(/[^A-Za-z0-9_-]+/).indexOf(String(id)) >= 0;
}

/**
 * The file a signed link names, when every check passes; null otherwise, so
 * a caller cannot tell a wrong signature from a missing file.
 */
function signedFile_(id, s) {
  if (!validId_(id) || !/^[A-Za-z0-9_-]{22}$/.test(String(s))) return null;
  var key = scriptKey_(SIGNING_KEY_PROP);
  if (!key || !safeEqual_(signId_(key, String(id)), String(s))) return null;
  if (revoked_(id)) return null;
  var f;
  try { f = DriveApp.getFileById(String(id)); } catch (e) { return null; }
  return servableHtml_(f) ? f : null;
}

/**
 * What a signed link may serve: a page the ACCOUNT OWNS, outside the trees the
 * machine writes, not whatever the id names. The signer takes the id from a
 * copyable xattr (a Finder duplicate of a Messages Backup page carries the
 * original's id until Drive re-stamps it), and a folder shared TO this account
 * looks like any other on disk, so both are checked here, where the signer's
 * view cannot be fooled.
 */
function servableHtml_(f) {
  if (!f) return false;
  try {
    if (f.isTrashed()) return false;
    var name = String(f.getName());
    if (!/\.html?$/i.test(name) || /^\./.test(name)) return false;
    var mime = String(f.getMimeType());
    if (mime !== 'text/html' && mime !== 'application/octet-stream') return false;
    if (f.getSize() > MAX_BYTES) return false;
    var o = f.getOwner();
    var me = accountEmail_();
    if (!o || !me || String(o.getEmail() || '').toLowerCase() !== me) return false;
    return !inMachineTree_(f);
  } catch (e) {
    return false;
  }
}

/**
 * The account's own address, read as the owner of its My Drive root. Not
 * Session.getEffectiveUser(): that call needs the userinfo.email scope, which
 * the manifest does not ask for, so it threw inside servableHtml_'s try and
 * every ownership check failed closed -- measured 2026-09-27 on the first
 * signed deploy, where the index and an unsigned link answered Not found as
 * they should and so did every correctly signed link. The root folder's owner
 * is readable with the Drive scope the viewer already holds; '' when it is
 * not, which refuses.
 */
function accountEmail_() {
  try {
    var o = DriveApp.getRootFolder().getOwner();
    return String((o && o.getEmail()) || '').toLowerCase();
  } catch (e) {
    return '';
  }
}

/** Is any folder above f one the machine writes? Unknown or too deep: yes. */
function inMachineTree_(f) {
  var cur = f;
  for (var guard = 0; guard < 64; guard++) {
    var ps = cur.getParents();
    if (!ps.hasNext()) return false;
    cur = ps.next();
    if (isMachineFolder_(String(cur.getName()))) return true;
  }
  return true;
}

/**
 * The page inside a sandboxed frame WITHOUT allow-same-origin, as the picker
 * renders it: every page this script serves shares one googleusercontent
 * origin and google.script.run, so a page rendered directly could call the
 * script with the visitor's session and read other routes' pages. Only a
 * self-saving page (BAKED_STATE) on a deployment without REQUIRE_SIGNED -- the
 * work allocator's write-back -- is served bare.
 */
function sandboxed_(name, text) {
  var data = JSON.stringify(withFrameLinks_(text))
    .replace(/</g, '\\u003c').replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029');
  return '<!doctype html><html><head><meta charset="utf-8"><meta name="referrer" content="no-referrer">' +
    '<title>' + escapeHtml_(name) + '</title>' +
    '<style>html,body{margin:0;height:100%;overflow:hidden;background:#fff}' +
    'iframe{border:0;width:100%;height:100vh;display:block}</style></head><body>' +
    '<iframe id="dv-page" title="' + escapeHtml_(name).replace(/"/g, '&quot;') + '" ' +
    'sandbox="allow-scripts allow-forms allow-popups allow-popups-to-escape-sandbox allow-modals allow-downloads"></iframe>' +
    '<script>document.getElementById("dv-page").srcdoc = ' + data + ';</script></body></html>';
}

/**
 * Links inside the sandboxed frame (FRAME LINKS in the header). Appended after
 * the page's last byte, never wrapped around it, so the page parses exactly as
 * before up to there; after </html> the parser still runs it, in the body. It
 * reads the RAW href, because the resolved one is already the embedder's URL,
 * trimmed of the surrounding whitespace a browser ignores when it resolves.
 * Nothing in it reaches beyond the framed document: no parent, top,
 * postMessage, storage, network or google.script.
 */
var FRAME_LINK_SHIM = [
  '<script data-dv="frame-links">',
  '(function () {',
  '  var d = document;',
  '  if (d.__dvFrameLinks) return;',
  '  d.__dvFrameLinks = true;',
  '  function jump(frag) {',
  '    if (frag === "") { window.scrollTo(0, 0); return; }',
  '    var id = frag;',
  '    try { id = decodeURIComponent(frag); } catch (err) { id = frag; }',
  '    var el = d.getElementById(id) || d.getElementsByName(id)[0];',
  '    if (!el) { if (id.toLowerCase() === "top") window.scrollTo(0, 0); return; }',
  '    for (var n = el; n; n = n.parentNode) if (n.nodeName === "DETAILS") n.open = true;',
  '    el.scrollIntoView();',
  '  }',
  '  d.addEventListener("click", function (e) {',
  '    if (e.defaultPrevented || e.button !== 0) return;',
  '    var n = e.target;',
  '    if (n && n.nodeType === 3) n = n.parentNode;',
  '    var a = n && n.closest ? n.closest("a[href]") : null;',
  '    if (!a) return;',
  '    var raw = (a.getAttribute("href") || "").replace(/^\\s+|\\s+$/g, "");',
  '    if (raw.charAt(0) === "#") { e.preventDefault(); jump(raw.slice(1)); return; }',
  '    if (!/^(https?:)?\\/\\//i.test(raw)) return;',
  '    var t = (a.getAttribute("target") || "").toLowerCase();',
  '    if (t && t !== "_self" && t !== "_parent" && t !== "_top") return;',
  '    a.setAttribute("target", "_blank");',
  '    var rel = a.getAttribute("rel") || "", has = " " + rel.toLowerCase().split(/\\s+/).join(" ") + " ";',
  '    if (has.indexOf(" noopener ") < 0) rel += " noopener";',
  '    if (has.indexOf(" noreferrer ") < 0) rel += " noreferrer";',
  '    a.setAttribute("rel", rel.replace(/^\\s+/, ""));',
  '  }, false);',
  '})();',
  '</script>'
].join('\n');

/** A page as every sandboxed frame gets it: its own text, then the link shim. */
function withFrameLinks_(text) { return String(text) + FRAME_LINK_SHIM; }

/** Serve a Drive file as HTML. Markdown is shown as preformatted text. */
function renderFile_(file, frameable) {
  if (!file) throw new Error('file not found');
  // A Google-native file -- a Doc, a Sheet, an Apps Script project such as
  // this one, whose source carries the keys drive-viewer-deploy renders -- is
  // never a page, and what getBlob() converts it to is Google's choice, not
  // this script's (unverified for a script project). Refused on every route,
  // the owner's and an unsigned deployment's included (the security review
  // of the push-time keys).
  if (/^application\/vnd\.google-apps\./.test(String(file.getMimeType ? file.getMimeType() : ''))) {
    throw new Error('file not found');
  }
  if (file.getSize() > MAX_BYTES) {
    throw new Error('file is larger than ' + (MAX_BYTES / 1048576) + ' MB — open it in Drive instead');
  }
  var name = file.getName();
  var text = file.getBlob().getDataAsString();
  if (!/\.html?$/i.test(name)) text = preformatted_(name, text);
  var selfSaving = /\.html?$/i.test(name) && text.indexOf('BAKED_STATE') >= 0;
  if (selfSaving && !REQUIRE_SIGNED) {
    // Tell a self-saving page which Drive file it is (see WRITE-BACK above);
    // it needs google.script.run, so it is served bare.
    text = '<script>window.__DRIVE_FILE_ID=' + JSON.stringify(file.getId()) + ';</script>\n' + text;
  } else {
    text = sandboxed_(name, text);
  }
  var out = HtmlService.createHtmlOutput(text).setTitle(name);
  // ALLOWALL only for a signed link, so the page also works embedded (a Doc,
  // a Site, a chat preview): it grants that page to anyone anyway. The
  // owner's routes keep the default, so no page can frame them.
  return frameable ? out.setXFrameOptionsMode(HtmlService.XFrameOptionsMode.ALLOWALL) : out;
}

/**
 * Walk ROOT_PATH and list every artifact with a link that renders it. k is
 * the owner token the visitor came with ('' for an owner Google named), carried
 * into the picker link; every page link is signed when a signing key is set,
 * so it works for whoever it is passed on to. A Markdown artifact keeps a
 * plain ?id= link, which only the owner's own session can open under
 * REQUIRE_SIGNED.
 */
function renderIndex_(t) {
  var root = folderAtPath_(ROOT_PATH);
  var base = ScriptApp.getService().getUrl();
  var key = scriptKey_(SIGNING_KEY_PROP);
  var rows = [];
  collect_(root, '', rows, 0);
  rows.sort(function (a, b) { return b.date - a.date; });

  var html = [
    '<!doctype html><meta charset="utf-8"><title>Artifacts</title>',
    '<meta name="viewport" content="width=device-width,initial-scale=1">',
    '<style>',
    ':root{color-scheme:light dark}',
    'body{font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;',
    'margin:0;padding:40px 24px;max-width:820px;margin:auto}',
    'h1{font-size:22px;margin:0 0 4px}p.sub{opacity:.6;margin:0 0 28px;font-size:13px}',
    'a{color:#0a84ff;text-decoration:none}a:hover{text-decoration:underline}',
    'li{margin:0 0 10px;list-style:none}',
    '.p{opacity:.55;font-size:12px;display:block}',
    'ul{padding:0}',
    '</style>',
    '<h1>Published artifacts</h1>',
    '<p class="sub">' + rows.length + ' file' + (rows.length === 1 ? '' : 's') +
      ' in ' + escapeHtml_(ROOT_PATH.join(' / ')) +
      ' · <a href="' + base + '?view=all' + (t ? '&amp;t=' + encodeURIComponent(t) : '') +
      '" target="_top" rel="noreferrer">every page in this Drive</a></p><ul>'
  ];
  rows.forEach(function (r) {
    var s = /\.html?$/i.test(r.name) ? sigFor_(key, r.id) : '';
    html.push('<li><a href="' + base + '?id=' + encodeURIComponent(r.id) + (s ? '&amp;s=' + s : '') +
      '" target="_blank" rel="noopener noreferrer">' +
      escapeHtml_(r.name) + '</a><span class="p">' + escapeHtml_(r.rel) + ' · ' +
      r.date.toISOString().slice(0, 10) + '</span></li>');
  });
  html.push('</ul>');
  return HtmlService.createHtmlOutput(html.join(''))
    .setTitle('Published artifacts')
    .setXFrameOptionsMode(HtmlService.XFrameOptionsMode.ALLOWALL);
}

/** Recurse a folder tree, capped so a stray deep tree cannot hang the request. */
function collect_(folder, rel, out, depth) {
  if (depth > 4) return;
  var files = folder.getFiles();
  while (files.hasNext()) {
    var f = files.next();
    if (!/\.(html?|md)$/i.test(f.getName())) continue;
    out.push({ id: f.getId(), name: f.getName(), rel: rel || '.', date: f.getLastUpdated() });
  }
  var subs = folder.getFolders();
  while (subs.hasNext()) {
    var s = subs.next();
    collect_(s, rel ? rel + '/' + s.getName() : s.getName(), out, depth + 1);
  }
}

function folderAtPath_(parts) {
  var cur = DriveApp.getRootFolder();
  for (var i = 0; i < parts.length; i++) {
    var it = cur.getFoldersByName(parts[i]);
    if (!it.hasNext()) throw new Error('folder not found: ' + parts.slice(0, i + 1).join('/'));
    cur = it.next();
  }
  return cur;
}

/** "project/file.html" resolved beneath ROOT_PATH; "/[01] Personal/.../file.html" from My Drive root. */
function resolvePath_(path) {
  var abs = /^\//.test(String(path));
  var parts = String(path).split('/').filter(String);
  if (!parts.length) throw new Error('empty path');
  var fileName = parts.pop();
  var cur = folderAtPath_(abs ? parts : ROOT_PATH.concat(parts));
  var it = cur.getFilesByName(fileName);
  if (!it.hasNext()) throw new Error('file not found: ' + path);
  return it.next();
}

/** A bare file name searched anywhere in My Drive (first match, newest first). */
function resolveName_(name) {
  var it = DriveApp.getFilesByName(String(name));
  var best = null;
  while (it.hasNext()) {
    var f = it.next();
    if (f.isTrashed()) continue;
    if (!best || f.getLastUpdated() > best.getLastUpdated()) best = f;
  }
  if (!best) throw new Error('file not found: ' + name);
  return best;
}

/**
 * Write-back for self-saving pages (called from the page via google.script.run).
 * Stores the JSON beside the page as "<page basename>.state.current.json".
 * Fails with a "view-only" message when the caller cannot edit the page, so
 * the page can tell the user their edits stay in their browser.
 */
function saveState(fileId, json) {
  // Under REQUIRE_SIGNED nobody but a named owner writes, and nobody else
  // learns from the error whether an id exists.
  if (REQUIRE_SIGNED && !isOwner_()) throw new Error('view-only: you cannot edit this page, so edits stay in this browser');
  var page = DriveApp.getFileById(fileId);
  var me = Session.getEffectiveUser();
  var editable = false;
  try {
    var access = page.getAccess(Session.getActiveUser());
    editable = page.getOwner().getEmail() === Session.getActiveUser().getEmail() ||
               access === DriveApp.Permission.EDIT || access === DriveApp.Permission.OWNER;
  } catch (e) { editable = false; }
  if (!editable) throw new Error('view-only: you cannot edit this page, so edits stay in this browser');
  if (String(json).length > MAX_BYTES) throw new Error('state too large');
  JSON.parse(json); // must be JSON before it replaces anything
  var name = page.getName().replace(/\.html?$/i, '') + '.state.current.json';
  var parents = page.getParents();
  var folder = parents.hasNext() ? parents.next() : DriveApp.getRootFolder();
  var it = folder.getFilesByName(name);
  if (it.hasNext()) {
    it.next().setContent(json);
  } else {
    folder.createFile(name, json, 'application/json');
  }
  return { ok: true, savedAt: new Date().toISOString(), by: me.getEmail() };
}

/** A non-HTML file (Markdown, text) as a readable page. */
function preformatted_(name, text) {
  return '<!doctype html><meta charset="utf-8"><title>' + escapeHtml_(name) + '</title>' +
         '<pre style="font:13px/1.55 ui-monospace,Menlo,monospace;white-space:pre-wrap;' +
         'padding:32px;max-width:900px;margin:auto">' + escapeHtml_(text) + '</pre>';
}

// ── The picker (?view=all) -- see THE PICKER in the header ──────────────────

/** How long a built listing is served from the cache before Drive is asked again. */
var PICKER_TTL_SECONDS = 900;
/**
 * Characters per cache entry. CacheService holds at most 100 KB per key; 30,000
 * characters stay under that even if every one were a three-byte UTF-8 one.
 */
var PICKER_CHUNK_CHARS = 30000;
var PICKER_CACHE_KEY = 'picker:v1';
/** The DriveApp fallback's time budget, well inside a web request's patience. */
var PICKER_FALLBACK_BUDGET_MS = 20000;

/**
 * Folder names the machine writes, hidden in the picker until its checkbox is
 * ticked; each pattern matches one path component. Keep in step with
 * MACHINE_NAMES in scripts/html-sidecars.sh, which never writes a sidecar
 * inside these (test/drive-viewer/sidecars.sh holds both to the same
 * verdicts). The artifacts folder and historical Plans tree are NOT here:
 * the picker can show their pages. html-sidecars leaves artifact sidecars to
 * their writers and leaves all historical Plans files untouched.
 */
var MACHINE_NAMES = [
  /^\./,
  /^\[90\] System$/, /^\[99\] Archive$/, /\] Backups$/,
  /Claude Hive$/, /\] Claude Conversations$/,
  /^Messages Backup$/, /^icloud-photos$/, /^avd-photos-cache$/,
  /^Downloads$/, /^Downloads\.local$/, /^Desktop$/,
  /^Google Meet$/, /^Meet Recordings$/, /^Zoom$/, /^Adobe$/, /^Colab Notebooks$/,
  /^Google AI Studio$/, /^Shared drives$/,
  /\.app$/, /\.framework$/, /\.bundle$/, /^Payload$/, /^env$/, /^venv$/,
  /^node_modules$/, /^__MACOSX$/, /^__pycache__$/
];

function isMachineFolder_(name) {
  for (var i = 0; i < MACHINE_NAMES.length; i++) if (MACHINE_NAMES[i].test(name)) return true;
  return false;
}

/** A folder path ("a/b/c", "" for the My Drive root) holding a machine-written folder. */
function isMachinePath_(folderPath) {
  var parts = String(folderPath).split('/');
  for (var i = 0; i < parts.length; i++) if (parts[i] && isMachineFolder_(parts[i])) return true;
  return false;
}

/**
 * Is the visitor the account the script runs as? With "execute as me" the
 * EFFECTIVE user is always the deploying owner; the ACTIVE user is the visitor
 * when Google will say, and "" when it will not (an anonymous visitor, another
 * consumer account, and possibly the owner under "anyone" access). Blank never
 * passes: the picker fails closed.
 */
function isOwner_() {
  var active = '', effective = '';
  try { active = String(Session.getActiveUser().getEmail() || ''); } catch (e) { active = ''; }
  try { effective = String(Session.getEffectiveUser().getEmail() || ''); } catch (e) { effective = ''; }
  return active !== '' && active.toLowerCase() === effective.toLowerCase();
}

function ownerOnlyPage_() {
  return HtmlService.createHtmlOutput(
    '<!doctype html><meta charset="utf-8"><title>Owner only</title>' +
    '<div style="font:15px/1.5 -apple-system,BlinkMacSystemFont,sans-serif;max-width:560px;' +
    'margin:12vh auto;padding:0 16px"><h1 style="font-size:20px">Owner only</h1>' +
    '<p>This page lists every HTML file in the Drive it belongs to, so only the account ' +
    'that deployed it can open it.</p><p style="opacity:.7;font-size:13px">If that is you, ' +
    'sign in to Google as that account in this browser, or open the link ' +
    '<code>artifact-url --picker</code> prints, which carries the owner key. A shared ' +
    'viewer keeps this page closed to everyone else by design.</p></div>')
    .setTitle('Owner only');
}

/**
 * ?view=all: the drop-down of every page, the list embedded in the page. The
 * caller has already checked the visitor (doGet). t is the owner token the
 * visitor came with ('' for an owner Google named): the page needs it again
 * for its own "list again" link. Every row carries its signature, computed
 * here and never cached, so a rotated key needs no cache flush.
 */
function renderPicker_(refresh, t) {
  var idx = pickerIndex_(refresh);
  var key = scriptKey_(SIGNING_KEY_PROP);
  var view = {};
  for (var p in idx) if (Object.prototype.hasOwnProperty.call(idx, p)) view[p] = idx[p];
  view.files = idx.files.map(function (r) {
    return r.slice(0, 6).concat([/\.html?$/i.test(String(r[1])) ? sigFor_(key, r[0]) : '']);
  });
  var data = JSON.stringify({ base: ScriptApp.getService().getUrl(), t: t || '', index: view })
    .replace(/</g, '\\u003c').replace(/\u2028/g, '\\u2028').replace(/\u2029/g, '\\u2029');
  // A replacer FUNCTION: a replacement string would expand "$&" and "$1" in a
  // file name into pieces of the page.
  var html = PICKER_PAGE.join('\n').replace('/*__DATA__*/null', function () { return data; });
  // No ALLOWALL here, unlike renderFile_: this page lists the whole Drive, and
  // the default X-Frame-Options keeps other sites from framing it.
  return HtmlService.createHtmlOutput(html)
    .setTitle('All pages')
    .addMetaTag('viewport', 'width=device-width, initial-scale=1');
}

/**
 * Called by the picker page through google.script.run: one page's HTML. ANY
 * page this script serves can make that call, the Not found page included,
 * so it takes the row's signature and grants exactly what the ?id=&s= route
 * grants, to everyone, the owner included: an owner branch here let any page
 * the owner opened read any file in the Drive with the owner's session (the
 * security review of 2026-09-27). The picker lists only .html, and signs
 * every row.
 */
function pickerRender(id, s) {
  var file = s ? signedFile_(id, s) : null;
  if (!file) throw new Error('not found');
  if (file.getSize() > MAX_BYTES) {
    throw new Error('file is larger than ' + (MAX_BYTES / 1048576) + ' MB — open it in Drive instead');
  }
  var name = file.getName();
  var text = file.getBlob().getDataAsString();
  if (!/\.html?$/i.test(name)) text = preformatted_(name, text);
  // The picker puts this into its own sandboxed srcdoc frame, so it gets the
  // link shim here, once, and the client adds nothing.
  return { id: file.getId(), name: name, html: withFrameLinks_(text) };
}

function pickerIndex_(refresh) {
  // The SCRIPT cache: a visitor who came with the owner key is anonymous to
  // Google (a user cache has no user to key on), and the listing is the
  // owner's Drive whoever asks. Only the two gated routes above ever read it.
  var cache = null;
  try { cache = CacheService.getScriptCache(); } catch (e) { cache = null; }
  if (!refresh) {
    var hit = pickerCacheGet_(cache);
    if (hit) return hit;
  }
  var idx = buildPickerIndex_();
  pickerCachePut_(cache, idx);
  return idx;
}

/**
 * Every .html the account owns in My Drive: { folders: [path], files: [[id,
 * name, folder index, modified ms, bytes, machine 0|1]] }, newest first.
 */
function buildPickerIndex_() {
  var started = Date.now();
  var folders = {};   // folder id -> { name, parent }
  var pages = [];
  var rootId, via = '', partial = false;
  if (typeof Drive !== 'undefined' && Drive && Drive.Files && typeof Drive.Files.list === 'function') {
    // Declared is not the same as working: the service can be in the
    // manifest while the Drive API is off for the project, and then every
    // call throws. Any failure falls through to DriveApp below rather than
    // turning the whole page into an error.
    try {
      rootId = Drive.Files.get('root', { fields: 'id' }).id;
      var complete = listAll_("mimeType = 'application/vnd.google-apps.folder' and trashed = false and 'me' in owners",
        'id,name,parents', function (f) {
          folders[f.id] = { name: f.name, parent: (f.parents && f.parents[0]) || null };
        });
      complete = listAll_("trashed = false and 'me' in owners and " +
               "(mimeType = 'text/html' or mimeType = 'application/octet-stream')",
        'id,name,parents,modifiedTime,size', function (f) {
          if (!/\.html?$/i.test(String(f.name || ''))) return;
          pages.push({ id: f.id, name: f.name, parent: (f.parents && f.parents[0]) || null,
                       t: Date.parse(f.modifiedTime) || 0, size: Number(f.size) || 0 });
        }) && complete;
      partial = !complete;
      via = 'drive-api';
    } catch (e) {
      folders = {}; pages = []; partial = false;
    }
  }
  if (!via) {
    // The Advanced Drive service is off or failing (a deployment older than
    // this manifest, or the API disabled): DriveApp, walking each new
    // folder's parents once, under a time budget, and saying so on the page
    // when the budget ran out.
    via = 'driveapp';
    rootId = DriveApp.getRootFolder().getId();
    var it = DriveApp.searchFiles("mimeType = 'text/html' and trashed = false and 'me' in owners");
    while (it.hasNext()) {
      if (Date.now() - started > PICKER_FALLBACK_BUDGET_MS) { partial = true; break; }
      var f = it.next();
      var ps = f.getParents();
      var parent = ps.hasNext() ? ps.next() : null;
      if (parent) rememberFolderChain_(parent, folders, rootId);
      pages.push({ id: f.getId(), name: f.getName(), parent: parent ? parent.getId() : null,
                   t: f.getLastUpdated().getTime(), size: f.getSize() });
    }
  }

  var pathOf = {};
  function folderPath(id, depth) {
    if (!id || id === rootId) return '';
    if (Object.prototype.hasOwnProperty.call(pathOf, id)) return pathOf[id];
    var f = folders[id];
    var p;
    if (!f || depth > 64) {
      p = '(outside My Drive)';
    } else {
      var up = folderPath(f.parent, depth + 1);
      p = up ? up + '/' + f.name : f.name;
    }
    pathOf[id] = p;
    return p;
  }

  var index = {}, list = [], rows = [];
  pages.forEach(function (p) {
    var path = folderPath(p.parent, 0);
    if (!Object.prototype.hasOwnProperty.call(index, path)) { index[path] = list.length; list.push(path); }
    var machine = isMachinePath_(path) || /^\./.test(p.name);
    rows.push([p.id, p.name, index[path], p.t, p.size, machine ? 1 : 0]);
  });
  rows.sort(function (a, b) { return b[3] - a[3]; });
  return { v: 1, at: Date.now(), via: via, partial: partial, ms: Date.now() - started,
           folders: list, files: rows };
}

function rememberFolderChain_(folder, folders, rootId) {
  var cur = folder, guard = 0;
  while (cur && guard++ < 64) {
    var id = cur.getId();
    if (id === rootId || folders[id]) return;
    var ps = cur.getParents();
    var parent = ps.hasNext() ? ps.next() : null;
    folders[id] = { name: cur.getName(), parent: parent ? parent.getId() : null };
    cur = parent;
  }
}

/**
 * Every page of a Drive API v3 files.list query; false when it stopped at the
 * 200-page (200,000 item) cap with results still waiting, so the page can
 * say the list is partial instead of silently short.
 */
function listAll_(q, fields, each) {
  var token = null, n = 0;
  do {
    var args = { q: q, fields: 'nextPageToken, files(' + fields + ')', pageSize: 1000, spaces: 'drive' };
    if (token) args.pageToken = token;
    var res = Drive.Files.list(args);
    var got = (res && res.files) || [];
    for (var i = 0; i < got.length; i++) each(got[i]);
    token = res && res.nextPageToken;
    n++;
  } while (token && n < 200);
  return !token;
}

function pickerCachePut_(cache, idx) {
  try {
    var s = JSON.stringify(idx);
    // About 1.2 M characters: served uncached rather than crowding the
    // cache's 1,000-entry ceiling.
    if (!s.length || s.length > 40 * PICKER_CHUNK_CHARS) return;
    // Cut at a chunk boundary, stepping back one character when the cut
    // would split a UTF-16 surrogate pair (an emoji in a file name): half a
    // pair is not valid text and may not survive the cache's own encoding.
    var m = {}, at = 0, i = 0;
    while (at < s.length) {
      var end = Math.min(at + PICKER_CHUNK_CHARS, s.length);
      var c = s.charCodeAt(end - 1);
      if (end < s.length && c >= 0xD800 && c <= 0xDBFF) end--;
      m[PICKER_CACHE_KEY + ':' + i] = s.substring(at, end);
      at = end; i++;
    }
    m[PICKER_CACHE_KEY + ':n'] = String(i);
    cache.putAll(m, PICKER_TTL_SECONDS);
  } catch (e) {
    // A cache that refuses makes a slower page, never a broken one.
  }
}

function pickerCacheGet_(cache) {
  try {
    var n = Number(cache.get(PICKER_CACHE_KEY + ':n'));
    if (!(n > 0)) return null;
    var keys = [];
    for (var i = 0; i < n; i++) keys.push(PICKER_CACHE_KEY + ':' + i);
    var got = cache.getAll(keys), parts = [];
    for (var j = 0; j < n; j++) {
      if (typeof got[keys[j]] !== 'string') return null;
      parts.push(got[keys[j]]);
    }
    return JSON.parse(parts.join(''));
  } catch (e) {
    return null;
  }
}

/**
 * The picker page. The data arrives as one JSON literal replacing the
 * DATA placeholder; every name reaches the DOM through textContent, never
 * innerHTML. The chosen page renders in a sandboxed srcdoc frame WITHOUT
 * allow-same-origin, so its scripts cannot reach this page or
 * google.script.run; "open full page" is the plain ?id= route, for pages that
 * need the viewer itself (the allocator's write-back).
 */
var PICKER_PAGE = [
  '<!doctype html><html><head><meta charset="utf-8"><meta name="referrer" content="no-referrer"><title>All pages</title><style>',
  ':root{color-scheme:light dark;--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#d2d2d7;--acc:#0a66d8;--panel:#f5f5f7}',
  '@media (prefers-color-scheme:dark){:root{--bg:#1c1c1e;--fg:#f5f5f7;--mut:#a1a1a6;--line:#3a3a3c;--acc:#4da3ff;--panel:#2c2c2e}}',
  '*{box-sizing:border-box}',
  'html,body{margin:0;height:100%;background:var(--bg);color:var(--fg);font:14px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}',
  'body{display:flex;flex-direction:column;height:100vh}',
  'header{padding:12px 16px;border-bottom:1px solid var(--line);background:var(--panel);display:flex;flex-direction:column;gap:8px}',
  '.top{display:flex;flex-wrap:wrap;gap:4px 12px;align-items:baseline}',
  'h1{font-size:15px;margin:0;font-weight:600}',
  '.meta{color:var(--mut);font-size:12px}',
  '.row{display:flex;gap:8px;flex-wrap:wrap;align-items:center}',
  'input[type=search],select{min-width:0;padding:7px 10px;border:1px solid var(--line);border-radius:8px;background:var(--bg);color:var(--fg);font:inherit}',
  'input[type=search]{flex:1 1 200px}select{flex:3 1 300px;max-width:100%}',
  'label{color:var(--mut);font-size:12px;display:flex;gap:6px;align-items:center}',
  'a{color:var(--acc)}',
  'main{flex:1;min-height:0;position:relative}',
  'iframe{border:0;width:100%;height:100%;background:#fff;display:none}',
  '.empty{padding:48px 16px;color:var(--mut);text-align:center}',
  '</style></head><body>',
  '<header><div class="top"><h1>All pages</h1><span class="meta" id="meta"></span></div>',
  '<div class="row"><input type="search" id="q" placeholder="Filter by name or folder" aria-label="Filter pages">',
  '<select id="pick" aria-label="Page to render"></select></div>',
  '<div class="row"><label><input type="checkbox" id="machine"> include machine-written and archived folders</label>',
  '<span class="meta" id="open"></span></div></header>',
  '<main><div class="empty" id="empty">Choose a page above.</div>',
  '<iframe id="view" title="The chosen page" sandbox="allow-scripts allow-forms allow-popups allow-popups-to-escape-sandbox allow-modals"></iframe></main>',
  '<script>',
  'var DATA = /*__DATA__*/null;',
  '(function () {',
  '  var idx = DATA.index, base = DATA.base, kq = DATA.t ? "&t=" + encodeURIComponent(DATA.t) : "", sigOf = {};',
  '  var $ = function (id) { return document.getElementById(id); };',
  '  var q = $("q"), pick = $("pick"), machine = $("machine"), view = $("view"), empty = $("empty"), open = $("open"), meta = $("meta");',
  '  function day(t) { var d = new Date(t); return isNaN(d.getTime()) ? "" : d.toISOString().slice(0, 10); }',
  '  function folderOf(i) { return idx.folders[i] || "My Drive"; }',
  '  var hidden = idx.files.filter(function (r) { return r[5]; }).length;',
  '  meta.textContent = idx.files.length + " pages (" + hidden + " in machine folders) · listed " +',
  '    new Date(idx.at).toLocaleString() + (idx.partial ? " · PARTIAL: the list stopped at its time budget" : "") + " · ";',
  '  var again = document.createElement("a"); again.href = base + "?view=all&refresh=1" + kq; again.rel = "noreferrer"; again.target = "_top";',
  '  again.textContent = "list again"; meta.appendChild(again);',
  '  function build() {',
  '    var needle = q.value.trim().toLowerCase(), all = machine.checked, groups = {}, order = [], n = 0;',
  '    idx.files.forEach(function (r) {',
  '      if (r[5] && !all) return;',
  '      var folder = folderOf(r[2]);',
  '      if (needle && (r[1] + " " + folder).toLowerCase().indexOf(needle) < 0) return;',
  '      if (!Object.prototype.hasOwnProperty.call(groups, folder)) { groups[folder] = []; order.push(folder); }',
  '      groups[folder].push(r); n++;',
  '    });',
  '    var keep = pick.value;',
  '    while (pick.firstChild) pick.removeChild(pick.firstChild);',
  '    var first = document.createElement("option"); first.value = "";',
  '    first.textContent = n ? "Choose one of " + n + " pages in " + order.length + " folders" : "No page matches";',
  '    pick.appendChild(first);',
  '    order.forEach(function (folder) {',
  '      var g = document.createElement("optgroup"); g.label = folder;',
  '      groups[folder].forEach(function (r) {',
  '        var o = document.createElement("option"); o.value = r[0]; sigOf[r[0]] = r[6] || "";',
  '        o.textContent = r[1] + "  (" + day(r[3]) + ")"; g.appendChild(o);',
  '      });',
  '      pick.appendChild(g);',
  '    });',
  '    pick.value = keep;',
  '    if (pick.value !== keep) pick.value = "";',
  '  }',
  '  function say(text) { view.style.display = "none"; empty.style.display = "block"; empty.textContent = text; }',
  '  function show(id) {',
  '    while (open.firstChild) open.removeChild(open.firstChild);',
  '    if (!id) { say("Choose a page above."); return; }',
  '    var a = document.createElement("a"); a.href = base + "?id=" + encodeURIComponent(id) + (sigOf[id] ? "&s=" + sigOf[id] : "");',
  '    a.target = "_blank"; a.rel = "noopener noreferrer"; a.textContent = "open full page"; open.appendChild(a);',
  '    say("Loading…");',
  '    google.script.run',
  '      .withSuccessHandler(function (res) {',
  '        if (pick.value !== id) return;',
  '        view.srcdoc = res.html; empty.style.display = "none"; view.style.display = "block";',
  '      })',
  '      .withFailureHandler(function (err) { say("Could not load it: " + (err && err.message ? err.message : err)); })',
  '      .pickerRender(id, sigOf[id] || "");',
  '  }',
  '  var timer = null;',
  '  q.addEventListener("input", function () { clearTimeout(timer); timer = setTimeout(build, 120); });',
  '  machine.addEventListener("change", build);',
  '  pick.addEventListener("change", function () { show(pick.value); });',
  '  build();',
  '})();',
  '</script></body></html>'
];

function escapeHtml_(s) {
  return String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
}
