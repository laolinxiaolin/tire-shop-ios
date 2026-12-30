# Repository Guidelines

## Project Structure & Module Organization

This repository contains a native SwiftUI iOS app converted from an Expo/React Native app. App source lives in `TireShop/`, with the entry point in `TireShopApp.swift`. Core areas are split by purpose: API and auth in `APIClient.swift`, `Services.swift`, and `AuthStore.swift`; navigation in `RootViews.swift` and `Destinations.swift`; screens in `LoginView.swift`, `FeatureScreens.swift`, `DetailScreens.swift`, `OrderScreens.swift`, and `TransactionScreens.swift`; shared UI/theme helpers in `SharedViews.swift`, `Theme.swift`, and `NativeComponents.swift`; localization in `I18nStore.swift` and generated `I18nMessages.swift`.

The generated Xcode project is `TireShop.xcodeproj/`. `project.yml` is the XcodeGen-compatible spec. Helper scripts are in `scripts/`.

## Build, Test, and Development Commands

- `open TireShop.xcodeproj`: open the native app in Xcode.
- `node scripts/generate-xcodeproj.mjs`: regenerate `TireShop.xcodeproj` after Swift file changes.
- `node scripts/verify-swift-conversion.mjs`: check Swift structure, project references, and destination coverage.
- `node scripts/generate-i18n-swift.mjs`: regenerate Swift localization output.
- `xcodebuild -project TireShop.xcodeproj -scheme TireShop -destination 'platform=iOS Simulator,name=iPhone 16' build`: build from the command line when Xcode simulators are installed.

App Store archives and uploads must use a stable Xcode release and its stable SDKs. Never build an App Store archive with beta Xcode. Check the installed version against [Apple's shipping releases](https://developer.apple.com/news/releases/) before building. As of December 28, 2026, `/Applications/Xcode.app/Contents/Developer` is Xcode 27.3 (`27C47`) with iOS 27.3 (`24C60`). The path can also hold a beta. Use `node scripts/app-store.mjs check`, then `archive` and, when requested, `upload`. The script sets `DEVELOPER_DIR` explicitly for both commands and checks the archived app's `DTXcodeBuild`, `DTSDKName` and `DTSDKBuild`. Update the pinned versions and tests only after verifying a new stable release.

For a CLI upload, use a Mac session that can access the login Keychain, Xcode services and Apple. If export stops at `Failed to Use Accounts` before delivery, check Settings → Apple Accounts in that same stable Xcode, restore the team if needed, then retry the same archive once. This recovered 1.0.20. A restricted process may still report `missing Xcode-Username` with a valid account in Xcode. Use the existing authorized account in Organizer if the CLI has no access. Never clear Keychain entries or resubmit a build with an uncertain delivery status. See the README for API key support and recovery.

The README also references `pnpm swift:*` aliases, but this checkout does not currently include a `package.json`; use the direct `node` commands above unless package scripts are restored.

## Coding Style & Naming Conventions

Use Swift 5.10 and iOS 17 APIs. Follow the existing SwiftUI style: 4-space indentation, `PascalCase` for types and views, `camelCase` for properties/functions, and small focused structs/classes grouped by feature. Keep stores as `ObservableObject` classes and inject them through SwiftUI environment objects where existing screens do so. Avoid forced casts; verification checks for `as!`.

## Testing Guidelines

There is no dedicated XCTest target yet. For now, run `node scripts/verify-swift-conversion.mjs` before submitting changes and build the `TireShop` scheme in Xcode or with `xcodebuild`. When adding tests later, prefer XCTest files named after the unit under test, such as `APIClientTests.swift`, and keep test fixtures separate from app source.

## Commit & Pull Request Guidelines

Recent commits use short, imperative summaries, for example `Add 5 native modules toward web UI parity` and `Ignore node_modules and .expo leftovers`. Keep commits focused and outcome-oriented.

Pull requests should include a concise summary, verification steps run, linked issue or task context when available, and screenshots or screen recordings for UI changes. Note any regenerated files, especially `TireShop.xcodeproj/project.pbxproj` or `TireShop/I18nMessages.swift`.

## Security & Configuration Tips

Do not commit credentials, tokens, or local build artifacts. The API base URL is currently hardcoded in `TireShop/APIClient.swift`; discuss configuration strategy before changing production endpoints.
