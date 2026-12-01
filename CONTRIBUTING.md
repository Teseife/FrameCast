# Contributing to FrameCast

Thanks for helping. Bug reports, fixes and corrections to the device frames are all welcome.

## Before you start

- **Bugs:** open an issue with your macOS and iOS versions, the device model, and what you expected to happen.
- **New features:** open an issue first to talk it through, so you don't spend time on something that won't fit.
- **Security problems:** don't open an issue. Follow [SECURITY.md](SECURITY.md).

## Building

You need macOS 14 or later, Xcode 26 and XcodeGen.

```bash
brew install xcodegen
bash tools/build-mac.sh
```

That builds a Debug copy, signs it with your Apple Development certificate if you have one, and installs it at `~/Applications/FrameCast.app`. To work in Xcode, run `xcodegen generate` and open `FrameCast.xcodeproj`. The project file is generated from `project.yml`, so change `project.yml`, not the Xcode project.

WebM export needs ffmpeg: `brew install ffmpeg`, or build the bundled one with `tools/build-ffmpeg.sh` (see [RELEASING.md](RELEASING.md)).

Builds you make yourself don't send crash reports or usage data.

## Checking your change

```bash
bash tools/check-source.sh
```

It runs the unit tests and the same source checks CI runs. Logic that doesn't need AppKit or a device, like frame geometry and the device catalog, lives in `Sources/FrameCastCore` with tests in `Tests/FrameCastCoreTests`. Please add a test there when you change it.

Then try your change in the app. Say in the pull request what you tested and on which devices, and include a screenshot or short recording for anything visible.

## Pull requests

- Keep each pull request to one change, branched from `main`.
- Match the style around you. Comments say why, not what.
- CI must pass and the maintainer reviews every pull request before it merges. For a first-time contributor, CI waits until the maintainer approves the run.
- Don't change version numbers, the update feed, signing settings or `tools/release.sh` unless the change is about them.

By contributing you agree that your work is licensed under the [MIT License](LICENSE).
