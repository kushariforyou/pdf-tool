// PDFTool — a native macOS app (SwiftUI) wrapping Ghostscript + qpdf.
//
// SETUP
// 1. Xcode → New Project → macOS → App. Interface: SwiftUI, Language: Swift.
// 2. Replace the generated App + ContentView files with this single file
//    (or paste this in and delete the auto-generated ContentView).
// 3. Select the project target → Signing & Capabilities → REMOVE "App Sandbox"
//    (a sandboxed app cannot launch /opt/homebrew/bin/gs or read dropped files).
// 4. Make sure the engines are installed:  brew install ghostscript qpdf
// 5. Set Deployment Target to macOS 13.0 or later (uses .dropDestination).
// 6. Build & Run.

import SwiftUI
import PDFKit
import UniformTypeIdentifiers

// MARK: - Models

enum Operation: String, CaseIterable, Identifiable {
    case compress = "Compress"
    case unlock   = "Unlock only"
    var id: String { rawValue }
}

enum Level: String, CaseIterable, Identifiable {
    case light = "Light", medium = "Medium", aggressive = "Aggressive"
    var id: String { rawValue }
    var subtitle: String {
        switch self {
        case .light:      return "≈300 dpi · highest quality"
        case .medium:     return "≈150 dpi · balanced"
        case .aggressive: return "≈72 dpi · smallest, visible loss"
        }
    }
}

enum OutputMode: String, CaseIterable, Identifiable {
    case overwrite = "Overwrite original"
    case newFile   = "New file (_compressed / _unlocked)"
    var id: String { rawValue }
}

// MARK: - Tool location & process helpers (file scope, pure)

func findTool(_ name: String) -> String? {
    for base in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
        let p = base + "/" + name
        if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return nil
}

@discardableResult
func runProcess(_ launchPath: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: launchPath)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do {
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    } catch {
        return -1
    }
}

func fileSize(_ url: URL) -> Int64 {
    let v = try? url.resourceValues(forKeys: [.fileSizeKey])
    return Int64(v?.fileSize ?? 0)
}

func human(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

func thumbnail(url: URL, password: String) -> NSImage? {
    guard let doc = PDFDocument(url: url) else { return nil }
    if doc.isLocked { _ = doc.unlock(withPassword: password) }
    guard let page = doc.page(at: 0) else { return nil }
    return page.thumbnail(of: NSSize(width: 380, height: 500), for: .mediaBox)
}

func gsCompressArgs(input: URL, output: URL, level: Level, password: String) -> [String] {
    var a = ["-q","-dNOPAUSE","-dBATCH","-dSAFER","-sDEVICE=pdfwrite","-dCompatibilityLevel=1.7",
             "-dEmbedAllFonts=true","-dSubsetFonts=true","-dCompressFonts=true","-dDetectDuplicateImages=true"]
    if !password.isEmpty { a.append("-sPDFPassword=\(password)") }
    switch level {
    case .light:
        a += ["-dPDFSETTINGS=/printer",
              "-dDownsampleColorImages=true","-dColorImageDownsampleType=/Bicubic","-dColorImageResolution=300","-dColorImageDownsampleThreshold=1.5",
              "-dDownsampleGrayImages=true","-dGrayImageDownsampleType=/Bicubic","-dGrayImageResolution=300","-dGrayImageDownsampleThreshold=1.5",
              "-dDownsampleMonoImages=true","-dMonoImageDownsampleType=/Bicubic","-dMonoImageResolution=600"]
    case .medium:
        a += ["-dPDFSETTINGS=/ebook",
              "-dDownsampleColorImages=true","-dColorImageDownsampleType=/Bicubic","-dColorImageResolution=150","-dColorImageDownsampleThreshold=1.5",
              "-dDownsampleGrayImages=true","-dGrayImageDownsampleType=/Bicubic","-dGrayImageResolution=150","-dGrayImageDownsampleThreshold=1.5",
              "-dDownsampleMonoImages=true","-dMonoImageDownsampleType=/Bicubic","-dMonoImageResolution=300"]
    case .aggressive:
        a += ["-dPDFSETTINGS=/screen",
              "-dDownsampleColorImages=true","-dColorImageDownsampleType=/Bicubic","-dColorImageResolution=72","-dColorImageDownsampleThreshold=1.0",
              "-dDownsampleGrayImages=true","-dGrayImageDownsampleType=/Bicubic","-dGrayImageResolution=72","-dGrayImageDownsampleThreshold=1.0",
              "-dDownsampleMonoImages=true","-dMonoImageDownsampleType=/Bicubic","-dMonoImageResolution=200",
              "-dAutoFilterColorImages=false","-dColorImageFilter=/DCTEncode",
              "-dAutoFilterGrayImages=false","-dGrayImageFilter=/DCTEncode",
              "-dConvertCMYKImagesToRGB=true"]
    }
    a += ["-sOutputFile=\(output.path)", input.path]
    return a
}

// Writes an unlocked copy of `input` to `output`. qpdf preferred (lossless),
// Ghostscript fallback. Returns true on a valid non-empty result.
func unlockToFile(input: URL, output: URL, password: String) -> Bool {
    if let qpdf = findTool("qpdf") {
        var a = ["--decrypt"]
        if !password.isEmpty { a.append("--password=\(password)") }
        a += [input.path, output.path]
        _ = runProcess(qpdf, a)
    } else if let gs = findTool("gs") {
        var a = ["-q","-dNOPAUSE","-dBATCH","-dSAFER","-sDEVICE=pdfwrite","-dCompatibilityLevel=1.7",
                 "-dPDFSETTINGS=/prepress","-dDetectDuplicateImages=true"]
        if !password.isEmpty { a.append("-sPDFPassword=\(password)") }
        a += ["-sOutputFile=\(output.path)", input.path]
        _ = runProcess(gs, a)
    } else {
        return false
    }
    return FileManager.default.fileExists(atPath: output.path) && fileSize(output) > 0
}

func tempURL() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("pdftool-\(UUID().uuidString).pdf")
}

// MARK: - View

struct ContentView: View {
    @State private var fileURL: URL?
    @State private var password = ""
    @State private var needsPassword = false
    @State private var isEncrypted = false
    @State private var operation: Operation = .compress
    @State private var level: Level = .medium
    @State private var outputMode: OutputMode = .overwrite
    @State private var originalBytes: Int64 = 0
    @State private var previewBytes: Int64?
    @State private var originalImage: NSImage?
    @State private var previewImage: NSImage?
    @State private var status = "Drop a PDF or choose one to begin."
    @State private var working = false
    @State private var dropTargeted = false
    @State private var showImporter = false

    private var enginesReady: Bool { findTool("gs") != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                previewPane
                Divider()
                controls.frame(width: 320)
            }
        }
        .frame(minWidth: 860, minHeight: 600)
        .dropDestination(for: URL.self) { urls, _ in
            if let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) {
                loadPDF(url); return true
            }
            return false
        } isTargeted: { dropTargeted = $0 }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.pdf]) { result in
            if case .success(let url) = result { loadPDF(url) }
        }
        .onChange(of: operation) { _ in
            if previewBytes != nil {
                previewImage = nil; previewBytes = nil
                status = "Settings changed — click Generate Preview to update."
            }
        }
        .onChange(of: level) { _ in
            if previewBytes != nil {
                previewImage = nil; previewBytes = nil
                status = "Settings changed — click Generate Preview to update."
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("PDF Tool").font(.title2.bold())
                Text(fileURL?.lastPathComponent ?? "No file loaded")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Choose PDF…") { showImporter = true }
            if !enginesReady {
                Text("⚠︎ Ghostscript not found — run: brew install ghostscript qpdf")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .padding()
    }

    private var previewPane: some View {
        HStack(spacing: 12) {
            previewColumn(title: "Original", image: originalImage, bytes: originalBytes)
            previewColumn(title: "Preview", image: previewImage,
                          bytes: previewBytes, secondary: true)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
    }

    private func previewColumn(title: String, image: NSImage?, bytes: Int64?, secondary: Bool = false) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.gray.opacity(0.1))
                if let image {
                    Image(nsImage: image).resizable().scaledToFit().padding(6)
                } else {
                    Text(secondary ? "Click Generate Preview" : "—")
                        .foregroundStyle(.secondary)
                }
            }
            if let bytes, bytes > 0 {
                Text(human(bytes)).font(.subheadline.monospacedDigit())
                if secondary, originalBytes > 0 {
                    let pct = (1 - Double(bytes) / Double(originalBytes)) * 100
                    Text(pct >= 0 ? String(format: "%.1f%% smaller", pct)
                                  : String(format: "%.1f%% larger", -pct))
                        .font(.caption)
                        .foregroundStyle(pct >= 0 ? .green : .red)
                }
            } else {
                Text(" ").font(.subheadline)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            if needsPassword {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Password required").font(.headline)
                    SecureField("PDF password", text: $password)
                        .textFieldStyle(.roundedBorder)
                    Button("Unlock") { tryPassword() }
                }
            }

            if isEncrypted {
                Picker("Operation", selection: $operation) {
                    ForEach(Operation.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }

            if operation == .compress {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Compression level").font(.subheadline.bold())
                    Picker("", selection: $level) {
                        ForEach(Level.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(level.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Output").font(.subheadline.bold())
                Picker("", selection: $outputMode) {
                    ForEach(OutputMode.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.radioGroup).labelsHidden()
            }

            Spacer()

            Text(status).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Generate Preview") { generatePreview() }
                    .disabled(fileURL == nil || needsPassword || working || !enginesReady)
                Button("Apply") { applyForReal() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(fileURL == nil || needsPassword || working || !enginesReady)
            }
            if working { ProgressView().controlSize(.small) }
        }
        .padding()
    }

    // MARK: - Actions

    private func loadPDF(_ url: URL) {
        fileURL = url
        password = ""
        previewBytes = nil
        previewImage = nil
        originalBytes = fileSize(url)
        let doc = PDFDocument(url: url)
        isEncrypted = doc?.isEncrypted ?? false
        needsPassword = doc?.isLocked ?? false
        if !isEncrypted { operation = .compress }   // nothing to unlock
        if needsPassword {
            originalImage = nil
            status = "This PDF is locked. Enter the password and click Unlock."
        } else {
            originalImage = thumbnail(url: url, password: "")
            status = "Loaded. Choose options, then Generate Preview or Apply."
        }
    }

    private func tryPassword() {
        guard let url = fileURL, let doc = PDFDocument(url: url) else { return }
        if doc.unlock(withPassword: password) {
            needsPassword = false
            originalImage = thumbnail(url: url, password: password)
            status = "Password accepted."
        } else {
            status = "Incorrect password — try again."
        }
    }

    private func generatePreview() {
        guard let url = fileURL else { return }
        let op = operation, lvl = level, pw = password
        working = true; status = "Rendering preview…"
        DispatchQueue.global().async {
            let tmp = tempURL()
            let ok: Bool
            if op == .compress, let gs = findTool("gs") {
                ok = runProcess(gs, gsCompressArgs(input: url, output: tmp, level: lvl, password: pw)) == 0
                    && fileSize(tmp) > 0
            } else {
                ok = unlockToFile(input: url, output: tmp, password: pw)
            }
            let size = ok ? fileSize(tmp) : 0
            let img = ok ? thumbnail(url: tmp, password: pw) : nil
            try? FileManager.default.removeItem(at: tmp)
            DispatchQueue.main.async {
                working = false
                if ok { previewBytes = size; previewImage = img; status = "Preview ready." }
                else  { status = "Preview failed." }
            }
        }
    }

    private func applyForReal() {
        guard let url = fileURL else { return }
        let op = operation, lvl = level, pw = password, mode = outputMode, origBytes = originalBytes
        working = true; status = "Working…"
        DispatchQueue.global().async {
            let tmp = tempURL()
            var ok: Bool
            var didCompress = op == .compress
            if op == .compress, let gs = findTool("gs") {
                ok = runProcess(gs, gsCompressArgs(input: url, output: tmp, level: lvl, password: pw)) == 0
                    && fileSize(tmp) > 0
            } else {
                ok = unlockToFile(input: url, output: tmp, password: pw)
            }
            guard ok else {
                try? FileManager.default.removeItem(at: tmp)
                finish(false, "Operation failed. Original left unchanged.")
                return
            }

            // Keep-only-if-smaller for compression
            if op == .compress, fileSize(tmp) >= origBytes {
                try? FileManager.default.removeItem(at: tmp)
                if !pw.isEmpty {
                    // Couldn't shrink, but still owe an unlocked file
                    let tmp2 = tempURL()
                    if unlockToFile(input: url, output: tmp2, password: pw) {
                        didCompress = false
                        place(tmp2, from: url, didCompress: false, mode: mode,
                              note: "Already optimal — unlocked only.")
                    } else {
                        try? FileManager.default.removeItem(at: tmp2)
                        finish(false, "Unlocking failed. Original left unchanged.")
                    }
                } else {
                    finish(true, "Already well optimized — original left unchanged (no larger copy made).")
                }
                return
            }

            place(tmp, from: url, didCompress: didCompress, mode: mode, note: nil)
        }
    }

    private func place(_ tmp: URL, from url: URL, didCompress: Bool, mode: OutputMode, note: String?) {
        let dest: URL
        if mode == .overwrite {
            dest = url
        } else {
            let dir = url.deletingLastPathComponent()
            let name = url.deletingPathExtension().lastPathComponent
            dest = dir.appendingPathComponent(name + (didCompress ? "_compressed" : "_unlocked") + ".pdf")
        }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: tmp, to: dest)
            let newSize = fileSize(dest)
            finish(true, (note ?? "Done") + " → \(dest.lastPathComponent)  (\(human(newSize)))",
                   newOriginal: mode == .overwrite ? dest : nil, newBytes: newSize)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            finish(false, "Couldn't write output: \(error.localizedDescription)")
        }
    }

    private func finish(_ ok: Bool, _ msg: String, newOriginal: URL? = nil, newBytes: Int64? = nil) {
        DispatchQueue.main.async {
            working = false
            status = msg
            if let newOriginal, let nb = newBytes {
                fileURL = newOriginal
                originalBytes = nb
                originalImage = thumbnail(url: newOriginal, password: "")
                previewImage = nil; previewBytes = nil
            }
        }
    }
}

@main
struct PDFToolApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
            .windowResizability(.contentSize)
    }
}
