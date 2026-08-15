# OpenCV reference fixture

This manifest reuses two adjacent pairs from the checked-in 96×160 patterned
scroll fixtures. The PNGs are real bounded files; the manifest does not create
an in-memory synthetic image or add OpenCV to a production build. The expected
vertical displacement is 48 pixels and the shared overlap is identical, so the
reference can independently check phase correlation and normalized
cross-correlation.

Run the optional harness with:

```bash
python3 packaging/run_opencv_reference.py
```

The harness returns a strict JSON receipt with `passed`, `unavailable`, or
`failed`. Missing OpenCV is an honest `unavailable` research receipt and never
triggers a package install or network operation.
