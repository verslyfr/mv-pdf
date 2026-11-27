#!/usr/bin/env bash

# Enable tracing every step of the script
# LOG=./trace.log
# exec 3> "$LOG"                         # open FD 3 for trace output
# export BASH_XTRACEFD=3                 # send xtrace to FD 3
# export PS4='+ $(date "+%Y-%m-%d %H:%M:%S")\t${BASH_SOURCE}:${LINENO}: ' 
# set -x                                 # start tracing


# mv-pdf.sh
# Rename scanned PDFs using YAML-based pattern matching.
# - If no args: operate on scan*.pdf in current directory
# - If args: treat them as input files
# - Uses pdftotext + YAML rules to auto-select a naming template
# - Prompts user with a prefilled template (readline-enabled)
#

# --- determine config file paths ----------------------------------------------
SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
CONFIG_LOCAL="$SCRIPT_DIR/mv-pdf.yaml"
CONFIG_USER="$HOME/.config/mv-pdf.yaml"

# --- usage / help -------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] [FILE ...]

Interactively rename scanned PDF files based on their text content.

Extracts text from each PDF, matches it against YAML pattern rules to suggest
a standardized filename, previews the top half of the first page in the
terminal, and prompts for confirmation or editing before renaming.

Arguments:
  FILE ...          PDF file(s) to process. If omitted, processes all
                    scan*.pdf and Scan*.pdf files in the current directory.

Options:
  -h, --help        Display this help message and exit.

Configuration:
  Searches for pattern rules in order:
    1. $CONFIG_LOCAL
    2. $CONFIG_USER

Interactive Controls:
  Enter             Confirm the suggested or edited filename
  Ctrl-U Ctrl-D     Skip the current file
  Up / Down         Browse previous rename history (~/.mv-pdf-history)
EOF
}

# --- parse arguments ----------------------------------------------------------
files=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --)
            shift
            files+=("$@")
            break
            ;;
        -*)
            echo "Error: Unknown option '$1'" >&2
            echo "Try '$(basename "$0") --help' for more information." >&2
            exit 1
            ;;
        *)
            files+=("$1")
            shift
            ;;
    esac
done

# --- determine config file ----------------------------------------------------
if [[ -f "$CONFIG_LOCAL" ]]; then
    CONFIG="$CONFIG_LOCAL"
elif [[ -f "$CONFIG_USER" ]]; then
    CONFIG="$CONFIG_USER"
else
    echo "Configuration file not found in:" >&2
    echo "  - $CONFIG_LOCAL" >&2
    echo "  - $CONFIG_USER" >&2
    echo "Please create a YAML config file based on the documentation." >&2
    exit 1
fi

HISTFILE="$HOME/.mv-pdf-history"
HISTSIZE=30
HISTFILESIZE=30
HISTCONTROL=ignoreboth:erasedups
history -r "$HISTFILE" 2>/dev/null

# --- check dependencies -----------------------------------------------------
check_dep() {
    command -v "$1" >/dev/null 2>&1 || { echo >&2 "Error: Required command '$1' not found. Please install it."; exit 1; }
}

check_dep pdftotext
check_dep yq
check_dep timg
check_dep magick
check_dep pdftoppm

# --- extract text from PDF ---------------------------------------------------
extract_text() {
    local file="$1"
    local tmp
    tmp=$(mktemp)

    pdftotext -layout "$file" "$tmp"
    tr '[:upper:]' '[:lower:]' < "$tmp"
    rm "$tmp"
}

# --- find matching template --------------------------------------------------
find_template() {
    local text="$1"
    local yyyy_mm
    yyyy_mm=$(date +"%Y-%m")

    local count
    count=$(yq '.patterns | length' "$CONFIG")

    for ((i=0; i<count; i++)); do
        local patterns
        patterns=$(yq ".patterns[$i].match[]" "$CONFIG")

        local all_match=true
        while IFS= read -r pat; do
            if ! grep -q "$pat" <<< "$text"; then
                all_match=false
                break
            fi
        done <<< "$patterns"

        if $all_match; then
            local tmpl
            tmpl=$(yq ".patterns[$i].template" "$CONFIG")
            tmpl="${tmpl/\{\{yyyy-mm\}\}/$yyyy_mm}"
            echo "$tmpl"
            return
        fi
    done

    # fallback
    local fallback
    fallback=$(yq ".defaults.template" "$CONFIG")
    fallback="${fallback//\{\{yyyy-mm\}\}/$yyyy_mm}"
    echo "$fallback"
}


# --- determine input files ---------------------------------------------------
if [[ ${#files[@]} -eq 0 ]]; then
    files=(scan*.pdf Scan*.pdf)
fi

# --- main loop ---------------------------------------------------------------
for file in "${files[@]}"; do
    [[ -f "$file" ]] || continue

    clear
    
    # Extract first page, crop top 50%, and display
    pdftoppm -f 1 -l 1 -png "$file" | magick - -crop 100%x50%+0+0 png:- | timg -

    text=$(extract_text "$file")
    template=$(find_template "$text")

    echo "File: ${file}"
    echo "  Ctrl-U Ctrl-D to skip"
    echo "  Enter new name (issuer-type-yyyy-mm):"

    read -e -i "$template" newname || { echo; echo "Input skipped (Ctrl-D pressed). Moving to next file."; continue; }

    history -s "$newname"        # push into session history
    history -w "$HISTFILE"       # write bounded history to disk

    # Normalize newname: strip trailing .pdf if user included it
    if [[ "${newname,,}" == *.pdf ]]; then
        base_name="${newname%.*}"
    else
        base_name="$newname"
    fi

    # Build initial target
    target="${base_name}.pdf"

    # If target exists, find next available -NNN suffix
    if [[ -e "$target" ]]; then
        i=1
        while :; do
            suffix=$(printf -- "-%03d.pdf" "$i")
            candidate="${base_name}${suffix}"
            if [[ ! -e "$candidate" ]]; then
                target="$candidate"
                break
            fi
            ((i++))
        done
    fi

    # Show the final name and perform the move
    echo "Renaming to: $target"
    mv -v -- "$file" "$target"
    
done

# set +x
# exec 3>&-
