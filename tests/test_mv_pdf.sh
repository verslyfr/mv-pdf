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
        echo "1"
        ;;
    '.patterns[0].match[]')
        printf 'duke energy\namount due\n'
        ;;
    '.patterns[0].template')
        echo 'duke-bill-{{yyyy-mm}}'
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
# (excluding any of pdftotext, yq, timg, magick, pdftoppm)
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
assert_contains "$out" "--review" "-h documents --review"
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

# Rename mode missing all 5 dependencies -> lists all 5 in one error
out=$(PATH="$CLEAN_BIN" bash "$MV_PDF" 2>&1)
rc=$?
assert_eq "1" "$rc" "rename mode exits 1 when dependencies missing"
assert_contains "$out" "- pdftotext" "rename dep check lists pdftotext"
assert_contains "$out" "- yq" "rename dep check lists yq"
assert_contains "$out" "- timg" "rename dep check lists timg"
assert_contains "$out" "- magick" "rename dep check lists magick"
assert_contains "$out" "- pdftoppm" "rename dep check lists pdftoppm"

# Review mode missing dependencies -> lists pdftoppm, pdfinfo, magick, timg (NOT yq/pdftotext)
out=$(PATH="$CLEAN_BIN" bash "$MV_PDF" --review 2>&1)
rc=$?
assert_eq "1" "$rc" "review mode exits 1 when dependencies missing"
assert_contains "$out" "- pdftoppm" "review dep check lists pdftoppm"
assert_contains "$out" "- pdfinfo" "review dep check lists pdfinfo"
assert_contains "$out" "- magick" "review dep check lists magick"
assert_contains "$out" "- timg" "review dep check lists timg"
if [[ "$out" != *"- yq"* && "$out" != *"- pdftotext"* ]]; then
    pass "review dep check does not require yq or pdftotext"
else
    fail "review dep check should not require yq or pdftotext" "$out"
fi

# ------------------------------------------------------------------------------
# 4. Directory arguments are rejected
# ------------------------------------------------------------------------------
STUBS_ALL="$TMP_ROOT/stubs_all"
make_stubs "$STUBS_ALL" pdftoppm pdfinfo timg magick pdftotext yq
TEST_DIR="$TMP_ROOT/dir_reject"
mkdir -p "$TEST_DIR/blue"

out=$(PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$TEST_DIR/home" bash "$MV_PDF" -r "$TEST_DIR/blue" 2>&1)
rc=$?
assert_eq "1" "$rc" "review mode rejects directory argument"
assert_contains "$out" "is a directory" "review mode directory error mentions directory"

out=$(PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$TEST_DIR/home" bash "$MV_PDF" "$TEST_DIR/blue" 2>&1)
rc=$?
assert_eq "1" "$rc" "rename mode rejects directory argument"
assert_contains "$out" "is a directory" "rename mode directory error mentions directory"

# ------------------------------------------------------------------------------
# 5. Review mode works without mv-pdf.yaml, yq, or pdftotext
# ------------------------------------------------------------------------------
STUBS_REVIEW="$TMP_ROOT/stubs_review"
make_stubs "$STUBS_REVIEW" pdftoppm pdfinfo magick timg
ISOLATED_COPY="$TMP_ROOT/isolated_script"
mkdir -p "$ISOLATED_COPY/work" "$ISOLATED_COPY/home"
cp "$MV_PDF" "$ISOLATED_COPY/mv-pdf.sh"
printf 'pdf1' > "$ISOLATED_COPY/work/a.pdf"

out=$(cd "$ISOLATED_COPY/work" && PATH="$STUBS_REVIEW:$CLEAN_BIN" HOME="$ISOLATED_COPY/home" \
    bash "$ISOLATED_COPY/mv-pdf.sh" --review <<< $'\n' 2>&1)
rc=$?
assert_eq "0" "$rc" "review mode runs without mv-pdf.yaml, yq, or pdftotext"
assert_contains "$out" "Kept 1, Moved to .trash 0, Remaining 0." "review mode summary without yaml"
assert_file_exists "$ISOLATED_COPY/work/a.pdf" "a.pdf kept on Enter"

# ------------------------------------------------------------------------------
# 6. Review mode: subfolder path (blue/scan*.pdf), d/D trash, ignore bad keys, .trash collisions, quit
# ------------------------------------------------------------------------------
REV_WORK="$TMP_ROOT/review_work"
mkdir -p "$REV_WORK/blue/.trash" "$REV_WORK/home"
printf 'pdf1' > "$REV_WORK/blue/scan01.pdf"
printf 'pdf2' > "$REV_WORK/blue/scan02.pdf"
printf 'pdf3' > "$REV_WORK/blue/scan03.PDF"
printf 'pdf4' > "$REV_WORK/blue/scan04.pdf"
# Pre-existing files in blue/.trash to verify collision suffixing & extension preservation
printf 'old2' > "$REV_WORK/blue/.trash/scan02.pdf"
printf 'old3' > "$REV_WORK/blue/.trash/scan03.PDF"

# Keys:
#  - scan01.pdf: 'x' (ignored), 'z' (ignored), Enter (keep)
#  - scan02.pdf: 'd' (lowercase trash -> blue/.trash/scan02-001.pdf)
#  - scan03.PDF: 'D' (uppercase trash -> blue/.trash/scan03-001.PDF)
#  - scan04.pdf: 'q' (quit early -> Remaining 1)
out=$(cd "$REV_WORK" && PATH="$STUBS_REVIEW:$CLEAN_BIN" HOME="$REV_WORK/home" \
    bash "$MV_PDF" -r blue/scan01.pdf blue/scan02.pdf blue/scan03.PDF blue/scan04.pdf \
    < <(printf 'xz\ndDq') 2>&1)
rc=$?
assert_eq "0" "$rc" "review mode subfolder test exits 0"
assert_file_exists "$REV_WORK/blue/scan01.pdf" "scan01.pdf kept after ignored keys + Enter"
assert_file_missing "$REV_WORK/blue/scan02.pdf" "scan02.pdf moved out of blue/ via lowercase d"
assert_file_exists "$REV_WORK/blue/.trash/scan02.pdf" "existing blue/.trash/scan02.pdf preserved"
assert_file_exists "$REV_WORK/blue/.trash/scan02-001.pdf" "scan02.pdf trashed with -001 suffix into blue/.trash/"
assert_file_missing "$REV_WORK/blue/scan03.PDF" "scan03.PDF moved out of blue/ via uppercase D"
assert_file_exists "$REV_WORK/blue/.trash/scan03-001.PDF" "scan03.PDF preserves uppercase .PDF extension in .trash/"
assert_file_exists "$REV_WORK/blue/scan04.pdf" "scan04.pdf untouched after quit"
assert_file_missing "$REV_WORK/.trash" "root .trash not created when trashing blue/*"
assert_contains "$out" "Kept 1, Moved to .trash 2, Remaining 1." "review mode summary counts match"

# Default glob in review mode skips .trash/
out=$(cd "$REV_WORK/blue" && PATH="$STUBS_REVIEW:$CLEAN_BIN" HOME="$REV_WORK/home" \
    bash "$MV_PDF" -r < <(printf '\n\n') 2>&1)
rc=$?
assert_eq "0" "$rc" "review mode default glob exits 0"
assert_contains "$out" "Kept 2, Moved to .trash 0, Remaining 0." "review mode default glob finds only top-level PDFs (ignores .trash)"

# ------------------------------------------------------------------------------
# 6b. Review mode: multi-page navigation (n/p/arrows) & preview rotation (r/R)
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
out=$(cd "$NAV_WORK/work" && PATH="$STUBS_REVIEW:$CLEAN_BIN" HOME="$NAV_WORK/home" \
    TEST_PDF_PAGES=3 TEST_RENDER_LOG="$RENDER_LOG" \
    bash "$MV_PDF" -r multi1.pdf multi2.pdf \
    < <(printf 'pnr\033[CnRR\033[D\n\n') 2>&1)
rc=$?
assert_eq "0" "$rc" "review mode page navigation & rotation exits 0"
assert_contains "$out" "[Page 2/3] [Rot 90°]" "status shows page 2/3 and 90° rotation"
assert_contains "$out" "[Page 3/3] [Rot 270°]" "status shows page 3/3 and 270° rotation"
assert_contains "$out" "Kept 2, Moved to .trash 0, Remaining 0." "both multi-page PDFs kept"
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
actual_log=$(cat "$RENDER_LOG")
assert_eq "$expected_log" "$actual_log" "exact sequence of page renders, clamping, rotation, and reset across files"

# ------------------------------------------------------------------------------
# 7. Rename mode unit + regression tests (template matching, collisions, EOF skip, history)
# ------------------------------------------------------------------------------
# 7a. Unit test find_template by sourcing mv-pdf.sh
# shellcheck source=../mv-pdf.sh
source "$MV_PDF"
CONFIG="$TMP_ROOT/dummy.yaml"
touch "$CONFIG"
YYYY_MM=$(date +"%Y-%m")

tmpl=$(PATH="$STUBS_ALL:$CLEAN_BIN" find_template "duke energy bill amount due")
assert_eq "duke-bill-${YYYY_MM}" "$tmpl" "find_template matches YAML pattern rule"

tmpl=$(PATH="$STUBS_ALL:$CLEAN_BIN" find_template "unrelated text")
assert_eq "bill-${YYYY_MM}" "$tmpl" "find_template falls back to default template"

# 7b. End-to-end rename mode: rename, collision suffix, EOF skip, history cap (30) & dedup
REN_WORK="$TMP_ROOT/rename_work"
mkdir -p "$REN_WORK/work" "$REN_WORK/home"
cp "$MV_PDF" "$REN_WORK/mv-pdf.sh"
touch "$REN_WORK/mv-pdf.yaml"

# Pre-seed history with 35 entries including a duplicate target
for i in $(seq 1 35); do
    echo "old-entry-${i}" >> "$REN_WORK/home/.mv-pdf-history"
done
echo "custom-doc" >> "$REN_WORK/home/.mv-pdf-history"

printf 'duke energy amount due' > "$REN_WORK/work/scan01.pdf"
printf 'other doc' > "$REN_WORK/work/scan02.pdf"
printf 'skip me' > "$REN_WORK/work/scan03.pdf"
printf 'existing' > "$REN_WORK/work/custom-doc.pdf"

# Pipe 2 names then EOF (3rd file skipped via EOF)
out=$(cd "$REN_WORK/work" && PATH="$STUBS_ALL:$CLEAN_BIN" HOME="$REN_WORK/home" \
    bash "$REN_WORK/mv-pdf.sh" < <(printf 'custom-doc\ncustom-doc.pdf\n') 2>&1)
rc=$?
assert_eq "0" "$rc" "rename mode exits 0"
assert_file_missing "$REN_WORK/work/scan01.pdf" "scan01.pdf renamed"
assert_file_exists "$REN_WORK/work/custom-doc-001.pdf" "collision suffix -001 applied"
assert_file_missing "$REN_WORK/work/scan02.pdf" "scan02.pdf renamed (trailing .pdf stripped)"
assert_file_exists "$REN_WORK/work/custom-doc-002.pdf" "collision suffix -002 applied"
assert_file_exists "$REN_WORK/work/scan03.pdf" "scan03.pdf skipped on EOF"

hist_lines=$(wc -l < "$REN_WORK/home/.mv-pdf-history")
if [[ "$hist_lines" -le 30 ]]; then
    pass "history file bounded to <= 30 lines (actual: $hist_lines)"
else
    fail "history file exceeded 30 lines" "actual: $hist_lines"
fi

dup_count=$(grep -cx 'custom-doc' "$REN_WORK/home/.mv-pdf-history")
assert_eq "1" "$dup_count" "history file deduplicates repeated 'custom-doc' entry"

# ------------------------------------------------------------------------------
# Summary
# ------------------------------------------------------------------------------
echo "----------------------------------------"
echo "Ran ${TESTS_RUN} test(s), ${TESTS_FAILED} failed."
if [[ "$TESTS_FAILED" -gt 0 ]]; then
    exit 1
fi
exit 0
