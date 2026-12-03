#!/usr/bin/env bash

# Enable tracing every step of the script
# LOG=./trace.log
# exec 3> "$LOG"                         # open FD 3 for trace output
# export BASH_XTRACEFD=3                 # send xtrace to FD 3
# export PS4='+ $(date "+%Y-%m-%d %H:%M:%S")\t${BASH_SOURCE}:${LINENO}: ' 
# set -x                                 # start tracing


# mv-pdf.sh
# Interactively preview, rename, or triage PDF files in the terminal.
# - No args: operate on *.pdf / *.PDF in current directory
# - Args: treat them as input PDF files (directories rejected)
# - Uses pdftotext + YAML rules to suggest a standardized filename
# - Full-page preview with Enter (keep), a (accept rename), e (edit name),
#   d/D (move to .trash/), n/p or arrows (page nav), r/R (rotate), q (quit)
#

# --- determine config file paths ----------------------------------------------
SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
CONFIG_LOCAL="$SCRIPT_DIR/mv-pdf.yaml"
CONFIG_USER="$HOME/.config/mv-pdf.yaml"

# --- usage / help -------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS] [FILE ...]

Interactively preview PDF files in the terminal to keep them, rename them
based on their text content, or move unwanted ones to a local .trash/ folder.

Extracts text from each PDF, matches it against YAML pattern rules to suggest
a standardized filename, and displays a full-page terminal preview with page
navigation, preview rotation, and single-key controls.

Arguments:
  FILE ...          PDF file(s) to process (directories are not accepted; use
                    globs like 'blue/*.pdf').
                    If omitted, processes all *.pdf and *.PDF files in the
                    current directory.

Options:
  -h, --help        Display this help message and exit.

Configuration:
  Searches for pattern rules in order:
    1. $CONFIG_LOCAL
    2. $CONFIG_USER

Interactive Controls:
  Enter             Keep the file untouched and move to the next PDF
  a                 Accept the suggested filename and rename
  e                 Edit filename (readline prompt with ~/.mv-pdf-history)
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
            if ! grep -qi -- "$pat" <<< "$text"; then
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

# --- rename file with collision handling and history recording ----------------
# Returns 0 if renamed, 2 if already at target path (no-op).
rename_file() {
    local file="$1"
    local newname="$2"
    local base_name target i suffix candidate

    history -s "$newname"        # push into session history
    history -w "$HISTFILE"       # write bounded history to disk

    # Normalize newname: strip trailing .pdf if user included it
    if [[ "${newname,,}" == *.pdf ]]; then
        base_name="${newname%.*}"
    else
        base_name="$newname"
    fi

    target="${base_name}.pdf"

    # Skip if the file is already at the exact target path
    if [[ -e "$target" && "$file" -ef "$target" ]]; then
        echo "Already named: $target"
        return 2
    fi

    # If target exists (a different file), find next available -NNN suffix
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

    echo "Renaming to: $target"
    mv -v -- "$file" "$target"
    return 0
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

# --- render a single full PDF page (with optional preview rotation) -----------
render_page() {
    local file="$1"
    local page="$2"
    local rotation="$3"

    if [[ "$rotation" -eq 0 ]]; then
        pdftoppm -f "$page" -l "$page" -png "$file" | timg -
    else
        pdftoppm -f "$page" -l "$page" -png "$file" | magick - -rotate "$rotation" png:- | timg -
    fi
}

# --- interactive loop ---------------------------------------------------------
run_interactive() {
    local files=("$@")
    local total=${#files[@]}
    local index=0
    local kept=0
    local renamed=0
    local trashed=0
    local quit_requested=false
    local file info total_pages page rotation needs_render rot_label key seq
    local text template newname rc

    for file in "${files[@]}"; do
        ((index++))
        info=$(ls -lh -- "$file" | awk '{print $5, $6, $7, $8}')
        total_pages=$(get_page_count "$file")
        text=$(extract_text "$file")
        template=$(find_template "$text")

        page=1
        rotation=0
        needs_render=true

        while true; do
            if $needs_render; then
                clear 2>/dev/null || true
                render_page "$file" "$page" "$rotation"

                rot_label=""
                if [[ "$rotation" -ne 0 ]]; then
                    rot_label=" [Rot ${rotation}°]"
                fi
                echo "[${index}/${total}] File: ${file} (${info}) [Page ${page}/${total_pages}]${rot_label}"
                echo "  Suggested: ${template}.pdf"
                echo "  [Enter] Keep   [a] Accept   [e] Edit   [d/D] Trash   [n/p] Page   [r/R] Rotate   [q] Quit"
                needs_render=false
            fi

            if ! IFS= read -rsn1 key; then
                quit_requested=true
                break
            fi

            if [[ -z "$key" || "$key" == $'\r' ]]; then
                ((kept++))
                break
            elif [[ "$key" == "a" ]]; then
                rc=0
                rename_file "$file" "$template" || rc=$?
                if [[ "$rc" -eq 0 ]]; then
                    ((renamed++))
                else
                    ((kept++))
                fi
                break
            elif [[ "$key" == "e" ]]; then
                echo "  Enter new name (issuer-type-yyyy-mm, Ctrl-D to cancel):"
                if read -e -i "$template" newname; then
                    if [[ -n "$newname" ]]; then
                        rc=0
                        rename_file "$file" "$newname" || rc=$?
                        if [[ "$rc" -eq 0 ]]; then
                            ((renamed++))
                        else
                            ((kept++))
                        fi
                        break
                    fi
                else
                    echo
                    echo "Edit cancelled."
                fi
                needs_render=true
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

    local remaining=$((total - kept - renamed - trashed))
    echo "Done: Kept ${kept}, Renamed ${renamed}, Moved to .trash ${trashed}, Remaining ${remaining}."
}

# --- main entrypoint ----------------------------------------------------------
main() {
    local raw_args=()

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                usage
                exit 0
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

    # Check all required dependencies up front
    check_deps pdftotext yq pdftoppm pdfinfo magick timg

    # Reject directory arguments
    local arg
    for arg in "${raw_args[@]}"; do
        if [[ -d "$arg" ]]; then
            echo "Error: '$arg' is a directory. Please pass PDF files instead (e.g. '${arg%/}/*.pdf')." >&2
            exit 1
        fi
    done

    # Configuration and history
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

    # Collect target PDF files (default: all *.pdf and *.PDF in current dir)
    local files=()
    shopt -s nullglob
    if [[ ${#raw_args[@]} -eq 0 ]]; then
        raw_args=(*.pdf *.PDF)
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

    run_interactive "${files[@]}"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi

# set +x
# exec 3>&-
