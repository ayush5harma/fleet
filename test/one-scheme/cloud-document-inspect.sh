#!/usr/bin/env bash
# 2026-10-16: each case stays in scratch storage so cloud reads and hydration
# remain a separate, selected-file decision by the caller.
set -u
W="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; }

if ! swiftc "$W/scripts/cloud-document-inspect.swift" -o "$T/inspect"; then
  printf 'Swift compile failed\n' >&2
  exit 1
fi
mkdir -p "$T/source" "$T/private"
printf 'A small ordinary note.\n' > "$T/source/notes [draft].txt"
printf 'password = long-secret-value\n' > "$T/source/unsafe.txt"
printf 'AKIA''ABCDEFGHIJKLMNOP\n' > "$T/source/cloud-key.txt"
printf 'plain' > "$T/source/secret-notes.txt"
printf 'plain' > "$T/source/slide.gdoc"
ln -s "$T/source/notes [draft].txt" "$T/source/link.txt"

out="$("$T/inspect" --root "$T/source" "$T/source/notes [draft].txt")"
if printf '%s' "$out" | jq -e '.status == "inspected" and .bytes == 23 and .text_status == "extractable" and (.sha256 | length == 64)' >/dev/null &&
   ! printf '%s' "$out" | rg -q 'A small ordinary note'; then
  ok 'plain UTF-8 gets hash and status without body on stdout'
else bad 'plain UTF-8 metadata or stdout privacy'; fi

out="$("$T/inspect" --root "$T/source" --dry-run "$T/source/notes [draft].txt")"
if printf '%s' "$out" | jq -e '.status == "metadata_only" and .bytes == 23 and (has("sha256") | not)' >/dev/null; then
  ok 'dry run reads metadata only'
else bad 'dry run metadata'; fi

out="$("$T/inspect" --root "$T/source" --text-output "$T/source/export.txt" "$T/source/notes [draft].txt")"; rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$T/source/export.txt" ] &&
   printf '%s' "$out" | jq -e '.reason == "text_output_must_be_local"' >/dev/null; then
  ok 'text export cannot mutate the source root'
else bad 'text export source-root guard'; fi

out="$("$T/inspect" --root "$T/source" --text-output "$T/private/text.txt" "$T/source/notes [draft].txt")"
if printf '%s' "$out" | jq -e '.text_output_status == "created"' >/dev/null &&
   cmp -s "$T/source/notes [draft].txt" "$T/private/text.txt" &&
   [ "$(/usr/bin/stat -f '%Lp' "$T/private/text.txt")" = 600 ]; then
  ok 'explicit text output is complete and mode 0600'
else bad 'explicit private text output'; fi
out="$("$T/inspect" --root "$T/source" --text-output "$T/private/text.txt" "$T/source/notes [draft].txt")"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | jq -e '.reason == "text_output_not_created"' >/dev/null &&
   cmp -s "$T/source/notes [draft].txt" "$T/private/text.txt"; then
  ok 'existing text output is not overwritten'
else bad 'existing output overwrite guard'; fi

for f in unsafe.txt cloud-key.txt; do
  out="$("$T/inspect" --root "$T/source" --text-output "$T/private/$f" "$T/source/$f")"
  if printf '%s' "$out" | jq -e '.text_status == "sensitive_content_hold" and .text_output_status == "not_written"' >/dev/null &&
     [ ! -e "$T/private/$f" ]; then
    ok "recognizable secret held from text output: $f"
  else bad "recognizable secret escaped: $f"; fi
done

for f in link.txt secret-notes.txt slide.gdoc; do
  out="$("$T/inspect" --root "$T/source" "$T/source/$f")"; rc=$?
  if [ "$rc" -ne 0 ] && printf '%s' "$out" | jq -e '.status == "error"' >/dev/null; then
    ok "unsafe or unsupported input rejected: $f"
  else bad "unsafe or unsupported input accepted: $f"; fi
done

/usr/bin/python3 -c 'import sys; f=open(sys.argv[1], "wb"); f.truncate(26*1024*1024); f.close()' "$T/source/large.txt"
out="$("$T/inspect" --root "$T/source" "$T/source/large.txt")"; rc=$?
if [ "$rc" -ne 0 ] && printf '%s' "$out" | jq -e '.reason == "over_25_mib_limit"' >/dev/null; then
  ok 'over-limit file rejected before read'
else bad 'over-limit file'; fi

/usr/bin/python3 -c 'import sys; f=open(sys.argv[1], "wb"); f.truncate(25*1024*1024); f.close()' "$T/source/at-limit.pdf"
out="$("$T/inspect" --root "$T/source" "$T/source/at-limit.pdf")"
if printf '%s' "$out" | jq -e '.status == "inspected" and .bytes == 26214400 and (.sha256 | length == 64) and .text_status == "pdf_parse_failed"' >/dev/null; then
  ok 'exact 25 MiB boundary is read and hashed with bounded descriptor loop'
else bad 'exact 25 MiB boundary'; fi

cat > "$T/make-pdfs.swift" <<'SWIFT'
import CoreGraphics
import CoreText
import Foundation
import PDFKit
let root = URL(fileURLWithPath: CommandLine.arguments[1])
let data = NSMutableData()
let consumer = CGDataConsumer(data: data)!
var box = CGRect(x: 0, y: 0, width: 300, height: 300)
let context = CGContext(consumer: consumer, mediaBox: &box, nil)!
context.beginPDFPage(nil)
let line = CTLineCreateWithAttributedString(NSAttributedString(string: "PDF sample text"))
context.textPosition = CGPoint(x: 30, y: 150)
CTLineDraw(line, context)
context.endPDFPage()
context.closePDF()
let document = PDFDocument(data: data as Data)!
assert(document.write(to: root.appendingPathComponent("sample.pdf")))
assert(document.write(to: root.appendingPathComponent("locked.pdf"), withOptions: [
    .userPasswordOption: "fixture-user", .ownerPasswordOption: "fixture-owner"
]))
let empty = NSMutableData()
let emptyConsumer = CGDataConsumer(data: empty)!
let emptyContext = CGContext(consumer: emptyConsumer, mediaBox: &box, nil)!
emptyContext.beginPDFPage(nil)
emptyContext.endPDFPage()
emptyContext.closePDF()
assert(PDFDocument(data: empty as Data)!.write(to: root.appendingPathComponent("image-only.pdf")))
let manyData = NSMutableData()
let manyConsumer = CGDataConsumer(data: manyData)!
let manyContext = CGContext(consumer: manyConsumer, mediaBox: &box, nil)!
for _ in 0..<41 {
    manyContext.beginPDFPage(nil)
    manyContext.textPosition = CGPoint(x: 30, y: 150)
    CTLineDraw(line, manyContext)
    manyContext.endPDFPage()
}
manyContext.closePDF()
assert(PDFDocument(data: manyData as Data)!.write(to: root.appendingPathComponent("many-pages.pdf")))
let hugeData = NSMutableData()
let hugeConsumer = CGDataConsumer(data: hugeData)!
var hugeBox = CGRect(x: 0, y: 0, width: 30_000_000, height: 300)
let hugeContext = CGContext(consumer: hugeConsumer, mediaBox: &hugeBox, nil)!
hugeContext.beginPDFPage(nil)
let hugeLine = CTLineCreateWithAttributedString(NSAttributedString(string: String(repeating: "A", count: 2 * 1024 * 1024 + 128)))
hugeContext.textPosition = CGPoint(x: 30, y: 150)
CTLineDraw(hugeLine, hugeContext)
hugeContext.endPDFPage()
hugeContext.closePDF()
assert(PDFDocument(data: hugeData as Data)!.write(to: root.appendingPathComponent("huge-text.pdf")))
SWIFT
if ! swiftc "$T/make-pdfs.swift" -o "$T/make-pdfs" || ! "$T/make-pdfs" "$T/source"; then
  bad 'PDF fixtures compile and generate'
else
  out="$("$T/inspect" --root "$T/source" "$T/source/sample.pdf")"
  if printf '%s' "$out" | jq -e '.pdf_pages == 1 and .pdf_locked == false and .text_status == "extractable" and .text_characters > 0' >/dev/null; then
    ok 'PDF text detected without printing body'
  else bad 'PDF text extraction'; fi
  out="$("$T/inspect" --root "$T/source" --prompt-unlock "$T/source/sample.pdf")"
  if printf '%s' "$out" | jq -e '.pdf_locked == false and .text_status == "extractable" and (has("unlock_status") | not)' >/dev/null; then
    ok 'unlock flag on an open PDF needs no prompt'
  else bad 'unlock flag on open PDF'; fi
  out="$("$T/inspect" --root "$T/source" --text-output "$T/private/locked.txt" "$T/source/locked.pdf")"
  if printf '%s' "$out" | jq -e '.pdf_locked == true and .text_status == "locked" and .text_output_status == "not_written" and (has("unlock_status") | not)' >/dev/null &&
     [ ! -e "$T/private/locked.txt" ]; then
    ok 'locked PDF is reported without unlock attempt or text'
  else bad 'locked PDF handling'; fi
  out="$("$T/inspect" --root "$T/source" "$T/source/image-only.pdf")"
  if printf '%s' "$out" | jq -e '.pdf_pages == 1 and .text_status == "no_extractable_text"' >/dev/null; then
    ok 'image-only PDF is not marked text reviewed'
  else bad 'image-only PDF handling'; fi
  out="$("$T/inspect" --root "$T/source" --text-output "$T/private/many.txt" "$T/source/many-pages.pdf")"
  if printf '%s' "$out" | jq -e '.pdf_pages == 41 and .pdf_pages_scanned == 40 and .text_status == "partial_page_limit" and .text_output_status == "not_written"' >/dev/null &&
     [ ! -e "$T/private/many.txt" ]; then
    ok 'PDF page cap reports partial without exporting incomplete text'
  else bad 'PDF page cap'; fi
  out="$("$T/inspect" --root "$T/source" --text-output "$T/private/huge.txt" "$T/source/huge-text.pdf")"
  if printf '%s' "$out" | jq -e '.text_status == "partial_text_limit" and .pdf_text_utf8_bytes > 2097152 and .text_output_status == "not_written"' >/dev/null &&
     [ ! -e "$T/private/huge.txt" ]; then
    ok 'PDF extraction cap reports partial without exporting incomplete text'
  else bad 'PDF extraction cap'; fi
fi

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
