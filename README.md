# mv-pdf

A smart CLI tool to rename scanned PDF files based on their content. It extracts text from PDFs, matches it against user-defined YAML patterns, and suggests a standardized filename.

## Features

- **Pattern Matching**: Define rules in YAML to match specific text (e.g., "Duke Energy") and assign filenames automatically.
- **Smart Previews**: Displays the top 50% of the first page directly in your terminal during renaming, or the full first page in review mode, so you can verify documents without opening a GUI viewer.
- **Review Mode (`-r` / `--review`)**: Quickly step through accumulated PDFs with page navigation (`n`/`p` or arrow keys), preview rotation (`r`/`R`), keep (`Enter`), or move unwanted files to a local `.trash/` directory (`d`/`D`), with no YAML config required.
- **Interactive**: Pre-fills the suggested filename for you to edit or confirm.
- **History**: Remembers up to 30 unique recent entries in `~/.mv-pdf-history` for quick recall with `Up`/`Down`.

## Dependencies

This tool relies on the following command-line utilities:

- **`timg`**: For displaying images/PDFs in the terminal.
- **`magick`** (ImageMagick v7+): For image processing.
- **`pdftoppm`** (part of `poppler-utils`): For efficient PDF rendering.
- **`pdfinfo`** (part of `poppler-utils`): For reading PDF page counts in review mode.
- **`pdftotext`** (part of `poppler-utils`): For extracting text from PDFs.
- **`yq`**: For parsing the YAML configuration.

### Installation

**Ubuntu/Debian:**
```bash
sudo apt install poppler-utils imagemagick timg yq
```

**macOS:**
```bash
brew install poppler imagemagick timg yq
```

**openSUSE Tumbleweed:**
```bash
sudo zypper install poppler-tools ImageMagick timg yq
```

## Configuration

The script looks for a configuration file in the following order:
1. `mv-pdf.yaml` in the same directory as the script.
2. `~/.config/mv-pdf.yaml`

### Example `mv-pdf.yaml`

```yaml
patterns:
  - name: Duke Energy Bill
    match:
      - "Duke Energy"
      - "Account Number"
    template: "duke-energy-{{yyyy-mm}}"

defaults:
  template: "scan-{{yyyy-mm}}"
```

## Usage

Run the script in a directory containing `scan*.pdf` files, or pass specific files as arguments.

```bash
# Process all scan*.pdf files in the current directory
./mv-pdf.sh

# Process specific files
./mv-pdf.sh my-document.pdf

# Review all PDFs in the current directory
# Controls: Enter=keep, d/D=move to .trash/, n/p or arrows=page, r/R=rotate, q=quit
./mv-pdf.sh --review

# Review PDFs in a subfolder (deleted files are moved to blue/.trash/)
./mv-pdf.sh -r blue/*.pdf

# Display help
./mv-pdf.sh --help
```

> **Note:** Directory arguments (e.g., `./mv-pdf.sh -r blue`) are rejected — pass PDF files or globs like `blue/*.pdf`. Review mode only requires `pdftoppm`, `pdfinfo`, `magick`, and `timg` (no `mv-pdf.yaml`, `yq`, or `pdftotext` needed).

## Testing

Run the automated test suite:

```bash
./tests/test_mv_pdf.sh
```
