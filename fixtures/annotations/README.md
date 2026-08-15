# Annotation parity fixture

`manifest.json` is the shared, document-pixel annotation contract for the
Flutter editor and the Rust renderer. It deliberately uses the existing
deterministic `patterned-backgrounds/01.png` and `liquid-glass/01.png` assets
instead of duplicating binary fixtures. Both are checked-in 96×160 RGBA PNGs;
the Rust test copies them into an isolated managed project and resolves the
overlay through `annotations/assets/overlay.png`.

The document includes every current annotation type, a non-zero crop, a
rotated shape, a CJK text run, style-driven blur/pixelate regions, opaque
redaction, a project-relative image overlay, and a tiled watermark. The
`regionChecks` entries are intentionally stronger than a whole-image mean:
they identify the redaction, effect halo, document-anchored pixel blocks,
text-ink, and overlay regions in document coordinates.

The Rust reference test renders the same document at 0.5×, 1×, and 2× and
asserts the region contract. Flutter goldens cover the bounded editor canvas
and crop transform separately; neither test is allowed to replace the other.
