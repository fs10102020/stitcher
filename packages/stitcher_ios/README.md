# stitcher_ios

This adapter owns the iOS Photos boundary. `PHPickerViewController` is
foreground-only and copies provider files serially into the app cache; no
Photos URI or decoded image buffer enters Rust. The Flutter app must include
the package in its iOS build and provide the normal `NSPhotoLibraryUsageDescription`
purpose string in `Info.plist`.

The package includes [ios/Info.plist.example](ios/Info.plist.example) as the
exact host configuration contract. The application target must merge that key
into its own `Info.plist`; the plugin does not silently request broader Photos
access.

Native execution remains device/host evidence: this Linux checkout can run the
Dart contract and analyzer, but cannot launch an iOS simulator or sign an iOS
application.
