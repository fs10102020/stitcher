# Google Play listing skeleton

The files under `metadata/android/en-US` are a reviewable Fastlane listing
candidate. `fastlane validate_metadata` checks the local text files, the
canonical privacy URL in `packaging/store/STORE_METADATA.json`, and the
manual two-person review contract; it does not authenticate or publish
anything.

The engineering screenshot candidates and the 1024x500 feature graphic are
listed in `packaging/store/STORE_METADATA.json`. Before a release owner runs a
publishing lane, replace or approve those candidates in the Play Console,
confirm the stable privacy URL, complete the IARC questionnaire, and attach the
reviewed changelog. There is intentionally no upload lane in this repository.
