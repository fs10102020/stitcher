# Google Play listing skeleton

The files under `metadata/android/en-US` are a reviewable Fastlane listing
skeleton. `fastlane validate_metadata` only checks that the local text files
exist and are non-empty; it does not authenticate or publish anything.

Before a release owner runs a publishing lane, configure the package name,
service account, screenshots, privacy policy URL, and reviewed changelog in the
normal Fastlane workflow.
