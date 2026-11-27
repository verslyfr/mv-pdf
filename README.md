# mv-pdf

A smart CLI tool to rename scanned PDF files based on their content. It extracts text from PDFs, matches it against user-defined YAML patterns, and suggests a standardized filename.

## Features

- **Pattern Matching**: Define rules in YAML to match specific text (e.g., "Duke Energy") and assign filenames automatically.
- **Smart Previews**: Displays the top 50% of the first page directly in your terminal so you can verify the document without opening a GUI viewer.
- **Interactive**: Pre-fills the suggested filename for you to edit or confirm.
- **History**: Remembers your manual entries for better suggestions over time.

## Dependencies

This tool relies on the following command-line utilities:

- **`timg`**: For displaying images/PDFs in the terminal.
- **`magick`** (ImageMagick v7+): For image processing.
- **`pdftoppm`** (part of `poppler-utils`): For efficient PDF rendering.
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

# Display help
./mv-pdf.sh --help
```
