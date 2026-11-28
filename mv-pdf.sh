#!/usr/bin/env bash

# Enable tracing every step of the script
# LOG=./trace.log
# exec 3> "$LOG"                         # open FD 3 for trace output
# export BASH_XTRACEFD=3                 # send xtrace to FD 3
# export PS4='+ $(date "+%Y-%m-%d %H:%M:%S")\t${BASH_SOURCE}:${LINENO}: ' 
# set -x                                 # start tracing


# mv-pdf.sh
# Rename scanned PDFs using YAML-based pattern matching, or interactively
# review PDFs to keep or move unwanted ones to a local .trash directory.
# - Default (rename mode):
#     * No args: operate on scan*.pdf / Scan*.pdf in current directory
#     * Args: treat them as input PDF files
#     * Uses pdftotext + YAML rules to auto-select a naming template
#     * Prompts user with a prefilled template (readline-enabled)
# - Review mode (-r / --review):
#     * No args: operate on *.pdf / *.PDF in current directory
#     * Args: treat them as input PDF files
#     * Displays full first page and lets user press Enter (keep), D (trash), q (quit)
#

# --- determine config file paths ----------------------------------------------
SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
CONFIG_LOCAL="$SCRIPT_DIR/mv-pdf.yaml"
CONFIG_USER="$HOME/.config/mv-pdf.yaml"

# --- usage / help -------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] [FILE ...]

Interactively rename scanned PDF files based on their text content, or review
PDFs one by one to keep or move them to a local .trash directory.

Modes:
  Rename mode (default):
    Extracts text from each PDF, matches it against YAML pattern rules to
    suggest a standardized filename, previews the top half of the first page
    in the terminal, and prompts for confirmation or editing before renaming.

  Review mode (-r, --review):
    Displays each PDF page in the terminal so you can navigate pages, rotate
    the preview if sideways, and decide whether to keep the file or move it to
    a .trash/ directory alongside the file.
    Does not require a YAML config file, yq, or pdftotext.

Arguments:
  FILE ...          PDF file(s) to process (directories are not accepted; use
                    globs like 'blue/*.pdf').
                    If omitted:
                      - Rename mode: scan*.pdf and Scan*.pdf in current dir
                      - Review mode: *.pdf and *.PDF in current dir

Options:
  -r, --review      Review PDFs interactively (keep or move to .trash/).
  -h, --help        Display this help message and exit.

Configuration (rename mode):
  Searches for pattern rules in order:
    1. $CONFIG_LOCAL
    2. $CONFIG_USER

Interactive Controls:
  Rename mode:
    Enter             Confirm the suggested or edited filename
    Ctrl-U Ctrl-D     Skip the current file
    Up / Down         Browse previous rename history (~/.mv-pdf-history)

  Review mode (-r, --review):
    Enter             Keep the file and move to the next PDF
    d / D             Move the file to <file-dir>/.trash/
    n / Right Arrow   Next page
    p / Left Arrow    Previous page
    r / R             Rotate preview 90° clockwise / counter-clockwise
    q                 Quit early and show summary
EOF
}

# --- check dependencies -------------------------------------------------------
check_deps() {
    local missing=()
    local dep
    for dep in "$@"; do
        if ! command -v "$dep" >/dev/null 2>&1; then
            missing+=("$dep")
        fi
    done

    if [[ ${#missing[@]} -gt 0 ]]; then
        echo "Error: Missing required command(s):" >&2
        for dep in "${missing[@]}"; do
            echo "  - $dep" >&2
        done
        echo "Please install the missing prerequisite(s) and try again." >&2
        exit 1
    fi
}

# --- extract text from PDF ----------------------------------------------------
extract_text() {
    local file="$1"
    local tmp
    tmp=$(mktemp)

    pdftotext -layout "$file" "$tmp"
    tr '[:upper:]' '[:lower:]' < "$tmp"
    rm "$tmp"
}

# --- find matching template ---------------------------------------------------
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

# --- move file to <file-dir>/.trash/ without overwriting ----------------------
trash_file() {
    local file="$1"
    local file_dir filename trash_dir stem ext target
    file_dir=$(dirname -- "$file")
    filename=$(basename -- "$file")
    trash_dir="${file_dir}/.trash"

    mkdir -p -- "$trash_dir"

    target="${trash_dir}/${filename}"
    if [[ -e "$target" ]]; then
        if [[ "$filename" == *.* ]]; then
            stem="${filename%.*}"
            ext=".${filename##*.}"
        else
            stem="$filename"
            ext=""
        fi

        local i=1 candidate
        while :; do
            candidate=$(printf '%s/%s-%03d%s' "$trash_dir" "$stem" "$i" "$ext")
            if [[ ! -e "$candidate" ]]; then
                target="$candidate"
                break
            fi
            ((i++))
        done
    fi

    mv -v -- "$file" "$target"
}

# --- get PDF page count -------------------------------------------------------
get_page_count() {
    local file="$1"
    local pages
    pages=$(pdfinfo "$file" 2>/dev/null | awk '/^Pages:/ {print $2; exit}')
    if [[ "$pages" =~ ^[0-9]+$ ]] && [[ "$pages" -gt 0 ]]; then
        echo "$pages"
    else
        echo "1"
    fi
}

# --- render a single PDF page for review (with optional preview rotation) -----
render_review_page() {
    local file="$1"
    local page="$2"
    local rotation="$3"

    if [[ "$rotation" -eq 0 ]]; then
        pdftoppm -f "$page" -l "$page" -png "$file" | timg -
    else
        pdftoppm -f "$page" -l "$page" -png "$file" | magick - -rotate "$rotation" png:- | timg -
    fi
}

# --- review mode loop ---------------------------------------------------------
run_review() {
    local files=("$@")
    local total=${#files[@]}
    local index=0
    local kept=0
    local trashed=0
    local quit_requested=false
    local file info total_pages page rotation needs_render rot_label key seq

    for file in "${files[@]}"; do
        ((index++))
        info=$(ls -lh -- "$file" | awk '{print $5, $6, $7, $8}')
        total_pages=$(get_page_count "$file")
        page=1
        rotation=0
        needs_render=true

        while true; do
            if $needs_render; then
                clear 2>/dev/null || true
                render_review_page "$file" "$page" "$rotation"

                rot_label=""
                if [[ "$rotation" -ne 0 ]]; then
                    rot_label=" [Rot ${rotation}°]"
                fi
                echo "[${index}/${total}] File: ${file} (${info}) [Page ${page}/${total_pages}]${rot_label}"
                echo "  [Enter] Keep   [d/D] Move to .trash   [n/p] Page   [r/R] Rotate   [q] Quit"
                needs_render=false
            fi

            if ! IFS= read -rsn1 key; then
                quit_requested=true
                break
            fi

            if [[ -z "$key" || "$key" == $'\r' ]]; then
                ((kept++))
                break
            elif [[ "$key" == "d" || "$key" == "D" ]]; then
                trash_file "$file"
                ((trashed++))
                break
            elif [[ "$key" == "n" ]]; then
                if [[ "$page" -lt "$total_pages" ]]; then
                    ((page++))
                    needs_render=true
                fi
            elif [[ "$key" == "p" ]]; then
                if [[ "$page" -gt 1 ]]; then
                    ((page--))
                    needs_render=true
                fi
            elif [[ "$key" == "r" ]]; then
                rotation=$(((rotation + 90) % 360))
                needs_render=true
            elif [[ "$key" == "R" ]]; then
                rotation=$(((rotation + 270) % 360))
                needs_render=true
            elif [[ "$key" == $'\e' ]]; then
                seq=""
                IFS= read -rsn2 -t 0.05 seq || true
                if [[ "$seq" == "[C" && "$page" -lt "$total_pages" ]]; then
                    ((page++))
                    needs_render=true
                elif [[ "$seq" == "[D" && "$page" -gt 1 ]]; then
                    ((page--))
                    needs_render=true
                fi
            elif [[ "$key" == "q" ]]; then
                quit_requested=true
                break
            fi
        done

        if $quit_requested; then
            break
        fi
    done

    local remaining=$((total - kept - trashed))
    echo "Review complete: Kept ${kept}, Moved to .trash ${trashed}, Remaining ${remaining}."
}

# --- rename mode loop ---------------------------------------------------------
run_rename() {
    local files=("$@")
    local file text template newname base_name target i suffix candidate

    for file in "${files[@]}"; do
        clear 2>/dev/null || true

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
}

# --- main entrypoint ----------------------------------------------------------
main() {
    local mode="rename"
    local raw_args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                usage
                exit 0
                ;;
            -r|--review)
                mode="review"
                shift
                ;;
            --)
                shift
                raw_args+=("$@")
                break
                ;;
            -*)
                echo "Error: Unknown option '$1'" >&2
                echo "Try '$(basename "$0") --help' for more information." >&2
                exit 1
                ;;
            *)
                raw_args+=("$1")
                shift
                ;;
        esac
    done

    # Check all required dependencies for the selected mode up front
    if [[ "$mode" == "review" ]]; then
        check_deps pdftoppm pdfinfo magick timg
    else
        check_deps pdftotext yq timg magick pdftoppm
    fi

    # Reject directory arguments
    local arg
    for arg in "${raw_args[@]}"; do
        if [[ -d "$arg" ]]; then
            echo "Error: '$arg' is a directory. Please pass PDF files instead (e.g. '${arg%/}/*.pdf')." >&2
            exit 1
        fi
    done

    # Rename-mode configuration and history
    if [[ "$mode" == "rename" ]]; then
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
    fi

    # Collect target PDF files
    local files=()
    shopt -s nullglob
    if [[ ${#raw_args[@]} -eq 0 ]]; then
        if [[ "$mode" == "review" ]]; then
            raw_args=(*.pdf *.PDF)
        else
            raw_args=(scan*.pdf Scan*.pdf)
        fi
    fi
    shopt -u nullglob

    for arg in "${raw_args[@]}"; do
        if [[ -f "$arg" ]]; then
            files+=("$arg")
        else
            echo "Warning: File not found, skipping: $arg" >&2
        fi
    done

    if [[ ${#files[@]} -eq 0 ]]; then
        echo "No matching PDF files found."
        exit 0
    fi

    if [[ "$mode" == "review" ]]; then
        run_review "${files[@]}"
    else
        run_rename "${files[@]}"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi

# set +x
# exec 3>&-
