# Pixo

Pixo is a native iOS photo organizer built with SwiftUI. It arranges a photo library into year and album books, and provides review-first cleanup and duplicate-management flows. Photo analysis runs on device.

## Features

- Browse years, albums, and calendar-month photo collections.
- Open interactive calendar books and browse album contents.
- Review photos and similar-shot stacks before selecting items for deletion.
- Find exact and visually similar image duplicates.
- Browse On This Day and screenshot collections.
- Track month cleanup history, set an optional reminder, and share a cleanup summary.

## Build

Requirements: Xcode 26 or later and an iOS 26 SDK.

Open `Folio.xcodeproj` in Xcode, select the `Folio` scheme, set a development team under Signing & Capabilities, and run on an iPhone or simulator. To regenerate the project from its XcodeGen configuration, install XcodeGen and run `xcodegen generate` from the repository root.

The app uses PhotoKit for library access and Vision for on-device image analysis. iOS will ask the user to approve photo access and confirm deletion.

## Project layout

- `Folio/`: app source, assets, and SwiftUI views.
- `FolioTests/`: unit tests.
- `project.yml`: XcodeGen project configuration.
- `Folio.xcodeproj/`: ready-to-open Xcode project.
