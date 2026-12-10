# stitcher_ios

This adapter owns the iOS Photos, managed storage, disposable index, temporary
cache, share, and device-mockup wiring (`createIosPlatformServices`).
`PHPickerViewController` is foreground-only, handles swipe-dismiss cleanup
(`UIAdaptivePresentationControllerDelegate`), enforces a 512 MiB per-item cap,
copies provider files serially into `Caches/stitcher/photos/` (transcoding
HEIC/HEIF via `ImageIO` with EXIF orientation normalization to lossless PNG so
Rust receives working-space pixels), preserves `assetIdentifier`, and returns
structured `{assets, skipped}` diagnostics. No Photos URI or decoded image
buffer enters Rust; iOS projects always use managed copies (`IOSProjectStorageService`
allocates paths lazily with strict `Uuid.isValidUUID` validation).

The package includes [ios/Info.plist.example](ios/Info.plist.example) and
[ios/stitcher_ios.podspec](ios/stitcher_ios.podspec), and the Flutter app
target (`apps/stitcher/ios/Runner/Info.plist`, `apps/stitcher/ios/Podfile`, and
`apps/stitcher/rust_builder/ios/stitch_bridge.podspec`) is wired with
`NSPhotoLibraryUsageDescription` and `stitcher_ios` registration. The plugin
does not silently request broader Photos access.

Local verification covers the Dart adapter suite (`packages/stitcher_ios/test/stitcher_ios_test.dart`,
run from `apps/stitcher/`) and static Swift↔Dart channel/target contracts
(`packaging/tests/test_ios_target.py`). Native execution remains external
macOS/device evidence: a Linux checkout cannot run `xcodebuild`, launch an iOS
simulator, or sign an iOS application.
