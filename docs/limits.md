---
title: Formats and limits
description: Supported fonts and images, layout boundaries, and common errors.
---

Okab creates PDF 1.7 documents. It does not read or edit existing PDFs and
does not implement encryption, digital signatures, forms, PDF/A conformance,
or a general document layout engine.

## Fonts

| Input | Support |
| --- | --- |
| TrueType outlines | Embedded with subsets by default |
| Static, name-keyed CFF1 OpenType | Embedded as a CID-keyed subset |
| CFF2 | Unsupported |
| Variable CFF1 | Unsupported |
| CID-keyed CFF1 OpenType, such as most Japanese fonts | Embedded as a subset with Alhena versions after 0.3.0 |

CFF1 embedding requires `subset: true`, the default for page text. Font
parsing and subsetting use [Alhena](https://github.com/noxdea/alhena).
Supported outlines alone do not guarantee support for every font container
or variation format; start with a standalone static `.ttf` or `.otf` file.

Text must be valid UTF-8 and the font must contain its glyphs. There is no
automatic fallback to another font. A missing glyph can display as the
font's missing-character symbol. One embedded PDF font can encode up to
65,535 character/glyph mappings.

`Page#text` does not shape complex scripts, apply kerning, or provide
bidirectional layout. Supply positioned shaped glyphs with `Page#glyph` or
use the [Zaniah bridge](zaniah-vector.md) for recorded glyph runs.

## Images

| Format | Accepted inputs | Notes |
| --- | --- | --- |
| PNG | Grayscale, RGB, indexed, grayscale with alpha, or RGBA at any bit depth, interlaced or not | Alpha and transparency are preserved; 16-bit samples are reduced to 8 bits |
| JPEG | 8-bit grayscale, RGB, or CMYK; baseline, extended-sequential, or progressive | Compressed data is embedded directly |

Unsupported JPEG encodings are rejected. CMYK stays CMYK, without its color profile. A JPEG with an Exif orientation is placed upright, as
photo viewers show it.
Each image is limited to 50 million pixels (`width * height`), and a PNG to
250 MB of decoded samples, so a 16-bit RGBA image can hold about 31 million.

## Layout and output

- Create at least one page before calling `render` or `write`.
- Page dimensions and font sizes must be positive and finite.
- Colors are RGB triples with finite components in the range `0..1`.
- Text blocks wrap within a width but do not create pages or enforce margins. Use `Font#wrap` to measure a block's height.
- Content outside the page or a clip may be invisible. Okab does not warn about overflow.
- Documents and input image/font data are held in memory; rendering returns the complete PDF as a string.
- Deterministic output depends on identical source bytes, metadata, and operation order. It is not a guarantee across different library versions.

## Troubleshoot an error

| Symptom | What to check |
| --- | --- |
| `Okab::InvalidDocument: document has no pages` | Add a page before rendering |
| `text must be valid UTF-8` | Decode the source using its actual encoding, then convert it to UTF-8 |
| Missing or incorrect characters | Confirm the font contains the glyphs; use shaped runs for scripts requiring shaping |
| Unsupported font error | Use a supported static font and keep CFF subsetting enabled |
| Image decoding error | Check the file is complete and matches a supported encoding above |
| Invisible text or artwork | Check baseline position, lower-left coordinates, opacity, and clips |
| Invalid outline or link | Use pages from the same document; do not skip outline levels; supply exactly one link destination |
| File write error | Check the parent directory exists and is writable |

Invalid arguments generally raise `ArgumentError`. Invalid document and image
data can raise `Okab::InvalidDocument`; font errors come from Alhena. File
access errors retain Ruby's filesystem exceptions. Handle these at your
application's input and output boundaries.
