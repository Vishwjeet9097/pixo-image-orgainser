# Pixo

Pixo is a native iOS photo organizer built with SwiftUI. It arranges a photo library into year and album books, and provides review-first cleanup and duplicate-management flows. Photo analysis runs on device.

## Features

- Browse years, albums, and calendar-month photo collections.
- Open interactive calendar books and browse album contents.
- Review photos and similar-shot stacks before selecting items for deletion.
- Find exact and visually similar image duplicates.
- Browse On This Day and screenshot collections.
- Track month cleanup history, set an optional reminder, and share a cleanup summary.

## Build from source

Requirements: Xcode 26 or later and an iOS 26 SDK.

Open `Folio.xcodeproj`, choose the `Folio` scheme, select an iPhone or simulator, and build. For a device build, set your development team under Signing & Capabilities. To regenerate the project from its XcodeGen configuration, install XcodeGen and run `xcodegen generate` from the repository root.

The app uses PhotoKit for library access and Vision for on-device image analysis. iOS asks the user to approve photo access and confirm deletions.

## Download a release

When an iOS release workflow succeeds, GitHub publishes `Pixo.ipa` on the matching GitHub Release. A manually started workflow also keeps the IPA in its Actions run under **Artifacts** for 30 days. From GitHub, open **Actions**, select the successful **iOS release** run, then download **Pixo-iOS-IPA**.

The current IPA uses App Store Connect distribution signing. It is intended for upload to App Store Connect and TestFlight; downloading it from GitHub does not by itself install it on an iPhone. TestFlight is the supported installation route for testers.

## TestFlight installation

### App owner: upload a build

1. Enroll in the Apple Developer Program and create the `com.vishwjeet.folio` app record in App Store Connect.
2. Create an Apple Distribution certificate and an App Store Connect provisioning profile for that bundle ID.
3. Add these repository secrets in **Settings → Secrets and variables → Actions**:
   - `BUILD_CERTIFICATE_BASE64`: base64-encoded `.p12` distribution certificate.
   - `P12_PASSWORD`: password used when exporting the `.p12` file.
   - `PROVISIONING_PROFILE_BASE64`: base64-encoded `.mobileprovision` profile.
   - `APPLE_TEAM_ID`: 10-character Apple Developer team ID.
   - `KEYCHAIN_PASSWORD`: a new temporary password used by the workflow runner.
   Encode the two files on macOS with `base64 -i distribution.p12 | pbcopy` and `base64 -i AppStore.mobileprovision | pbcopy`, then paste each result into its matching secret. Export the `.p12` from Keychain Access with its private key included and protect it with a password.
4. Run the **iOS release** workflow from **Actions → Run workflow**, or push a version tag such as `v1.0.1`.
5. Download `Pixo.ipa` from the release or Actions artifact and upload it to App Store Connect with Apple's Transporter app (or Xcode Organizer).
6. In App Store Connect, wait for processing, complete any export-compliance questions, and add the build to an internal or external TestFlight testing group. Apple reviews external beta builds before testers can use them.

Never commit certificates, profiles, passwords, or API keys to the repository. A new version must use a build number that has not already been uploaded; increment `CURRENT_PROJECT_VERSION` before creating each subsequent archive.

### Tester: install the beta

1. Install **TestFlight** from the App Store on the iPhone or iPad.
2. Open the invitation link sent by the app owner, or accept the email invitation on the device.
3. Tap **View in TestFlight**, then **Install**.

TestFlight invitations and availability are managed by the app owner in App Store Connect. A tester cannot install this App Store Connect IPA directly from the GitHub download.

## Direct device installation

An IPA can be installed outside TestFlight only when it is exported for a supported distribution method. Ad Hoc distribution requires the target iPhones' registered device identifiers in the provisioning profile; Enterprise distribution is limited to eligible organizations. The current release workflow creates an App Store Connect IPA, so it does not provide unrestricted direct installation.

## macOS DMG

This repository currently contains an iOS app target only (`SUPPORTS_MACCATALYST = NO`). A `.dmg` is a macOS installer and cannot install the iOS app. Producing one requires adding and validating a Mac Catalyst or native macOS target, then signing and notarizing that Mac app. No DMG is published by this iOS release workflow.

## Project layout

- `Folio/`: app source, assets, and SwiftUI views.
- `FolioTests/`: unit tests.
- `project.yml`: XcodeGen project configuration.
- `Folio.xcodeproj/`: ready-to-open Xcode project.
