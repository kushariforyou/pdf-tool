#!/bin/bash
# PDF Tool — Automator drag-and-drop / Quick Action backend.
#
# Compresses PDFs and removes open passwords, replacing each file in place.
# Set up in Automator as an Application (or Quick Action) with a "Run Shell
# Script" action: Shell = /bin/bash, Pass input = "as arguments".
#
# Requires Ghostscript (compression) and, optionally, qpdf (lossless unlock):
#   brew install ghostscript qpdf

# Add Homebrew paths to PATH (for both Intel and Apple Silicon Macs)
export PATH="/usr/local/bin:/opt/homebrew/bin:$PATH"

# ---- Ensure Ghostscript is available (required for compression) -------------
if ! command -v gs &> /dev/null; then
    if ! command -v brew &> /dev/null; then
        result=$(osascript <<EOF
display dialog "Ghostscript is required but not installed.

To install, you need Homebrew first. Run this in Terminal:

/bin/bash -c \"\$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)\"

Then install Ghostscript:
brew install ghostscript

Would you like to open Terminal now?" buttons {"Cancel", "Open Terminal"} default button 2 with icon caution
EOF
)
    else
        result=$(osascript <<EOF
display dialog "Ghostscript is required but not installed.

Homebrew is already installed. Run this in Terminal:

brew install ghostscript

Would you like to open Terminal now?" buttons {"Cancel", "Open Terminal"} default button 2 with icon caution
EOF
)
    fi
    [[ $result == *"Open Terminal"* ]] && open -a Terminal
    exit 1
fi

# ---- Check for qpdf (optional — enables LOSSLESS unlocking) ------------------
HAVE_QPDF=false
if command -v qpdf &> /dev/null; then
    HAVE_QPDF=true
else
    qresult=$(osascript -e 'button returned of (display dialog "Optional: qpdf gives LOSSLESS password removal (the file stays the same size instead of growing). Install it with:\n\nbrew install qpdf\n\nThe app still works without it (it will fall back to Ghostscript)." buttons {"Continue without qpdf", "Open Terminal"} default button 1 with title "PDF Tool" with icon note)' 2>/dev/null)
    if [ "$qresult" = "Open Terminal" ]; then
        open -a Terminal
        exit 0
    fi
fi

# ---- Process each input file -----------------------------------------------
for input_file in "$@"
do
    # Validate file
    if [ ! -f "$input_file" ]; then
        osascript -e 'display dialog "No valid PDF file selected." with icon caution'
        continue
    fi
    ext_lower=$(printf '%s' "$input_file" | tr '[:upper:]' '[:lower:]')
    if [[ ! "$ext_lower" == *.pdf ]]; then
        osascript -e 'display dialog "Please select a PDF file." with icon caution'
        continue
    fi

    base_name="${input_file%.*}"
    work_tmp="${base_name}.work.$$.pdf"   # temp in same folder for safe swap

    # ---- Detect open/user password -----------------------------------------
    # A password is required if Ghostscript cannot open page 1 without one.
    password=""
    needs_password=false
    if ! gs -q -dNOPAUSE -dBATCH -dLastPage=1 -dPDFSTOPONERROR -sDEVICE=nullpage "$input_file" >/dev/null 2>&1; then
        needs_password=true
    fi

    # ---- Prompt for password (up to 3 attempts) ----------------------------
    skip_file=false
    if [ "$needs_password" = true ]; then
        attempts=0
        while true; do
            password=$(osascript -e 'text returned of (display dialog "This PDF is password protected.\n\nEnter the password to open it:" default answer "" with hidden answer with title "Password Required" with icon caution)' 2>/dev/null)
            if [ $? -ne 0 ]; then            # user clicked Cancel
                skip_file=true
                break
            fi
            if gs -q -dNOPAUSE -dBATCH -dLastPage=1 -dPDFSTOPONERROR -sDEVICE=nullpage -sPDFPassword="$password" "$input_file" >/dev/null 2>&1; then
                break                         # correct password
            fi
            attempts=$((attempts + 1))
            if [ $attempts -ge 3 ]; then
                osascript -e 'display dialog "Incorrect password 3 times. Skipping this file." buttons {"OK"} default button 1 with icon caution' >/dev/null
                skip_file=true
                break
            else
                osascript -e 'display dialog "Incorrect password. Please try again." buttons {"OK"} default button 1 with icon caution' >/dev/null
            fi
        done
    fi
    [ "$skip_file" = true ] && continue

    # ---- Ask whether to compress -------------------------------------------
    compress_result=$(osascript -e 'button returned of (display dialog "Compress this PDF as well?\n\nThe result will REPLACE the original file. (The password is removed either way.)" buttons {"Cancel", "No, just unlock", "Yes, compress"} default button 3 with title "PDF Tool" with icon note)' 2>/dev/null)
    if [ $? -ne 0 ] || [ "$compress_result" = "Cancel" ]; then
        continue
    fi
    do_compress=false
    [ "$compress_result" = "Yes, compress" ] && do_compress=true

    input_size=$(stat -f%z "$input_file")
    input_size_mb=$(printf "%.2f" "$(echo "$input_size / 1048576" | bc -l)")

    # Helper: lossless decrypt with qpdf into the path given as $1
    qpdf_decrypt() {
        if [ -n "$password" ]; then
            qpdf --decrypt --password="$password" "$input_file" "$1" 2>/dev/null
        else
            qpdf --decrypt "$input_file" "$1" 2>/dev/null
        fi
    }

    # =========================================================================
    # UNLOCK ONLY  -> qpdf (lossless) preferred, Ghostscript fallback
    # =========================================================================
    if [ "$do_compress" = false ]; then
        if [ "$HAVE_QPDF" = true ]; then
            qpdf_decrypt "$work_tmp"
        else
            gs_args=(-q -dNOPAUSE -dBATCH -dSAFER -sDEVICE=pdfwrite -dCompatibilityLevel=1.7 -dPDFSETTINGS=/prepress -dDetectDuplicateImages=true)
            [ -n "$password" ] && gs_args+=(-sPDFPassword="$password")
            gs_args+=(-sOutputFile="$work_tmp" "$input_file")
            gs "${gs_args[@]}" 2>/dev/null
        fi

        if [ -f "$work_tmp" ] && [ -s "$work_tmp" ]; then
            mv -f "$work_tmp" "$input_file"          # replace original in place
            output_size=$(stat -f%z "$input_file")
            output_size_mb=$(printf "%.2f" "$(echo "$output_size / 1048576" | bc -l)")
            if [ "$HAVE_QPDF" = true ]; then
                osascript -e "display notification \"Unlocked in place (lossless): ${output_size_mb}MB\" with title \"PDF Tool Complete\""
            else
                osascript -e "display notification \"Unlocked in place: ${output_size_mb}MB (install qpdf for lossless)\" with title \"PDF Tool Complete\""
            fi
        else
            rm -f "$work_tmp"
            osascript -e 'display dialog "Unlocking failed. The original was left unchanged." with icon caution'
        fi
        continue
    fi

    # =========================================================================
    # COMPRESS  -> Ghostscript to temp, then replace original ONLY if smaller
    # =========================================================================
    # ---- Ask compression level ---------------------------------------------
    level_choice=$(osascript -e 'choose from list {"Light — highest quality, modest savings", "Medium — balanced (recommended)", "Aggressive — smallest file, visible image loss"} with title "Compression Level" with prompt "How hard should it compress?" default items {"Medium — balanced (recommended)"}' 2>/dev/null)
    if [ "$level_choice" = "false" ] || [ -z "$level_choice" ]; then
        continue
    fi
    case "$level_choice" in
        Light*)      level="light" ;;
        Aggressive*) level="aggressive" ;;
        *)           level="medium" ;;
    esac

    # ---- Common Ghostscript args -------------------------------------------
    gs_args=(
        -q -dNOPAUSE -dBATCH -dSAFER -sDEVICE=pdfwrite -dCompatibilityLevel=1.7
        -dEmbedAllFonts=true -dSubsetFonts=true -dCompressFonts=true
        -dDetectDuplicateImages=true
    )
    [ -n "$password" ] && gs_args+=(-sPDFPassword="$password")

    # ---- Per-level image settings ------------------------------------------
    case "$level" in
        light)
            gs_args+=(
                -dPDFSETTINGS=/printer
                -dDownsampleColorImages=true -dColorImageDownsampleType=/Bicubic -dColorImageResolution=300 -dColorImageDownsampleThreshold=1.5
                -dDownsampleGrayImages=true  -dGrayImageDownsampleType=/Bicubic  -dGrayImageResolution=300 -dGrayImageDownsampleThreshold=1.5
                -dDownsampleMonoImages=true  -dMonoImageDownsampleType=/Bicubic  -dMonoImageResolution=600
            )
            ;;
        aggressive)
            gs_args+=(
                -dPDFSETTINGS=/screen
                -dDownsampleColorImages=true -dColorImageDownsampleType=/Bicubic -dColorImageResolution=72 -dColorImageDownsampleThreshold=1.0
                -dDownsampleGrayImages=true  -dGrayImageDownsampleType=/Bicubic  -dGrayImageResolution=72 -dGrayImageDownsampleThreshold=1.0
                -dDownsampleMonoImages=true  -dMonoImageDownsampleType=/Bicubic  -dMonoImageResolution=200
                -dAutoFilterColorImages=false -dColorImageFilter=/DCTEncode
                -dAutoFilterGrayImages=false  -dGrayImageFilter=/DCTEncode
                -dConvertCMYKImagesToRGB=true
            )
            ;;
        *) # medium
            gs_args+=(
                -dPDFSETTINGS=/ebook
                -dDownsampleColorImages=true -dColorImageDownsampleType=/Bicubic -dColorImageResolution=150 -dColorImageDownsampleThreshold=1.5
                -dDownsampleGrayImages=true  -dGrayImageDownsampleType=/Bicubic  -dGrayImageResolution=150 -dGrayImageDownsampleThreshold=1.5
                -dDownsampleMonoImages=true  -dMonoImageDownsampleType=/Bicubic  -dMonoImageResolution=300
            )
            ;;
    esac

    gs_args+=(-sOutputFile="$work_tmp" "$input_file")
    gs "${gs_args[@]}" 2>/dev/null

    if [ ! -f "$work_tmp" ] || [ ! -s "$work_tmp" ]; then
        rm -f "$work_tmp"
        osascript -e 'display dialog "Compression failed. The original was left unchanged." with icon caution'
        continue
    fi

    compressed_size=$(stat -f%z "$work_tmp")

    if [ "$compressed_size" -lt "$input_size" ]; then
        # Compression genuinely helped — replace original
        mv -f "$work_tmp" "$input_file"
        output_size_mb=$(printf "%.2f" "$(echo "$compressed_size / 1048576" | bc -l)")
        reduction=$(printf "%.1f" "$(echo "(1 - $compressed_size / $input_size) * 100" | bc -l)")
        if [ -n "$password" ]; then
            msg="Compressed (${level}) & unlocked: ${input_size_mb}MB -> ${output_size_mb}MB (${reduction}% smaller)"
        else
            msg="Compressed (${level}) in place: ${input_size_mb}MB -> ${output_size_mb}MB (${reduction}% smaller)"
        fi
        osascript -e "display notification \"$msg\" with title \"PDF Tool Complete\""
    else
        # Compression made it BIGGER (already-optimized / text-based PDF)
        rm -f "$work_tmp"
        if [ -n "$password" ]; then
            # Still owe the user an unlocked file — do it losslessly, in place
            if [ "$HAVE_QPDF" = true ]; then
                qpdf_decrypt "$work_tmp"
            else
                gs_args=(-q -dNOPAUSE -dBATCH -dSAFER -sDEVICE=pdfwrite -dCompatibilityLevel=1.7 -dPDFSETTINGS=/prepress -sPDFPassword="$password" -sOutputFile="$work_tmp" "$input_file")
                gs "${gs_args[@]}" 2>/dev/null
            fi
            if [ -f "$work_tmp" ] && [ -s "$work_tmp" ]; then
                mv -f "$work_tmp" "$input_file"
                output_size=$(stat -f%z "$input_file")
                output_size_mb=$(printf "%.2f" "$(echo "$output_size / 1048576" | bc -l)")
                osascript -e "display notification \"Already optimal — unlocked in place (no size gain): ${output_size_mb}MB\" with title \"PDF Tool Complete\""
            else
                rm -f "$work_tmp"
                osascript -e 'display dialog "Unlocking failed. The original was left unchanged." with icon caution'
            fi
        else
            # No password and can't shrink → leave original untouched
            osascript -e 'display dialog "This PDF is already well optimized — compressing it would make it larger, so the original was left unchanged." buttons {"OK"} default button 1 with icon note'
        fi
    fi
done
