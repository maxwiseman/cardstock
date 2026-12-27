# Cardstock TestFlight checklist

## Before uploading

- Confirm the team, bundle ID, App Group and private iCloud container in the signed builds. Use the signing setup in the [README](../README.md).
- Verify one [App Store Connect record](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app/) with iOS and macOS selected and the bundle ID `com.maxwiseman.Cardstock`. If creating a new record, a suggested SKU is `cardstock-universal`. Confirm name and SKU availability first.
- In [CloudKit Console](https://icloud.developer.apple.com/), choose `iCloud.com.maxwiseman.Cardstock`. Compare the Development schema with Production. Review the pending changes before [deploying the schema](https://developer.apple.com/documentation/cloudkit/deploying-an-icloud-container-s-schema). This step does not copy development records.
- Check `LibraryItem` against [CloudSync.swift](../Kit/Sources/CardKit/CloudSync.swift). Required field names and types are `parentKey` and `revision` (String), `stamp` and `ordering` (Double), `removed` and `flag` (Int64), `payload` (Bytes), and `attachment` (Asset). Exercise an image card in Development if the Asset field is missing.
- Confirm privacy answers and export compliance for the actual build and dependencies. The optional neural voice pack requires an external download. Local agents can pass selected content to external services according to their configuration.
- Set `CURRENT_PROJECT_VERSION` in `Shared.xcconfig` to a new build number for each subsequent upload. The app and both extensions inherit it.

## Archive and check locally

From the repo root, with the signing configuration in place, run the following on a Mac. Use a fresh output directory for builds you plan to keep.

```sh
set -e
out="$PWD/.build/TestFlight"
mkdir -p "$out"
for platform in iOS macOS; do
  xcodebuild -project Cardstock.xcodeproj -scheme Cardstock -configuration Release \
    -destination "generic/platform=$platform" -derivedDataPath "$PWD/.build/Cloud" \
    -archivePath "$out/Cardstock-$platform.xcarchive" archive
  python3 script/check_archive.py "$out/Cardstock-$platform.xcarchive"
done
```

The check verifies the archive signatures, profiles, versions, extensions, privacy files, app group, sandbox, production iCloud entitlement and debug symbols. Apple performs additional validation at distribution time.

Open each archive in Xcode Organizer. Use Validate App and then Distribute App → App Store Connect with automatic signing. Confirm both builds finish processing, resolve any compliance prompts, and add the builds to an internal TestFlight group. Before adding external testers, provide [beta information](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-test-information) and complete any required Beta App Review.

## Suggested beta description

Create and study flashcards on Mac, iPhone and iPad. Import Anki decks, practice with quizzes or written answers, and see which topics need more work. Sign in to iCloud to sync your cards and progress across devices.

## Suggested review notes

Cardstock works without an app account. Use an example deck, choose Study on iOS or the deck’s study controls on Mac, and start a quiz. Sign in to iCloud in system settings to test optional sync. Speech input is optional and uses the microphone for on-device transcription. On Mac, the optional local MCP server is disabled by default and can be enabled from Settings → General.

## What to test

1. Start with disposable study material. Import a small Anki deck on Mac, add an image and a formula, then check the deck on an iPhone using the same iCloud account.
2. Grade a review offline. Reconnect, open both apps, and verify the next review date and progress on the Mac. Check that one review appears in history.
3. Try a quiz and a written answer. Check the feedback sheet, keyboard, and category breakdown. Try a long deck title in light and dark mode.
4. Share text to Cardstock, accept the draft and check the widget. Open a review from the widget.
5. On Mac, optionally try [the bundled MCP server](SandboxMCP.md) in read-only mode. Disable access and check that further requests fail.
6. Send feedback through TestFlight with your device model, OS version, steps and expected result. Omit private study material.
