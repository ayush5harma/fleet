// Selected-file inspection for a caller that has already resolved an account
// root from paths.env. 2026-10-16: FileProvider reads can stall or hydrate, so
// this tool coordinates one bounded file and never walks a cloud tree.
// Build: swiftc scripts/cloud-document-inspect.swift -o /tmp/cloud-document-inspect
// Usage: cloud-document-inspect --root <declared-root> [--dry-run]
//        [--prompt-unlock] [--text-output <new-private-file>] <small-document>
// Wrap the process with an outer timeout as well when a supervisor has one;
// its own 60-second watchdog exits 124 if FileProvider or PDFKit stalls.
// The caller must apply scripts/lib/credentials.sh before selection. This
// helper's narrower path/body holds are defense in depth, not exhaustive.
// --text-output must point to a new private local file, outside cloud mounts.
// Bounds: 25 MiB input, 40 PDF pages and 2 MiB extracted PDF UTF-8 text.
// PDFKit's own parsing allocations are outside these limits; do not treat
// them as a strict peak-memory cap or a partial PDF as fully reviewed.

import AppKit
import CryptoKit
import Darwin
import Dispatch
import Foundation
import PDFKit

let maxBytes = 25 * 1024 * 1024
let maxPDFPages = 40
let maxPDFTextBytes = 2 * 1024 * 1024
let maxSeconds = 60
let fm = FileManager.default
let privateTempLock = NSLock()
var privateTempPath: String?

func cleanPrivateTemp() {
    privateTempLock.lock()
    if let privateTempPath { _ = Darwin.unlink(privateTempPath) }
    privateTempPath = nil
    privateTempLock.unlock()
}

final class ReadWatchdog {
    private let lock = NSLock()
    private var ownerPromptOpen = false
    private var generation = 0

    init() {
        arm()
    }

    private func arm() {
        lock.lock()
        generation += 1
        let armedGeneration = generation
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(maxSeconds)) { [self] in
            lock.lock()
            if ownerPromptOpen || generation != armedGeneration { lock.unlock(); return }
            // 2026-10-16: keep the lock through exit so an already-open
            // owner prompt cannot race a just-fired read timeout.
            cleanPrivateTemp()
            FileHandle.standardError.write(Data("cloud-document-inspect: timed out\n".utf8))
            Darwin._exit(124)
        }
    }

    func pauseForOwner() {
        lock.lock()
        ownerPromptOpen = true
        generation += 1
        lock.unlock()
    }

    func resumeAfterOwner() {
        lock.lock()
        ownerPromptOpen = false
        lock.unlock()
        arm()
    }
}

func promptToUnlock(_ pdf: PDFDocument, name: String, watchdog: ReadWatchdog) -> String {
    watchdog.pauseForOwner()
    defer { watchdog.resumeAfterOwner() }
    let alert = NSAlert()
    alert.messageText = "Unlock selected PDF"
    alert.informativeText = "Enter the password privately for \(name). It is used only in memory for this inspection."
    alert.addButton(withTitle: "Unlock")
    alert.addButton(withTitle: "Skip")
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    alert.accessoryView = field
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApplication.shared.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else {
        field.stringValue = ""
        return "cancelled"
    }
    var password = field.stringValue
    let unlocked = pdf.unlock(withPassword: password)
    field.stringValue = ""
    password = ""
    return unlocked ? "unlocked" : "failed"
}

func emit(_ fields: [String: Any], code: Int32 = 0) -> Never {
    let json = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) ?? Data("{}".utf8)
    FileHandle.standardOutput.write(json)
    FileHandle.standardOutput.write(Data([10]))
    exit(code)
}

func fail(_ path: String?, _ reason: String, code: Int32 = 1) -> Never {
    var fields: [String: Any] = ["status": "error", "reason": reason]
    if let path { fields["path"] = path }
    emit(fields, code: code)
}

func statFile(_ path: String) -> stat? {
    var info = stat()
    let rc = path.withCString { Darwin.lstat($0, &info) }
    return rc == 0 ? info : nil
}

func under(_ path: String, root: String) -> Bool {
    path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
}

func prohibited(_ path: String) -> Bool {
    let components = URL(fileURLWithPath: path).pathComponents.map { $0.lowercased() }
    if components.contains(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }) { return true }
    if components.contains(where: {
        $0.contains("credentials") || $0.contains("[90] system") ||
        $0.contains("[98] sensitive") || $0.contains("secrets")
    }) { return true }
    guard let name = components.last else { return true }
    let words = ["password", "passwd", "credential", "secret", "token", "recovery",
                 "accesskey", "access_key", "access-key", "access key", "age-key",
                 "privatekey", "private_key", "private-key", "firebase-adminsdk",
                 "bitwarden", "authkey_", "signing certificate"]
    if words.contains(where: name.contains) { return true }
    let prefixes = ["id_rsa", "id_ed25519", "id_ecdsa", "id_dsa", "rootkey", "secring"]
    if prefixes.contains(where: name.hasPrefix) { return true }
    let endings = [".pem", ".p12", ".p8", ".pfx", ".ppk", ".jks", ".keystore",
                   ".kdbx", ".age", ".mobileprovision", ".key", ".keychain",
                   ".env", ".netrc", ".kubeconfig", ".npmrc", ".pypirc"]
    return endings.contains(where: name.hasSuffix) || name == "logins.csv"
}

func hasRecognizableSecret(_ text: String) -> Bool {
    // 2026-10-16: this narrow hold catches common pasted keys before optional
    // text export; it is no substitute for the caller's path/name policy.
    let patterns = [
        "-----BEGIN (?:RSA |EC |OPENSSH |DSA |ENCRYPTED )?PRIVATE KEY-----",
        "(?:ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16})",
        "(?i)\\b(?:password|passwd|token|api[_ -]?key|secret)\\s*[:=]\\s*[\\\"']?[^\\s\\\"']{8,}"
    ]
    return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
}

func boundedRead(_ path: String) -> (Data?, String?) {
    let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return (nil, "read_failed") }
    defer { _ = Darwin.close(fd) }
    var first = stat()
    guard Darwin.fstat(fd, &first) == 0, (first.st_mode & S_IFMT) == S_IFREG,
          first.st_size >= 0, first.st_size <= maxBytes else { return (nil, "changed_or_over_limit") }
    var data = Data()
    data.reserveCapacity(Int(first.st_size))
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
        let remaining = maxBytes + 1 - data.count
        if remaining <= 0 { return (nil, "changed_or_over_limit") }
        let amount = min(chunk.count, remaining)
        let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, amount) }
        if n < 0 {
            if errno == EINTR { continue }
            return (nil, "read_failed")
        }
        if n == 0 { break }
        data.append(contentsOf: chunk[..<n])
    }
    var last = stat()
    guard Darwin.fstat(fd, &last) == 0,
          first.st_dev == last.st_dev, first.st_ino == last.st_ino,
          first.st_size == last.st_size, last.st_size == data.count,
          first.st_mtimespec.tv_sec == last.st_mtimespec.tv_sec,
          first.st_mtimespec.tv_nsec == last.st_mtimespec.tv_nsec,
          first.st_ctimespec.tv_sec == last.st_ctimespec.tv_sec,
          first.st_ctimespec.tv_nsec == last.st_ctimespec.tv_nsec else {
        return (nil, "changed_or_over_limit")
    }
    return (data, nil)
}

func savePrivateText(_ text: String, at path: String) -> Bool {
    let destination = URL(fileURLWithPath: path).standardizedFileURL
    let parent = destination.deletingLastPathComponent()
    guard destination.path.hasPrefix("/"), fm.fileExists(atPath: parent.path),
          statFile(parent.path).map({ ($0.st_mode & S_IFMT) == S_IFDIR }) == true,
          statFile(destination.path) == nil else { return false }
    var template = Array((parent.path + "/.cloud-inspect-XXXXXX").utf8CString)
    privateTempLock.lock()
    let fd = template.withUnsafeMutableBufferPointer { Darwin.mkstemp($0.baseAddress!) }
    if fd >= 0 { privateTempPath = String(cString: template) }
    privateTempLock.unlock()
    if fd < 0 { return false }
    let temporary = String(cString: template)
    defer { cleanPrivateTemp() }
    guard Darwin.fchmod(fd, 0o600) == 0 else { _ = Darwin.close(fd); return false }
    let bytes = Array(text.utf8)
    var written = 0
    while written < bytes.count {
        let n = bytes.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!.advanced(by: written), bytes.count - written)
        }
        if n <= 0 { _ = Darwin.close(fd); return false }
        written += n
    }
    let synced = Darwin.fsync(fd) == 0
    let closed = Darwin.close(fd) == 0
    guard synced && closed else { return false }
    // 2026-10-16: hard-linking a complete private temp file publishes it
    // atomically and fails if another writer created the requested name.
    return Darwin.link(temporary, destination.path) == 0
}

var rootArg: String?
var fileArg: String?
var textOutput: String?
var dryRun = false
var promptUnlock = false
var index = 1
let args = CommandLine.arguments
while index < args.count {
    switch args[index] {
    case "--root", "--text-output":
        guard index + 1 < args.count else { fail(nil, "missing_option_value", code: 2) }
        if args[index] == "--root" { rootArg = args[index + 1] }
        else { textOutput = args[index + 1] }
        index += 2
    case "--dry-run": dryRun = true; index += 1
    case "--prompt-unlock": promptUnlock = true; index += 1
    case "--help", "-h":
        emit(["usage": "cloud-document-inspect --root <declared-root> [--dry-run] [--prompt-unlock] [--text-output <new-private-file>] <small-document>"])
    default:
        guard !args[index].hasPrefix("-"), fileArg == nil else { fail(nil, "invalid_arguments", code: 2) }
        fileArg = args[index]
        index += 1
    }
}
guard let rootArg, let fileArg else { fail(nil, "root_and_file_required", code: 2) }
guard !dryRun || textOutput == nil else { fail(fileArg, "dry_run_cannot_write_text", code: 2) }
let root = URL(fileURLWithPath: rootArg).standardizedFileURL.resolvingSymlinksInPath().path
let rootWritten = URL(fileURLWithPath: rootArg).standardizedFileURL.path
let file = URL(fileURLWithPath: fileArg).standardizedFileURL
let path = file.path
let resolved = file.resolvingSymlinksInPath().path
guard under(resolved, root: root) else { fail(path, "outside_root") }
let walkRoot = under(path, root: rootWritten) ? rootWritten : root
guard under(path, root: walkRoot) else { fail(path, "outside_root") }
guard !prohibited(path), !prohibited(resolved) else { fail(path, "credential_or_protected_path") }
guard let before = statFile(path), (before.st_mode & S_IFMT) == S_IFREG else {
    fail(path, "not_regular_file_or_symlink")
}
guard before.st_size <= maxBytes else { fail(path, "over_25_mib_limit") }
let ext = file.pathExtension.lowercased()
guard ["pdf", "txt", "md", "html", "csv", "tsv"].contains(ext) else {
    fail(path, "unsupported_file_type")
}
if let textOutput {
    let output = URL(fileURLWithPath: textOutput).standardizedFileURL
    let outputResolved = output.deletingLastPathComponent().resolvingSymlinksInPath()
        .appendingPathComponent(output.lastPathComponent).path
    guard !under(outputResolved, root: root),
          !outputResolved.contains("/Library/CloudStorage/"),
          !outputResolved.contains("/Library/Mobile Documents/") else {
        fail(path, "text_output_must_be_local")
    }
}

// Reject links in the selected root's child path; resolving an external link
// before the root comparison alone would still admit an in-root alias.
let relative = String(path.dropFirst(walkRoot.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
var walk = walkRoot
for part in relative.split(separator: "/") {
    walk += "/" + part
    guard let info = statFile(walk), (info.st_mode & S_IFMT) != S_IFLNK else {
        fail(path, "symlink_in_path")
    }
}

if dryRun {
    emit(["status": "metadata_only", "path": path, "bytes": before.st_size,
          "type": ext, "max_bytes": maxBytes])
}

let watchdog = ReadWatchdog()
var coordinated: [String: Any] = [:]
var coordinatedData: Data?
var coordinationError: NSError?
NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: file, options: [], error: &coordinationError) { localURL in
    let (readData, readError) = boundedRead(localURL.path)
    guard let data = readData else {
        coordinated["error"] = readError ?? "read_failed"
        return
    }
    coordinatedData = data
}
if coordinationError != nil { fail(path, "coordination_failed") }
if let reason = coordinated["error"] as? String { fail(path, reason) }
guard let data = coordinatedData else { fail(path, "read_failed") }
coordinated["bytes"] = data.count
coordinated["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
var body: String?
if ext == "pdf" {
    guard let pdf = PDFDocument(data: data) else {
        coordinated["text_status"] = "pdf_parse_failed"
        coordinated["status"] = "inspected"
        coordinated["path"] = path
        coordinated["type"] = ext
        if textOutput != nil { coordinated["text_output_status"] = "not_written" }
        emit(coordinated)
    }
    coordinated["pdf_pages"] = pdf.pageCount
    coordinated["pdf_was_locked"] = pdf.isLocked
    coordinated["pdf_encrypted"] = pdf.isEncrypted
    if pdf.isLocked {
        if promptUnlock {
            coordinated["unlock_status"] = promptToUnlock(pdf, name: file.lastPathComponent, watchdog: watchdog)
        }
        if pdf.isLocked { coordinated["text_status"] = "locked" }
    }
    coordinated["pdf_locked"] = pdf.isLocked
    if !pdf.isLocked {
        var parts: [String] = []
        var extractedBytes = 0
        let pagesToScan = min(pdf.pageCount, maxPDFPages)
        coordinated["pdf_pages_scanned"] = 0
        for pageIndex in 0..<pagesToScan {
            let pageText = autoreleasepool { pdf.page(at: pageIndex)?.string ?? "" }
            extractedBytes += pageText.utf8.count
            coordinated["pdf_pages_scanned"] = pageIndex + 1
            coordinated["pdf_text_utf8_bytes"] = extractedBytes
            if extractedBytes > maxPDFTextBytes {
                coordinated["text_status"] = "partial_text_limit"
                break
            }
            parts.append(pageText)
        }
        if coordinated["text_status"] == nil && pdf.pageCount > maxPDFPages {
            coordinated["text_status"] = "partial_page_limit"
        }
        if coordinated["text_status"] == nil { body = parts.joined(separator: "\n") }
    }
} else {
    body = String(data: data, encoding: .utf8)
    if body == nil { coordinated["text_status"] = "invalid_utf8" }
}
if coordinated["text_status"] == nil {
    coordinated["text_characters"] = body?.count ?? 0
    if let body, hasRecognizableSecret(body) {
        coordinated["text_status"] = "sensitive_content_hold"
    } else {
        coordinated["text_status"] = (body?.isEmpty ?? true) ? "no_extractable_text" : "extractable"
        if let textOutput, let body, !body.isEmpty {
            coordinated["text_output_status"] = savePrivateText(body, at: textOutput) ? "created" : "not_created"
        }
    }
}
if textOutput != nil && coordinated["text_status"] as? String == "extractable" &&
    coordinated["text_output_status"] as? String != "created" {
    fail(path, "text_output_not_created")
}
coordinated["status"] = "inspected"
coordinated["path"] = path
coordinated["type"] = ext
if textOutput != nil && coordinated["text_output_status"] == nil {
    coordinated["text_output_status"] = "not_written"
}
emit(coordinated)
