# Codec fixtures

These tiny files are generated from `fixtures/patterned-backgrounds/03.png` by
`packaging/generate_codec_fixtures.py`. The WebP fixture must decode to the
same normalized RGBA pixels. The AVIF fixture is retained as a real signature
and probe fixture; the checked-in Rust build currently has the bounded AVIF
encoder but no cached native AV1 decoder, so decode must return a typed
unsupported-backend error rather than silently treating AVIF as another
format.

Run `python3 packaging/generate_codec_fixtures.py --check` to inspect the
current byte sizes and hashes. Regeneration requires the repository's FFmpeg
fixture tool and must be reviewed as a fixture change.
