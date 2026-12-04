<!-- BEGIN artifact-publication (one source for Claude Code, Codex and agy: agent-rules/artifact-publication.md in system-config) -->
# Publish final artifacts the same way from every agent

When the owner asks for a report, dashboard or other final file, publish it
explicitly with `artifact-publish [--title "Descriptive Title"] <file>`. This
is the cross-tool boundary: do not copy directly into a Drive folder and do
not infer an account path. The command reads this host's `SC_ARTIFACTS_DIR`
from `/etc/system-config/paths.env`, keeps the folder flat, preserves meaningful
casing and established brand or identifier spelling, and adds the publication
date. Choose a descriptive title in significant-word Title Case. Preserve the
exact spelling of brands, acronyms, product names, versions and identifiers
such as `iOS`, `API`, `macOS`, `v2`, ticket IDs and model names; do not apply
blind title casing to them.

Publish every requested final deliverable, including supplemental PDF, office,
data and image formats, through the command. Prefer a self-contained HTML page
as the primary presentation when a shareable rendered report is useful, while
also publishing requested source formats such as PDF, CSV or XLSX at the same
root. Inline HTML's local CSS, JavaScript, images and fonts, because the Drive
viewer grants and serves one file at a time. The command refuses symlinks,
credential-looking names, unsupported types, HTML over the viewer's 10 MiB
limit and HTML with local file dependencies. It never replaces an existing
file; identical content resolves to the existing publication and different
content receives a numbered name.

The command writes the Apps Script viewer URL into the adjacent `.txt` only
when `artifact-url` can prove one. A new Drive file may need to sync first, so
rerun the same command later when it reports that the sidecar is deferred.
Markdown is rendered by an owner or an unsigned viewer, but the signed public
viewer deliberately serves HTML only. Other document, data and image formats
are published originals and receive no Apps Script sidecar. Never invent a
URL, print a signed URL into the conversation, or put
a signed URL in Git; give the owner the published file path and say whether
the protected sidecar is ready.
<!-- END artifact-publication -->
