# Releasing FrameCast

## Version numbers

Both live in `project.yml`, under `settings.base`, and Xcode copies them into the app's Info.plist.

| Setting | Info.plist key | Example | Who sees it |
| --- | --- | --- | --- |
| `MARKETING_VERSION` | `CFBundleShortVersionString` | `1.0.0` | Users, in About FrameCast and on the download page |
| `CURRENT_PROJECT_VERSION` | `CFBundleVersion` | `1` | Sparkle, which compares it to find updates |

Rules:

- **Raise `CURRENT_PROJECT_VERSION` by 1 for every release that goes out**, even a quick fix. Never reuse or lower it, or installed copies won't see the update.
- `MARKETING_VERSION` follows `major.minor.patch`. Use patch (1.0.1) for fixes, minor (1.1.0) for new features, and major (2.0.0) for big changes.
- Tag each release in the releases repo as `v` plus the marketing version, e.g. `v1.0.0`.

To check a build:

```bash
plutil -extract CFBundleShortVersionString raw ~/Applications/FrameCast.app/Contents/Info.plist
plutil -extract CFBundleVersion raw ~/Applications/FrameCast.app/Contents/Info.plist
```

## Updates (Sparkle)

FrameCast checks `https://teseife.github.io/FrameCast-releases/appcast.xml` about once a day and from **FrameCast → Check for Updates…**. Sparkle installs an update only if its signature matches `SUPublicEDKey` in `Resources/FrameCast-Info.plist`.

- **The update key.** The private half is in the login keychain of the Mac that ran `generate_keys`, with a backup kept outside both repos. `generate_appcast` reads it from the keychain. If the key is lost, installed copies can never be updated again, so keep the backup safe. Never commit it.
- **Sparkle's tools** come with the package: `~/Library/Caches/FrameCast/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/` (`generate_keys`, `generate_appcast`, `sign_update`).
- **Debug builds** share the release's bundle ID, so they never check in the background, only from the menu. Set `FRAMECAST_FEED_URL` to point one at a test feed.

### Testing an update locally

1. Build a newer copy (`xcodebuild … MARKETING_VERSION=1.0.1 CURRENT_PROJECT_VERSION=2`), sign it, and put it in a DMG inside an empty `feed/` folder.
2. Run `generate_appcast --download-url-prefix http://127.0.0.1:8765/ feed/` to sign it and write `feed/appcast.xml`.
3. Serve the folder with `python3 -m http.server 8765 --bind 127.0.0.1 --directory feed`.
4. Start an older Debug copy with `FRAMECAST_FEED_URL=http://127.0.0.1:8765/appcast.xml` set, then choose **Check for Updates…**.

## Bundled ffmpeg (WebM export)

WebM export runs a small ffmpeg bundled at `FrameCast.app/Contents/Helpers/ffmpeg`, so it works without Homebrew. It isn't committed. Build it once per Mac, and again whenever the pinned versions in the script change:

```bash
brew install nasm pkgconf
tools/build-ffmpeg.sh
```

That writes `Vendor/ffmpeg/` (gitignored): a universal arm64 + x86_64 binary for macOS 14+ (about 10 MB), plus the licence texts that are copied into `Contents/Resources/Licenses/`. It's LGPL ffmpeg with BSD libvpx (VP9) and libopus, with only what WebM export uses. If `Vendor/ffmpeg/ffmpeg` is missing, Xcode warns and the app falls back to a Homebrew ffmpeg. Setting `FRAMECAST_REQUIRE_FFMPEG=1` makes it a build error, which CI and release builds use.

## Credits

About FrameCast shows `© 2026 Sidwell Labs` (`INFOPLIST_KEY_NSHumanReadableCopyright` in `project.yml`) and the licence notices in `Resources/Credits.html`. That file is generated. Whenever a Swift package or the bundled ffmpeg is added or updated, build once so the packages are checked out, then run:

```bash
tools/make-credits.py
```

`tools/check-source.sh` (and so CI) fails if a package in `project.yml` has no credits.

## Making a release

`tools/release.sh` turns `main` into a notarized DMG plus an updated `appcast.xml`. It publishes nothing until you run it again with `--publish`.

### Once per Mac

- The **Developer ID Application: thomas seife (G3Z9744R2J)** certificate in the login keychain.
- The **notary profile**. Make an app-specific password at [account.apple.com](https://account.apple.com) (Sign-In and Security), then run this and paste the password when it asks:

  ```bash
  xcrun notarytool store-credentials framecast-notary --apple-id <your Apple ID> --team-id G3Z9744R2J
  ```

- The **Sparkle update key** in the login keychain (see Updates above).
- The **bundled ffmpeg**: `tools/build-ffmpeg.sh` (see above).
- The **Sentry CLI**, signed in to the Sidwell Labs organization, so each release's debug symbols reach Sentry: `curl https://cli.sentry.dev/install -fsS | bash`, then `sentry auth login`.
- XcodeGen and the GitHub CLI, signed in: `brew install xcodegen gh`.
- Xcode's command line tools, for `SetFile`: `xcode-select --install`.
- **Finder automation.** The first run lays out the DMG's window with Finder, and macOS asks to let your terminal (or Claude) control Finder. Allow it. If you said no, turn it back on in System Settings → Privacy & Security → Automation.

### Each release

1. On `main`, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml` (see Version numbers), merge, and pull.
2. Run:

   ```bash
   tools/release.sh
   ```

   Add `--notes docs/release-notes/<version>.html` to show release notes in the update window and on the GitHub Release. Keep them short and plain: they are what users read before updating. It takes about 10 minutes, most of it Apple's notary service. It stops at the first problem, saying what's wrong.
3. Try the DMG it made: open it, drag FrameCast to Applications, and start it. macOS should open it without a warning.
4. Publish:

   ```bash
   tools/release.sh --publish
   ```

   It asks first, then creates the GitHub Release `v1.0.0` on Teseife/FrameCast-releases with the DMG, and then pushes `appcast.xml` there. Installed copies see the update once GitHub Pages serves the new appcast, a few minutes later.

### What the script does

1. **Checks** that `main` is clean and matches GitHub, the certificate and notary profile exist, ffmpeg is built, and the version isn't in the appcast or on GitHub yet.
2. **Builds** the Release configuration with `FRAMECAST_REQUIRE_FFMPEG=1`, in `~/Library/Caches/FrameCast/ReleaseDerivedData`.
3. **Uploads the debug symbols** (dSYMs) to the `sidwell-labs/framecast` Sentry project, so crash reports from this build show function names and lines, and keeps a copy in `dSYMs/`. It checks that the app's symbols went up for both arm64 and x86_64.
4. **Signs** inside out, each with hardened runtime and a secure timestamp: ffmpeg and `framecast-mcp`, Sparkle's XPC services, `Autoupdate` and `Updater.app`, Sparkle.framework, and the app last with `Resources/FrameCast.entitlements`. It never uses `--deep`. Then it checks every executable is signed by the team, with hardened runtime and a timestamp.
5. **Notarizes** the app and staples it, so a copy dragged out of the DMG opens offline. If Apple refuses, it prints Apple's log, which names each problem.
6. **Makes the DMG** with `tools/make-dmg.sh` (see The DMG window), then signs, notarizes and staples it, and asks Gatekeeper (`spctl`) about both.
7. **Updates the appcast**: `generate_appcast` signs the DMG with the update key (macOS may ask to let it use the keychain) and adds an item pointing at `https://github.com/Teseife/FrameCast-releases/releases/download/v<version>/FrameCast-<version>.dmg`. Earlier items stay.

Everything lands in `~/Library/Caches/FrameCast/Release/<version>/`: `FrameCast.app`, `FrameCast-<version>.dmg`, `feed/appcast.xml`, `dSYMs/` and `release-info.txt` (commit and SHA-256).

### The DMG window

Opening the DMG shows a window with FrameCast on the left, an Applications shortcut on the right and an arrow between them, over warm paper with the icon's coral sweep along the bottom.

- **The art** is drawn by `Resources/DMG/make-background.swift`, which writes `background.png`, `background@2x.png` and `background.tiff` (both sizes in one file, so Retina screens get the sharp one). After changing it, run `swift Resources/DMG/make-background.swift` and commit all four files.
- **It stays light in dark mode on purpose.** Finder draws icon labels in black over a background picture whatever the appearance, so a dark background would hide them.
- **The layout** is in `tools/make-dmg.sh`: it builds a writable image, has Finder (AppleScript) set the window size, hide the toolbar, status bar and path bar, set 128-point icons and the background, and place the icons, then compresses it. The icon positions there must match the arrow in the art. The hidden `.background` folder sits outside the window, so nobody sees it unless their Mac shows hidden files. Those Macs get scroll bars. No spot inside the window fits it without covering the art or making Finder shift the icons off the arrow. It needs a logged-in session, and no other volume named FrameCast mounted.
- **To try a change** without a release: `tools/make-dmg.sh ~/Applications/FrameCast.app /tmp/test.dmg`, then open the DMG.

### Options

| Option | Use |
| --- | --- |
| `--preflight` | Only the checks. |
| `--skip-notarize` | Build and sign without notarizing, to test signing before the notary profile exists. `--publish` refuses the result. |
| `--allow-dirty` | Build with uncommitted changes or from another branch, for a test. |
| `--notes FILE` | Release notes, Markdown or HTML. |
| `--publish` | Publish what the last run built. Builds nothing. |

If the release goes wrong after publishing, don't reuse its numbers: raise both and release again.
