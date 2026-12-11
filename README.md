# CatCommander

A free, open-source dual-panel file manager for macOS in the tradition of Total Commander,
written in Swift with AppKit.

## Requirements

- macOS 14 or later
- Xcode 27 or later

## Build and run

Open `CatCommander.xcodeproj` in Xcode and run the `CatCommander` scheme, or build from the
command line:

```bash
xcodebuild -project CatCommander.xcodeproj -scheme CatCommander -configuration Debug build
```

## Packaging

```bash
./build-macos-app.sh          # build/CatCommander.app (Release, universal)
./build-macos-app.sh --dmg    # also build/CatCommander-<version>.dmg
```

The app is signed ad-hoc by default, which is enough to run it locally. To distribute it,
set `SIGN_IDENTITY` to a Developer ID Application identity; the hardened runtime is already on.
