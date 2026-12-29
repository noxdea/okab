# Changelog

## Unreleased

- Add `top:` to `Page#link` and `Document#outline` to go to a place on a page and keep the zoom, instead of showing the whole page.
- Write very thin and very wide lines and miter limits without exponent notation, which PDF does not have.
- Draw `Page#text` and `Page#text_block` with the font that `Font.embed` returned. `Page#text` refused it, and `Page#text_block` embedded a second, subset font.
- Raise `ArgumentError` for a `mailto:` link without a valid address, instead of an error of the `uri` library.

## 0.2.2 — 2026-12-28

- Break lines of Japanese and Chinese text between characters, without starting a line with closing punctuation or small kana
  or ending it with an opening bracket. A sentence after a Latin word no longer moves to the next line as a whole.
- Embed CMYK JPEG images, including those that Adobe programs store inverted.
- Add `kerning: true` to `Page#text`, `Page#text_block`, `Font#measure`, and `Font#wrap` for pair kerning. This needs Alhena 0.3.1.

## 0.2.1 — 2026-12-24

- Restore a `Page#clip` opened inside `transform`, `opacity`, or `with_clip` when that block ends, so the block's state no longer leaks into later drawing.
- Wrap `Page#text_block` lines at their full width instead of counting the space after the last word, and include `tracking`.
- Justify lines exactly to the block width, and leave the last line of every paragraph unjustified.
- Add `Font#wrap` to size a text block before placing it. Wrapping long paragraphs is several times faster.
- Add `Document.new(compress: true)` to deflate page content, and always deflate embedded fonts and their Unicode maps.
- Embed an image once when the same bytes are placed more than once.
- Render long outlines in linear time, and nest them without exhausting the stack.
- Decode PNGs at every bit depth and with Adam7 interlacing. 8-bit PNGs decode 1.5 to 3.8 times faster.
- Decode image bytes whose string is not marked as binary.
- Add `Okab::Gradient.linear` and `.radial` to fill and stroke paths with multi-stop gradients that stay sharp at any zoom.
- Keep linear and radial Zaniah gradients as PDF vector shadings instead of images, unless the opacity of their stops differs.
- Place JPEG photos upright according to their Exif orientation. `Image#width` and `#height` are now the displayed size, and `#stored_width` and `#stored_height` that of the data.
- Embed CID-keyed CFF fonts, such as most Japanese OpenType fonts, with Alhena versions after 0.3.0.

## 0.2.0 — 2026-09-24

- Add an optional Zaniah vector-document adapter that preserves PDF paths, searchable shaped glyphs, images, clipping, and opacity while rasterizing unsupported effects one command at a time.

## 0.1.0 — 2026-09-23

- Initial release.
