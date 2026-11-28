# mv-pdf

A smart CLI tool to preview, rename, and triage PDF files in the terminal. It extracts text from PDFs, matches it against user-defined YAML patterns to suggest standardized filenames, and lets you flip pages, rotate sideways previews, keep files, accept or edit names, or move unwanted PDFs to a local `.trash/` folder.

## Features

- **Pattern Matching**: Define rules in YAML to match specific text (e.g., "Duke Energy") and assign filenames automatically.
- **Full-Page Terminal Previews**: Renders full pages directly in your terminal with page navigation (`n`/`p` or arrow keys) and preview rotation (`r`/`R`) — no GUI viewer required.
- **Safe Single-Key Controls**: Keep files untouched (`Enter`), accept the suggested rename (`a`), edit with readline (`e`), or move unwanted files to `<dir>/.trash/` (`d`/`D`).
- **History**: Remembers up to 30 unique recent entries in `~/.mv-pdf-history` for quick recall with `Up`/`Down` when editing filenames.

## Dependencies

This tool relies on the following command-line utilities:

- **`timg`**: For displaying images/PDFs in the terminal.
- **`magick`** (ImageMagick v7+): For rotating sideways PDF previews.
- **`pdftoppm`** (part of `poppler-utils`): For efficient PDF rendering.
- **`pdfinfo`** (part of `poppler-utils`): For reading PDF page counts.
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

Run the script in a directory containing PDF files, or pass specific files or globs as arguments.

```bash
# Process all PDF files in the current directory
# Controls: Enter=keep, a=accept rename, e=edit, d/D=trash, n/p or arrows=page, r/R=rotate, q=quit
./mv-pdf.sh

# Process specific files
./mv-pdf.sh my-document.pdf

# Process PDFs in a subfolder (trashed files are moved to blue/.trash/)
./mv-pdf.sh blue/*.pdf

# Display help
./mv-pdf.sh --help
```

> **Note:** Directory arguments (e.g., `./mv-pdf.sh blue`) are rejected — pass PDF files or globs like `blue/*.pdf`.

## Testing

Run the automated test suite:

```bash
bash ./tests/test_mv_pdf.sh
```
