import Flutter
import PhotosUI
import UniformTypeIdentifiers
import UIKit

/// Foreground PHPicker adapter. Provider files are copied serially to the
/// application cache so a large multi-selection never becomes a giant array of
/// decoded image bytes in memory.
public final class StitcherIosPlugin: NSObject, FlutterPlugin, PHPickerViewControllerDelegate {
    private static let channelName = "com.crossplatformstitch/ios_media"
    private static let contractVersion = 1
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
        configuration.preferredAssetRepresentationMode = .current
        pendingResult = result
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        controller.present(picker, animated: true)
    }

    public func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let result = pendingResult else { return }
        pendingResult = nil
        let bounded = Array(results.prefix(pendingMaximum))
        DispatchQueue.global(qos: .userInitiated).async {
            let output = self.copyProviders(bounded)
            DispatchQueue.main.async { result(output) }
        }
    }

    private func copyProviders(_ results: [PHPickerResult]) -> [[String: Any]] {
        guard let cache = try? FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("stitcher/photos", isDirectory: true) else { return [] }
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var output: [[String: Any]] = []
        let lock = NSLock()
        let group = DispatchGroup()
        // Providers are scheduled one at a time. The callback data is copied
        // to disk and released before the next provider begins.
        for (index, item) in results.enumerated() {
            group.enter()
            item.itemProvider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                defer { group.leave() }
                guard let url, error == nil else { return }
                let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
                let destination = cache.appendingPathComponent("photo-\(UUID().uuidString).\(ext)")
                do {
                    try FileManager.default.copyItem(at: url, to: destination)
                    let attributes = try FileManager.default.attributesOfItem(atPath: destination.path)
                    let mime = UTType(filenameExtension: ext)?.preferredMIMEType ?? "image/jpeg"
                    let item: [String: Any] = [
                        "id": "ios-photo-\(index)-\(UUID().uuidString)",
                        "displayName": destination.lastPathComponent,
                        "localPath": destination.path,
                        "originalReference": "photos-picker://\(index)",
                        "mimeType": mime,
                        "byteLength": attributes[.size] as? NSNumber ?? 0,
                    ]
                    lock.lock(); output.append(item); lock.unlock()
                } catch {
                    // One provider failure does not discard the other selected assets.
                }
            }
            group.wait()
        }
        return output
    }

    private func topViewController() -> UIViewController? {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            let root = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else { return nil }
        var current = root
        while let presented = current.presentedViewController { current = presented }
        return current
    }
}
