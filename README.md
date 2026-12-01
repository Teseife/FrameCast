# FrameCast

A local-first macOS studio for demoing a USB-connected iPhone or iPad. It shows the device live in a realistic frame and records it, frame included, with the device's sound, for use in video editors or straight on the web. Built with SwiftUI, AVFoundation, CoreMediaIO, Core Image and CoreGraphics. No login, watermark, subscription or capture server.

**[Download FrameCast](https://sidwelllabs.com/framecast)** (free, signed and notarized, macOS 14 or later). The app updates itself.

![An iPhone recorded in FrameCast, in its frame over a gradient background](docs/images/framed-recording.jpg)

![The FrameCast window: a live iPhone in its frame, with the style and background settings beside it](docs/images/studio.jpg)

**Independent implementation.** FrameCast is not affiliated with Nonstrict or Bezel. It uses an original design and frames drawn in code from public device dimensions. USB capture uses public macOS APIs only. Controlling a wireless iPhone through iPhone Mirroring relies on undocumented behaviour, so a macOS update can break it. Device frame artwork, if you want Apple's, is downloaded by you from Apple and loaded into the app.

## Project status

FrameCast is released: version 1.0 shipped as a signed, notarized download with in-app updates. It builds on macOS 14+ with Xcode 26, and its core geometry has unit tests. Live capture is tested with a real iPhone and iPad; some device paths, listed below, still need more testing.

| Capability | State |
| --- | --- |
| USB iPhone/iPad live mirroring | Implemented and tested with an iPhone and an iPad |
| iPhone · iPad switch, with a count of each kind plugged in, and Model menus that only list that kind's frames | Implemented |
| A popup when a device is plugged in while another is in use, with **Open** to switch to it | Implemented |
| Frames drawn per model (Dynamic Island, notch, home button, buttons, metal band, six finishes) for iPhone 8 through iPhone 17 and recent iPads | Implemented and visually checked |
| Model detected from screen resolution, with a manual override remembered per device | Implemented |
| Load Apple's official product bezel PNG per model; the transparent screen opening is detected automatically | Implemented and tested with synthetic artwork |
| Framed recording with background, padding and device audio | Implemented; verified with synthetic input |
| Backgrounds: presets, any solid colour, or your own picture (fills and crops to fit) | Implemented |
| Output sizes: fit to device, 16:9, 9:16, 1:1, 4:5 and App Store preview (886 × 1920), with a guide on the canvas | Implemented; verified with synthetic input |
| Adjustable device shadow (Off, Soft, Medium, Strong) | Implemented |
| Looping GIF export (15 fps, up to 1200 px) | Implemented; verified with synthetic input |
| MOV (HEVC, transparent when Background is Transparent), MP4 (H.264), WebM (VP9 with alpha, through an ffmpeg bundled in the app; see RELEASING.md) | Implemented and verified |
| Device audio played on the Mac with volume control | Implemented; needs device testing |
| Fit, Actual pixels and True size viewing | Implemented |
| Screen-off / device-suspended notice | Implemented; needs device testing |
| Framed PNG export and copy, screenshot import (PNG, JPEG, HEIC, TIFF) | Implemented |
| Landscape | Implemented (frame turns with the Dynamic Island on the left) |
| Fullscreen, always-on-top, hideable inspector | Implemented |
| Wireless recording through iPhone Mirroring, at the phone's own resolution and about 55 fps | Implemented and tested on an iPhone 17 |
| MCP server so Claude Code and Codex can drive the phone, direct the camera and film takes | In development, off by default (see below) |
| Wireless AirPlay receiver, Apple TV | **Not implemented**: no public macOS API for an AirPlay receiver |

## Wireless and agents

FrameCast can use Apple's iPhone Mirroring window as a source, with no cable: choose **iPhone Mirroring (wireless)** under **Device**. It needs macOS 15 or later, iOS 18 or later and the same Apple Account on both devices, and Apple doesn't offer it in the EU. The phone stays locked, and the Mirroring window has to stay visible at full size, which Stage Manager prevents by shrinking it into its strip when another app comes forward. FrameCast needs the Screen Recording permission for this.

**Agent control is unfinished and off by default.** Released builds leave it out entirely, and so does a normal `tools/build-mac.sh` build. To try it, build with `FRAMECAST_AGENT_CONTROL=1 bash tools/build-mac.sh`, which makes a Debug build with the toggle and the MCP socket. It has known security gaps, listed in [SECURITY.md](SECURITY.md#agent-control-known-gaps), so only turn it on with apps you trust on the Mac. The switch is `FeatureFlags.agentControl`, set by the `AGENT_CONTROL` compilation condition.

With **Let coding agents use iPhone** turned on, Claude Code and Codex can control the phone through FrameCast's MCP server, which needs the Accessibility permission too. Turning it on asks for both permissions, and you may need to reopen FrameCast after allowing Screen Recording. `tools/build-mac.sh` signs with your Apple Development certificate when you have one, so permissions survive rebuilds; without one the build is ad-hoc signed and macOS asks again each time. The toggle shows buttons that copy the setup command for each agent. The agent explores the app, writes the flow as a shot script, and FrameCast plays it at a human pace while recording, so the model's thinking time never reaches the video.

```json
{
  "autoZoom": 1.7,
  "steps": [
    {"tap": "New York"},
    {"waitFor": "Conditions"},
    {"swipe": "up"},
    {"camera": {"zoom": 2.2, "x": 0.5, "y": 0.3}},
    {"hold": 1},
    {"camera": "fit"},
    {"home": true}
  ]
}
```

During a take the agent moves the Mac's real cursor, so leave the Mac alone. **Esc** stops a take, and a take that stops or loses focus is thrown away. Agents can't get past a locked Mirroring window, can't open apps on the blocked list (Wallet and Passwords by default, set with the `agentBlockedApps` default), and won't overwrite an existing file.

| Tool | Does |
| --- | --- |
| `phone_status`, `phone_screenshot`, `read_screen` | See the phone. On-screen text comes with tap positions |
| `phone_tap`, `phone_long_press`, `phone_swipe`, `phone_drag` | Touch, by visible text or position |
| `phone_type`, `phone_key`, `phone_home`, `phone_app_switcher`, `phone_open_app` | Keyboard and navigation |
| `wait_for` | Wait for text to appear or disappear |
| `set_scene` | Background, padding, video shape, shadow, frame style |
| `film_shot`, `start_recording`, `stop_recording` | Record a take to a file |
| `review_video` | See a contact sheet of a take and decide whether to reshoot |

**Known limits.** There is no element tree, so targets are found by reading the screen. iOS hides the on-screen keyboard during Mirroring. After a launch from Spotlight, iOS can stop accepting keys while taps keep working; `phone_open_app` then reports it, and the agent can tap the app's icon instead. Pinch and rotate aren't implemented. Face ID and hardware buttons are out of reach. Phone sound through Mirroring has not been verified. The input layer relies on undocumented behaviour of iPhone Mirroring, so a macOS update can break it.

## Build and run

Requirements: macOS 14 or later, Xcode, and XcodeGen. ffmpeg is optional and only needed for WebM.

```bash
brew install xcodegen ffmpeg
bash tools/build-mac.sh
open ~/Applications/FrameCast.app
```

The script keeps one copy: it signs the new build, quits FrameCast if it's running, replaces `~/Applications/FrameCast.app` and reopens it. Set `INSTALL_DIR` to install somewhere else. Build output goes to `~/Library/Caches/FrameCast`, and the script lists any other copies it finds so you can delete them, because they can confuse macOS when it grants permissions.

To edit in Xcode, run `xcodegen generate` then `open FrameCast.xcodeproj`.

## Using it

1. Connect an **unlocked** iPhone or iPad with a data-capable cable and tap **Trust This Computer**.
2. Launch FrameCast and allow the Camera permission (the device screen) and Microphone permission (the device's sound).
3. Choose **iPhone** or **iPad** at the top of **Device**, then pick the device. Check **Model** shows your device; choose it from the list if not. Plugging in another device while one is in use shows a popup; click **Open** to switch to it.
4. Style it under **Frame** and **Background**. For an exact match, download Apple's product bezels from [Apple Design Resources](https://developer.apple.com/design/resources/#product-bezels), then **Frame artwork → Load…** the PNG for your model. Check Apple's terms for how you use that artwork.
5. Choose a **Recording** format, then **Record** (⇧⌘R) and **Stop**. You're asked where to save.

| Format | Use it for |
| --- | --- |
| MOV | Final Cut, Cap, Diffusion Studio and other editors. With the Transparent background the device floats over whatever you put under it. |
| MP4 | Anywhere, including web pages. No transparency. |
| WebM | Transparent video in browsers: web pages, HyperFrames. Needs ffmpeg. |
| GIF | READMEs, docs and chat. Loops, no sound, 15 fps. Gradients may band. |

### Screenshots

The **Screenshot** tab makes polished stills. Under **Source**, choose **Image** to use a file you drop in, choose or paste (⌘V), or **Phone** to take a picture of a connected device.

- **Style:** **Frame** puts the device around your picture. **Rounded** (soft corners and a shadow) and **Plain** leave the device out and keep the picture's own shape, so landscape shots and Mac screenshots work too.
- **Background:** Aurora, Sunset, Ocean and Blossom are soft colour washes for a finished, marketing look. Any background works.
- **Capture:** **Whole** saves everything in the Output size. **View** saves only your shot: the frame on the small map. Drag its corners to fit it around the part you want and drag inside it to move it, or lock it to 16:9, 1:1, 4:5 or 9:16. The canvas zooms so the shot fills it, and the picture stays as sharp as the source. The same choice applies to Live exports and recordings; a recording locks the frame's shape, but you can still move it.

Other shortcuts: ⌘E export framed PNG, ⇧⌘C copy it, ⌘O import a screenshot, ⌘V paste one, ⌘R refresh devices, ⌥⌘S show or hide the inspector. Keep Window on Top is in the View menu.

**Troubleshooting:** If the device isn't listed, open QuickTime Player → File → New Movie Recording and check whether its source menu shows the iPhone. If QuickTime can't see it either, check the cable, hub, Trust prompt and that the phone is unlocked. If QuickTime works but FrameCast doesn't, please open an issue with your macOS and iOS versions and device model.

## Architecture

```text
CoreMediaIO: enable iOS screen capture devices
    ↓
AVCaptureSession (muxed device input)
    ├── AVCaptureVideoPreviewLayer ──→ SwiftUI DeviceCanvas (underlay · masked screen · overlay)
    ├── AVCaptureVideoDataOutput ─┬─→ latest frame → framed PNG / clipboard
    │                             └─→ FrameCompositor (Core Image) → MovieRecorder (AVAssetWriter)
    ├── AVCaptureAudioDataOutput ────→ MovieRecorder (AAC)
    └── AVCaptureAudioPreviewOutput ─→ Mac speakers
MovieRecorder → MOV / MP4, or transparent MOV → WebMConverter (ffmpeg, VP9 + alpha)
```

- `Sources/FrameCastCore/DeviceProfile.swift`: device catalog (resolution, density, corner radius, borders, cutout, buttons) and model matching.
- `Sources/FrameCastCore/FrameLayout.swift`: frame geometry, landscape rotation and on-screen sizing. Portable and unit tested.
- `Sources/FrameCastApp/FrameCompositor.swift`: draws frame layers once and composes each video frame on the GPU. Shared by preview, PNG and video.
- `Sources/FrameCastApp/MovieRecorder.swift`: AVAssetWriter recorder and WebM conversion.
- `Sources/FrameCastApp/CustomFrame.swift`: imports frame artwork and finds its screen opening.
- `Sources/FrameCastApp/CaptureCoordinator.swift`: device discovery, session, audio, recording and screen-state detection.
- `Sources/FrameCastApp/StudioView.swift`: window, preview and settings.
- `Sources/FrameCastApp/StudioSettings.swift`: backgrounds, finishes, formats and per-device settings.

## Continuous integration

`.github/workflows/build.yml` runs on every pull request and on `main`: the Swift tests, a parse of every app source file, checks on the icon and the credits, and a full Release build with the bundled ffmpeg on GitHub's `macos-26` runner. It builds nothing for download. Releases are built, signed and notarized on a Mac by `tools/release.sh` (see [RELEASING.md](RELEASING.md)), so CI never holds a signing certificate or the update key.

## Privacy

FrameCast has no account and no server of its own. Recordings and screenshots stay on your Mac. Two things are sent, and both can be turned off in **Settings → Privacy**:

- **Crash reports** (Sentry), on unless you turn them off: where the app crashed or hung, the app and macOS versions and the Mac model. File names and paths are removed. See `Sources/FrameCastApp/CrashReporting.swift`.
- **Anonymous usage counts** (PostHog), such as "a recording was saved": a random ID made on your Mac, never recordings, file names, device names or your IP address. Every event is listed in `Sources/FrameCastApp/Analytics.swift`.

Builds you make yourself from source send neither, unless you launch them with `-crashReportsInDebug YES` or `-analyticsInDebug YES`. If you distribute your own build, replace the Sentry DSN and PostHog token with your own.

## Roadmap

1. Keep testing with real iPhones and iPads: audio, rotation, reconnects, sleep/wake and lock.
2. Tune drawn frame proportions against real devices.
3. Finish agent control, starting with the open security issues.
4. Explore wireless options within public APIs.

## Contributing

Bug reports, fixes and frame corrections are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md). To report a security problem, follow [SECURITY.md](SECURITY.md) rather than opening a public issue.

## License

The code is MIT licensed. See [LICENSE](LICENSE). Copyright applies only to original FrameCast code and assets. Other product names are the trademarks of their respective owners.

The license covers the code, not the FrameCast name or icon. You're welcome to fork and change FrameCast, but please give a version you distribute a different name and icon, so nobody mistakes it for the official app.
