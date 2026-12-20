# PDF Tool

Compress PDFs and strip open passwords on macOS. Two front-ends over the same
two engines ([Ghostscript](https://www.ghostscript.com/) for compression,
[qpdf](https://qpdf.sourceforge.io/) for lossless unlocking):

- **`automator/compress-pdf.sh`** — a drag-and-drop Automator app / Quick Action.
- **`PDFTool/PDFTool.swift`** — a native SwiftUI app with a live before/after preview.

Both detect password-protected PDFs, ask for the password, remove it on output,
and only keep a compressed result when it actually came out smaller.

## Requirements

```bash
brew install ghostscript qpdf
```

`qpdf` is optional but recommended: it removes passwords **losslessly** (the file
stays the same size). Without it, unlocking falls back to Ghostscript, which
re-renders the PDF and can grow a text-based file.

## Automator version (`automator/compress-pdf.sh`)

1. Open **Automator** → new **Application** (for drag-and-drop) or **Quick Action**.
2. Add a **Run Shell Script** action. Set **Shell** to `/bin/bash` and
   **Pass input** to **as arguments**.
3. Paste in the contents of `automator/compress-pdf.sh`.
4. Save. Drop a PDF onto the app (or right-click → Quick Actions).

It asks whether to compress and at which level, prompts for a password if the
PDF is locked, and **replaces the file in place** (writing to a temp file first
and only swapping it in once the result is verified, so a failed run never
destroys the original).

## Native app (`PDFTool/PDFTool.swift`)

1. Xcode → new **macOS App** (SwiftUI). Replace the generated files with
   `PDFTool.swift`.
2. **Signing & Capabilities → remove App Sandbox.** A sandboxed app cannot
   launch Homebrew binaries like `gs`, so it would report "Ghostscript not
   found" even when it is installed.
3. Deployment target **macOS 13.0+** (uses `.dropDestination`).
4. Build & Run.

Adds over the script: a rendered first-page preview of the original and of the
chosen settings side-by-side with file sizes, a choice between overwriting the
original or writing a `_compressed` / `_unlocked` copy, and native password
detection via PDFKit.

## Compression levels

| Level | Base preset | Color/gray images | Mono scans | Notes |
|------|------|------|------|------|
| Light | `/printer` | 300 dpi | 600 dpi | Trims redundancy; no visible change |
| Medium | `/ebook` | 150 dpi | 300 dpi | Balanced default |
| Aggressive | `/screen` | 72 dpi | 200 dpi | Forces JPEG + CMYK→RGB; smallest, visible softening |

Savings come mostly from image downsampling, so already-optimized or purely
text-based PDFs may not shrink — in that case the original is left untouched.
