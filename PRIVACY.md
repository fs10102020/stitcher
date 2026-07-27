# Cross-Platform Stitch Privacy

Cross-Platform Stitch is an offline image-processing application. It does not require an account and does not include advertising, analytics, telemetry, tracking pixels, or a cloud-processing service.

## Data the app handles

The app processes only content selected or made available by you, including screenshots, imported images, screen recordings, project documents, annotations, watched-folder paths, and exported files. Full-resolution image processing happens locally in the bundled Rust engine. Project data and app-index settings remain on your device.

On Android, the app uses system media permissions and MediaStore to discover screenshots when that feature is enabled, receive images you share to the app, save exports, and request deletion through the operating system's confirmation flow. On desktop platforms, watched folders and file access are limited to locations you choose or locations exposed through the operating system's standard file and folder APIs.

## Network use

The application does not upload projects, source images, exports, usage data, or diagnostics. Normal application features do not require a network connection. Operating-system package managers, app stores, and external applications you choose for sharing may have their own network behavior and privacy policies.

## Storage and deletion

Managed projects contain local copies of their source files. Referenced desktop projects retain paths to files you chose instead. Temporary share/import files are removed by the platform adapter according to its cleanup policy. Deleting a project or export removes only the selected local app data; deleting original media is always a separate, explicit action and may require operating-system confirmation.

## Sharing

When you invoke Share, Open, or Reveal, the app hands the selected export to the operating system or another application you choose. The recipient's privacy practices apply after that handoff.

## Changes

Material changes to this policy will be recorded with the source release that introduces them. The offline-only, no-account, no-ads, and no-telemetry promises are product requirements, not optional settings.
