#!/usr/bin/env bash
set -u

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
REPO_ROOT=$( cd -- "$SCRIPT_DIR/.." &> /dev/null && pwd )
MV_PDF="$REPO_ROOT/mv-pdf.sh"

TESTS_RUN=0
TESTS_FAILED=0

TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT

pass() {
    ((TESTS_RUN++))
    echo "PASS: $1"
}

fail() {
    ((TESTS_RUN++))
    ((TESTS_FAILED++))
    echo "FAIL: $1" >&2
    if [[ $# -gt 1 ]]; then
        echo "  $2" >&2
    fi
}

assert_eq() {
    local expected="$1"
    local actual="$2"
    local msg="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$msg"
    else
        fail "$msg" "expected='$expected' actual='$actual'"
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local msg="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        pass "$msg"
    else
        fail "$msg" "expected output to contain '$needle', got: $haystack"
    fi
}

assert_file_exists() {
    local path="$1"
    local msg="$2"
    if [[ -f "$path" ]]; then
        pass "$msg"
    else
        fail "$msg" "expected file to exist: $path"
    fi
}

assert_file_missing() {
    local path="$1"
    local msg="$2"
    if [[ ! -e "$path" ]]; then
        pass "$msg"
    else
        fail "$msg" "expected path NOT to exist: $path"
    fi
}

# Create a directory containing executable stubs for specified commands
make_stubs() {
    local bin_dir="$1"
    shift
    mkdir -p "$bin_dir"
    local cmd
    for cmd in "$@"; do
        case "$cmd" in
            pdftoppm)
                cat <<'EOF' > "$bin_dir/pdftoppm"
#!/usr/bin/env bash
printf 'pdftoppm %s' "$*"
EOF
                ;;
            pdfinfo)
                cat <<'EOF' > "$bin_dir/pdfinfo"
#!/usr/bin/env bash
echo "Pages:          ${TEST_PDF_PAGES:-1}"
EOF
                ;;
            timg)
                cat <<'EOF' > "$bin_dir/timg"
#!/usr/bin/env bash
data=$(cat)
if [[ -n "${TEST_RENDER_LOG:-}" ]]; then
    echo "$data" >> "$TEST_RENDER_LOG"
fi
printf '[timg preview]\n'
EOF
                ;;
            magick)
                cat <<'EOF' > "$bin_dir/magick"
#!/usr/bin/env bash
data=$(cat)
printf '%s | magick %s' "$data" "$*"
EOF
                ;;
            pdftotext)
                cat <<'EOF' > "$bin_dir/pdftotext"
#!/usr/bin/env bash
# pdftotext -layout <input> <output>
cp "$2" "$3"
EOF
                ;;
            yq)
                cat <<'EOF' > "$bin_dir/yq"
#!/usr/bin/env bash
# Minimal yq stub supporting the queries used by mv-pdf.sh
query="$1"
case "$query" in
    '.patterns | length')
        echo "2"
        ;;
    '.patterns[0].match[]')
        printf 'duke energy\namount due\n'
        ;;
    '.patterns[0].template')
        echo 'duke-bill-{{yyyy-mm}}'
        ;;
    '.patterns[1].match[]')
        printf 'DMEMSE01VIEW\n'
        ;;
    '.patterns[1].template')
        echo 'anthem-eob-{{yyyy-mm}}'
        ;;
    '.defaults.template')
        echo 'bill-{{yyyy-mm}}'
        ;;
    *)
        exit 1
        ;;
esac
EOF
                ;;
        esac
        chmod +x "$bin_dir/$cmd"
    done
}

# Build a minimal restricted PATH with only system utilities needed by bash scripts
make_clean_sysbin() {
    local sys_dir="$1"
    mkdir -p "$sys_dir"
    local util path
    for util in bash dirname basename mkdir mv rm mktemp tr grep date ls awk cat clear printf cp; do
        path=$(command -v "$util" 2>/dev/null || true)
        if [[ -n "$path" ]]; then
            ln -sf "$path" "$sys_dir/$util"
        fi
    done
}

# ------------------------------------------------------------------------------
# 1. Syntax check
# ------------------------------------------------------------------------------
if bash -n "$MV_PDF"; then
    pass "bash -n syntax check"
else
    fail "bash -n syntax check"
fi

# ------------------------------------------------------------------------------
# 2. Help flags & unknown option handling
# ------------------------------------------------------------------------------
out=$(bash "$MV_PDF" -h 2>&1)
rc=$?
assert_eq "0" "$rc" "-h exits 0"
assert_contains "$out" "Keep the file untouched" "-h documents Enter=Keep"
assert_contains "$out" "Accept the suggested filename" "-h documents a=Accept"
assert_contains "$out" ".trash/" "-h documents .trash/"

out=$(bash "$MV_PDF" --help 2>&1)
rc=$?
assert_eq "0" "$rc" "--help exits 0"

out=$(bash "$MV_PDF" --not-a-flag 2>&1)
rc=$?
assert_eq "1" "$rc" "unknown flag exits 1"
assert_contains "$out" "Unknown option '--not-a-flag'" "unknown flag reports option name"

# ------------------------------------------------------------------------------
# 3. All-at-once dependency check
# ------------------------------------------------------------------------------
CLEAN_BIN="$TMP_ROOT/clean_bin"
make_clean_sysbin "$CLEAN_BIN"

out=$(PATH="$CLEAN_BIN" bash "$MV_PDF" 2>&1)
rc=$?
assert_eq "1" "$rc" "exits 1 when dependencies missing"
assert_contains "$out" "- pdftotext" "dep check lists pdftotext"
assert_contains "$out" "- yq" "dep check lists yq"
assert_contains "$out" "- pdftoppm" "dep check lists pdftoppm"
assert_contains "$out" "- pdfinfo" "dep check lists pdfinfo"
assert_contains "$out" "- magick" "dep check lists magick"
assert_contains "$out" "- timg" "dep check lists timg"

# ------------------------------------------------------------------------------
# 4. Directory arguments are rejected
# ------------------------------------------------------------------------------
STUBS_ALL="$TMP_ROOT/stubs_all"
make_stubs "$STUBS_ALL" pdftoppm pdfinfo timg magick pdftotext yq
TEST_DIR="$TMP_ROOT/dir_reject"
mkdir -p "$TEST_DIR/blue"

out=$(PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$TEST_DIR/home" bash "$MV_PDF" "$TEST_DIR/blue" 2>&1)
rc=$?
assert_eq "1" "$rc" "rejects directory argument"
assert_contains "$out" "is a directory" "directory error mentions directory"

# ------------------------------------------------------------------------------
# 5. Subfolder paths (blue/scan*.pdf): Enter keep, d/D trash, ignore bad keys, .trash collisions, quit
# ------------------------------------------------------------------------------
TRASH_WORK="$TMP_ROOT/trash_work"
mkdir -p "$TRASH_WORK/blue/.trash" "$TRASH_WORK/home"
printf 'pdf1' > "$TRASH_WORK/blue/scan01.pdf"
printf 'pdf2' > "$TRASH_WORK/blue/scan02.pdf"
printf 'pdf3' > "$TRASH_WORK/blue/scan03.PDF"
printf 'pdf4' > "$TRASH_WORK/blue/scan04.pdf"
# Pre-existing files in blue/.trash to verify collision suffixing & extension preservation
printf 'old2' > "$TRASH_WORK/blue/.trash/scan02.pdf"
printf 'old3' > "$TRASH_WORK/blue/.trash/scan03.PDF"

# Keys:
#  - scan01.pdf: 'x' (ignored), 'z' (ignored), Enter (keep)
#  - scan02.pdf: 'd' (lowercase trash -> blue/.trash/scan02-001.pdf)
#  - scan03.PDF: 'D' (uppercase trash -> blue/.trash/scan03-001.PDF)
#  - scan04.pdf: 'q' (quit early -> Remaining 1)
out=$(cd "$TRASH_WORK" && PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$TRASH_WORK/home" \
    bash "$MV_PDF" blue/scan01.pdf blue/scan02.pdf blue/scan03.PDF blue/scan04.pdf \
    < <(printf 'xz\ndDq') 2>&1)
rc=$?
assert_eq "0" "$rc" "subfolder trash test exits 0"
assert_file_exists "$TRASH_WORK/blue/scan01.pdf" "scan01.pdf kept after ignored keys + Enter"
assert_file_missing "$TRASH_WORK/blue/scan02.pdf" "scan02.pdf moved out of blue/ via lowercase d"
assert_file_exists "$TRASH_WORK/blue/.trash/scan02.pdf" "existing blue/.trash/scan02.pdf preserved"
assert_file_exists "$TRASH_WORK/blue/.trash/scan02-001.pdf" "scan02.pdf trashed with -001 suffix into blue/.trash/"
assert_file_missing "$TRASH_WORK/blue/scan03.PDF" "scan03.PDF moved out of blue/ via uppercase D"
assert_file_exists "$TRASH_WORK/blue/.trash/scan03-001.PDF" "scan03.PDF preserves uppercase .PDF extension in .trash/"
assert_file_exists "$TRASH_WORK/blue/scan04.pdf" "scan04.pdf untouched after quit"
assert_file_missing "$TRASH_WORK/.trash" "root .trash not created when trashing blue/*"
assert_contains "$out" "Done: Kept 1, Renamed 0, Moved to .trash 2, Remaining 1." "subfolder summary counts match"

# Default glob skips .trash/
out=$(cd "$TRASH_WORK/blue" && PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$TRASH_WORK/home" \
    bash "$MV_PDF" < <(printf '\n\n') 2>&1)
rc=$?
assert_eq "0" "$rc" "default glob exits 0"
assert_contains "$out" "Done: Kept 2, Renamed 0, Moved to .trash 0, Remaining 0." "default glob finds only top-level PDFs (ignores .trash)"

# ------------------------------------------------------------------------------
# 6. Multi-page navigation (n/p/arrows) & preview rotation (r/R)
# ------------------------------------------------------------------------------
NAV_WORK="$TMP_ROOT/nav_work"
mkdir -p "$NAV_WORK/work" "$NAV_WORK/home"
printf 'ORIGINAL_PDF_1' > "$NAV_WORK/work/multi1.pdf"
printf 'ORIGINAL_PDF_2' > "$NAV_WORK/work/multi2.pdf"
RENDER_LOG="$NAV_WORK/render.log"

# On multi1.pdf (3 pages):
#   initial: page 1, rot 0
#   'p'    : clamped at page 1 (no re-render)
#   'n'    : page 2, rot 0
#   'r'    : page 2, rot 90
#   '\e[C' : Right arrow -> page 3, rot 90 (rotation preserved across pages)
#   'n'    : clamped at page 3 (no re-render)
#   'R'    : page 3, rot 0 (back to unrotated -> no magick call)
#   'R'    : page 3, rot 270
#   '\e[D' : Left arrow -> page 2, rot 270
#   '\n'   : keep multi1.pdf
# On multi2.pdf (3 pages):
#   initial: resets to page 1, rot 0
#   '\n'   : keep multi2.pdf
out=$(cd "$NAV_WORK/work" && PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$NAV_WORK/home" \
    TEST_PDF_PAGES=3 TEST_RENDER_LOG="$RENDER_LOG" \
    bash "$MV_PDF" multi1.pdf multi2.pdf \
    < <(printf 'pnr\033[CnRR\033[D\n\n') 2>&1)
rc=$?
assert_eq "0" "$rc" "page navigation & rotation exits 0"
assert_contains "$out" "[Page 2/3] [Rot 90°]" "status shows page 2/3 and 90° rotation"
assert_contains "$out" "[Page 3/3] [Rot 270°]" "status shows page 3/3 and 270° rotation"
assert_contains "$out" "Done: Kept 2, Renamed 0, Moved to .trash 0, Remaining 0." "both multi-page PDFs kept"
assert_eq "ORIGINAL_PDF_1" "$(cat "$NAV_WORK/work/multi1.pdf")" "preview rotation does not modify PDF file on disk"

expected_log=$(cat <<'EOF'
pdftoppm -f 1 -l 1 -png multi1.pdf
pdftoppm -f 2 -l 2 -png multi1.pdf
pdftoppm -f 2 -l 2 -png multi1.pdf | magick - -rotate 90 png:-
pdftoppm -f 3 -l 3 -png multi1.pdf | magick - -rotate 90 png:-
pdftoppm -f 3 -l 3 -png multi1.pdf
pdftoppm -f 3 -l 3 -png multi1.pdf | magick - -rotate 270 png:-
pdftoppm -f 2 -l 2 -png multi1.pdf | magick - -rotate 270 png:-
pdftoppm -f 1 -l 1 -png multi2.pdf
EOF
)
assert_eq "$expected_log" "$(cat "$RENDER_LOG")" "exact sequence of page renders, clamping, rotation, and reset across files"

# ------------------------------------------------------------------------------
# 7. Rename flow: find_template, a=Accept, e=Edit, self-collision, collisions, history
# ------------------------------------------------------------------------------
# 7a. Unit test find_template by sourcing mv-pdf.sh
# shellcheck source=../mv-pdf.sh
source "$MV_PDF"
CONFIG="$TMP_ROOT/dummy.yaml"
touch "$CONFIG"
YYYY_MM=$(date +"%Y-%m")

tmpl=$(PATH="$STUBS_ALL:$CLEAN_BIN" find_template "duke energy bill amount due")
assert_eq "duke-bill-${YYYY_MM}" "$tmpl" "find_template matches YAML pattern rule"

tmpl=$(PATH="$STUBS_ALL:$CLEAN_BIN" find_template "header #dmemse01view# footer")
assert_eq "anthem-eob-${YYYY_MM}" "$tmpl" "find_template matches uppercase YAML pattern case-insensitively"

tmpl=$(PATH="$STUBS_ALL:$CLEAN_BIN" find_template "unrelated text")
assert_eq "bill-${YYYY_MM}" "$tmpl" "find_template falls back to default template"

# 7b. End-to-end unified mode: default *.pdf/*.PDF, self-collision, a accept, e edit + collisions,
#     Enter keep, d trash, q quit, history cap (30) & dedup
REN_WORK="$TMP_ROOT/rename_work"
mkdir -p "$REN_WORK/work" "$REN_WORK/home"
cp "$MV_PDF" "$REN_WORK/mv-pdf.sh"
touch "$REN_WORK/mv-pdf.yaml"
REN_RENDER_LOG="$REN_WORK/render.log"

# Pre-seed history with 35 entries
for i in $(seq 1 35); do
    echo "old-entry-${i}" >> "$REN_WORK/home/.mv-pdf-history"
done

# Files discovered by default *.pdf *.PDF glob (sorted):
#   1. 01-already.pdf -> edit with same name ("01-already") -> self-collision no-op (Kept)
#   2. 02-accept.pdf  -> flip page (n), rotate (r), press 'a' -> renamed to duke-bill-YYYY-MM.pdf
#   3. 03-edit.pdf    -> press 'e', enter "custom-doc.pdf" -> collides with custom-doc.pdf -> custom-doc-001.pdf
#   4. 04-keep.pdf    -> press Enter -> kept untouched
#   5. 05-trash.pdf   -> press 'd' -> moved to .trash/05-trash.pdf
#   6. 06-quit.pdf    -> press 'q' -> quit early (Remaining 3 including custom-doc.pdf and 07-upper.PDF)
#   7. custom-doc.pdf -> pre-existing collision target
#   8. 07-upper.PDF   -> uppercase PDF discovered by default *.PDF glob
printf 'duke energy amount due' > "$REN_WORK/work/01-already.pdf"
printf 'duke energy amount due' > "$REN_WORK/work/02-accept.pdf"
printf 'other doc' > "$REN_WORK/work/03-edit.pdf"
printf 'keep me' > "$REN_WORK/work/04-keep.pdf"
printf 'trash me' > "$REN_WORK/work/05-trash.pdf"
printf 'quit here' > "$REN_WORK/work/06-quit.pdf"
printf 'existing' > "$REN_WORK/work/custom-doc.pdf"
printf 'upper ext' > "$REN_WORK/work/07-upper.PDF"

out=$(cd "$REN_WORK/work" && PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$REN_WORK/home" \
    TEST_PDF_PAGES=2 TEST_RENDER_LOG="$REN_RENDER_LOG" \
    bash "$REN_WORK/mv-pdf.sh" \
    < <(printf 'e01-already\nnraecustom-doc.pdf\n\ndq') 2>&1)
rc=$?
assert_eq "0" "$rc" "unified mode end-to-end test exits 0"
assert_file_exists "$REN_WORK/work/01-already.pdf" "self-collision keeps 01-already.pdf in place"
assert_file_missing "$REN_WORK/work/01-already-001.pdf" "self-collision does not create -001 suffix"
assert_contains "$out" "Already named: 01-already.pdf" "self-collision prints Already named message"
assert_file_missing "$REN_WORK/work/02-accept.pdf" "02-accept.pdf renamed on a"
assert_file_exists "$REN_WORK/work/duke-bill-${YYYY_MM}.pdf" "02-accept.pdf renamed to suggested YAML template"
assert_file_missing "$REN_WORK/work/03-edit.pdf" "03-edit.pdf renamed via edit"
assert_file_exists "$REN_WORK/work/custom-doc-001.pdf" "collision suffix -001 applied when editing name"
assert_file_exists "$REN_WORK/work/04-keep.pdf" "04-keep.pdf kept untouched on Enter"
assert_file_missing "$REN_WORK/work/05-trash.pdf" "05-trash.pdf moved out of work dir on d"
assert_file_exists "$REN_WORK/work/.trash/05-trash.pdf" "05-trash.pdf moved into .trash/"
assert_file_exists "$REN_WORK/work/06-quit.pdf" "06-quit.pdf untouched after q"
assert_file_exists "$REN_WORK/work/07-upper.PDF" "07-upper.PDF untouched after q"
assert_contains "$out" "Done: Kept 2, Renamed 2, Moved to .trash 1, Remaining 3." "unified mode summary counts match"

expected_ren_log=$(cat <<'EOF'
pdftoppm -f 1 -l 1 -png 01-already.pdf
pdftoppm -f 1 -l 1 -png 02-accept.pdf
pdftoppm -f 2 -l 2 -png 02-accept.pdf
pdftoppm -f 2 -l 2 -png 02-accept.pdf | magick - -rotate 90 png:-
pdftoppm -f 1 -l 1 -png 03-edit.pdf
pdftoppm -f 1 -l 1 -png 04-keep.pdf
pdftoppm -f 1 -l 1 -png 05-trash.pdf
pdftoppm -f 1 -l 1 -png 06-quit.pdf
EOF
)
assert_eq "$expected_ren_log" "$(cat "$REN_RENDER_LOG")" "renders full pages (no crop) with page nav + rotation before rename"

hist_lines=$(wc -l < "$REN_WORK/home/.mv-pdf-history")
if [[ "$hist_lines" -le 30 ]]; then
    pass "history file bounded to <= 30 lines (actual: $hist_lines)"
else
    fail "history file exceeded 30 lines" "actual: $hist_lines"
fi

# Verify duplicate entry deduplication explicitly
REN_DEDUP="$TMP_ROOT/rename_dedup"
mkdir -p "$REN_DEDUP/work" "$REN_DEDUP/home"
cp "$MV_PDF" "$REN_DEDUP/mv-pdf.sh"
touch "$REN_DEDUP/mv-pdf.yaml"
printf 'same-name\nother-name\n' > "$REN_DEDUP/home/.mv-pdf-history"
printf 'doc1' > "$REN_DEDUP/work/a.pdf"
printf 'doc2' > "$REN_DEDUP/work/b.pdf"
out=$(cd "$REN_DEDUP/work" && PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$REN_DEDUP/home" \
    bash "$REN_DEDUP/mv-pdf.sh" < <(printf 'esame-name\nesame-name\n') 2>&1)
assert_eq "1" "$(grep -cx 'same-name' "$REN_DEDUP/home/.mv-pdf-history")" "history file deduplicates repeated 'same-name' entry"

# ------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------
echo "----------------------------------------"
echo "Ran ${TESTS_RUN} test(s), ${TESTS_FAILED} failed."
if [[ "$TESTS_FAILED" -gt 0 ]]; then
    exit 1
fi
exit 0
