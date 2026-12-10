import Flutter
import ImageIO
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// Foreground PHPicker adapter. Provider files are copied serially to the
/// application cache (with HEIF/HEIC and other non-Rust encodings transcoded
/// via ImageIO to lossless PNG) so a large multi-selection never becomes a
/// giant array of decoded image bytes in memory.
public final class StitcherIosPlugin: NSObject, FlutterPlugin, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
    private static let channelName = "com.crossplatformstitch/ios_media"
    private static let contractVersion = 1
    private static let maxImportBytes: Int64 = 512 * 1024 * 1024
    private static let maxTranscodePixels: Int64 = 100_000_000
    private static let directCopyExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]
    private var pendingResult: FlutterResult?
    private var pendingMaximum = 1

    public static func register(with registrar: FlutterPluginRegistrar) {
        let instance = StitcherIosPlugin()
        let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(instance, channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getCapabilities":
            result(["contractVersion": Self.contractVersion, "canPickPhotos": true])
        case "pickPhotos":
            pickPhotos(call.arguments as? [String: Any], result: result)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func pickPhotos(_ arguments: [String: Any]?, result: @escaping FlutterResult) {
        guard pendingResult == nil else {
            result(FlutterError(code: "permission_request_in_progress", message: "A Photos picker is already open.", details: nil))
            return
        }
        guard let controller = topViewController() else {
            result(FlutterError(code: "ios_host_unavailable", message: "The iOS host has no foreground view controller.", details: nil))
            return
        }
        let allowMultiple = arguments?["allowMultiple"] as? Bool ?? true
        pendingMaximum = min(max(arguments?["maximum"] as? Int ?? 1, 1), 128)
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .images
        configuration.selectionLimit = allowMultiple ? pendingMaximum : 1
        configuration.preferredAssetRepresentationMode = .compatible
        pendingResult = result
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        picker.presentationController?.delegate = self
        controller.present(picker, animated: true)
    }

    public func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard let result = pendingResult else { return }
        pendingResult = nil
        result(["assets": [[String: Any]](), "skipped": [[String: Any]]()])
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let result = pendingResult else { return }
        pendingResult = nil
        let bounded = Array(results.prefix(pendingMaximum))
        DispatchQueue.global(qos: .userInitiated).async {
            let payload = self.copyProviders(bounded)
            DispatchQueue.main.async { result(payload) }
        }
    }

    private func copyProviders(_ results: [PHPickerResult]) -> [String: Any] {
        guard let cache = try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("stitcher/photos", isDirectory: true) else {
            return ["assets": [[String: Any]](), "skipped": [[String: Any]]()]
        }
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var output: [[String: Any]] = []
        var skipped: [[String: Any]] = []
        let lock = NSLock()
        let group = DispatchGroup()
        // Providers are scheduled one at a time. The callback data is copied
        // or transcoded to disk and released before the next provider begins.
        for (index, item) in results.enumerated() {
            let originalReference = item.assetIdentifier.flatMap { $0.isEmpty ? nil : $0 }
                ?? "photos-picker://\(index)"
            group.enter()
            item.itemProvider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                defer { group.leave() }
                guard let url, error == nil else {
                    lock.lock()
                    skipped.append([
                        "index": index,
                        "originalReference": originalReference,
                        "code": "ios_photo_provider_failed",
                        "message": error?.localizedDescription ?? "The Photos provider did not return a file.",
                    ])
                    lock.unlock()
                    return
                }
                do {
                    let sourceAttributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    let sourceSize = (sourceAttributes[.size] as? NSNumber)?.int64Value ?? 0
                    if sourceSize <= 0 {
                        lock.lock()
                        skipped.append([
                            "index": index,
                            "originalReference": originalReference,
                            "code": "empty_media",
                            "message": "The selected photo contains no data.",
                        ])
                        lock.unlock()
                        return
                    }
                    if sourceSize > Self.maxImportBytes {
                        lock.lock()
                        skipped.append([
                            "index": index,
                            "originalReference": originalReference,
                            "code": "media_too_large",
                            "message": "The selected photo exceeds the 512 MiB safety limit.",
                        ])
                        lock.unlock()
                        return
                    }

                    let rawExt = url.pathExtension.lowercased()
                    let destination: URL
                    let mime: String
                    if Self.directCopyExtensions.contains(rawExt) {
                        destination = cache.appendingPathComponent("photo-\(UUID().uuidString).\(rawExt)")
                        try FileManager.default.copyItem(at: url, to: destination)
                        mime = UTType(filenameExtension: rawExt)?.preferredMIMEType ?? "image/jpeg"
                    } else {
                        destination = cache.appendingPathComponent("photo-\(UUID().uuidString).png")
                        guard self.transcodeToPng(sourceUrl: url, destinationUrl: destination) else {
                            try? FileManager.default.removeItem(at: destination)
                            lock.lock()
                            skipped.append([
                                "index": index,
                                "originalReference": originalReference,
                                "code": "image_decoder_unavailable",
                                "message": "iOS could not normalize the selected image to PNG.",
                            ])
                            lock.unlock()
                            return
                        }
                        mime = "image/png"
                    }

                    let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
                    let finalSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                    if finalSize <= 0 || finalSize > Self.maxImportBytes {
                        try? FileManager.default.removeItem(at: destination)
                        lock.lock()
                        skipped.append([
                            "index": index,
                            "originalReference": originalReference,
                            "code": finalSize > Self.maxImportBytes ? "media_too_large" : "empty_media",
                            "message": "The normalized photo size is outside allowed bounds.",
                        ])
                        lock.unlock()
                        return
                    }
                    let payloadItem: [String: Any] = [
                        "id": "ios-photo-\(index)-\(UUID().uuidString)",
                        "displayName": destination.lastPathComponent,
                        "localPath": destination.path,
                        "originalReference": originalReference,
                        "mimeType": mime,
                        "byteLength": NSNumber(value: finalSize),
                    ]
                    lock.lock()
                    output.append(payloadItem)
                    lock.unlock()
                } catch {
                    lock.lock()
                    skipped.append([
                        "index": index,
                        "originalReference": originalReference,
                        "code": "ios_photo_copy_failed",
                        "message": error.localizedDescription,
                    ])
                    lock.unlock()
                }
            }
            group.wait()
        }
        return ["assets": output, "skipped": skipped]
    }

    private func transcodeToPng(sourceUrl: URL, destinationUrl: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(sourceUrl as CFURL, nil) else {
            return false
        }
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int,
           Int64(width) * Int64(height) > Self.maxTranscodePixels {
            return false
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return false
        }
        guard let destination = CGImageDestinationCreateWithURL(
            destinationUrl as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            return false
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        return CGImageDestinationFinalize(destination)
    }

    private func topViewController() -> UIViewController? {
        let windowScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let preferredScene = windowScenes.first(where: { $0.activationState == .foregroundActive })
            ?? windowScenes.first(where: { $0.activationState == .foregroundInactive })
            ?? windowScenes.first
        guard let scene = preferredScene,
              let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
                  ?? scene.windows.first(where: { $0.rootViewController != nil })?.rootViewController
        else { return nil }
        var current = root
        while let presented = current.presentedViewController {
            current = presented
        }
        return current
    }
}
