# Security

## Reporting a problem

Please don't open a public issue for a security problem. Report it privately through GitHub instead: on the repository's **Security** tab, choose **Report a vulnerability**. Only the maintainer can see the report.

Include what you found, the FrameCast version (**FrameCast → About FrameCast**) and macOS version, and the steps to reproduce it. You'll get a reply within a week. Once a fix is released, the report can be published with credit to you if you'd like.

## Supported versions

Only the latest release gets security fixes. FrameCast updates itself, so installed copies receive them automatically unless updates were turned off in Settings.

## What's in scope

- The app as released: capture, recording, export, the bundled ffmpeg, and updates (Sparkle).
- How releases are signed, notarized and delivered.
- Agent control (the MCP server and `framecast-mcp`). It's unfinished and left out of released builds. The gaps below are already known; other findings are welcome.

Out of scope: problems that need an attacker who already controls your Mac account, and builds that weren't made by `tools/release.sh` from this repository.

## Agent control: known gaps

These apply only to a build made with `FRAMECAST_AGENT_CONTROL=1` while **Let coding agents use iPhone** is on. They'll be fixed before agent control ships.

- Any app running under your Mac account can connect to the agent socket and use the phone tools. There's no per-client approval yet.
- Agent input goes through the Mac's shared event stream. If another window takes focus during a gesture or while typing, later events can reach that app.
- The blocked-apps list (Wallet and Passwords by default) only stops opening those apps by name. Agents can still reach them by tapping.
- Agent exports check that the destination doesn't exist, but a file created at that path in the meantime can be replaced. `review_video` can read any video file you can.
- Some argument limits and socket limits are still missing, and a recording that finishes after its 180-second wait has timed out can crash the app.

## How releases are protected

Releases are built on the maintainer's Mac, signed with a Developer ID certificate, hardened, notarized by Apple and stapled. Updates are only installed if they're signed with FrameCast's update key, which never leaves that Mac. CI builds nothing for download and has no access to either key. See [RELEASING.md](RELEASING.md).
