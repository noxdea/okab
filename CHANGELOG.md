# Changelog

## Unreleased

- Restore a `Page#clip` opened inside `transform`, `opacity`, or `with_clip` when that block ends, so the block's state no longer leaks into later drawing.
- Wrap `Page#text_block` lines at their full width instead of counting the space after the last word, and include `tracking`.
- Justify lines exactly to the block width, and leave the last line of every paragraph unjustified.
- Add `Font#wrap` to size a text block before placing it. Wrapping long paragraphs is several times faster.

## 0.2.0 — 2026-09-24

- Add an optional Zaniah vector-document adapter that preserves PDF paths, searchable shaped glyphs, images, clipping, and opacity while rasterizing unsupported effects one command at a time.

## 0.1.0 — 2026-09-23

- Initial release.
