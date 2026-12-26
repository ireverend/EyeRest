# EyeRest

A lightweight, native macOS menu bar app built in pure Swift (SwiftUI + AppKit) to remind you to rest your eyes following the **20-20-20 rule**.

## Features

- **Menu Bar Controls & Countdown:** Minimal `eye.fill` / `eye.slash` status icon with an optional remaining-minutes indicator (`18m`), popover countdown, and Start/Pause, Take Break Now, and Reset actions.
- **Customizable Intervals:** Configurable work intervals (15, 20, 30, 45 min, or custom), break durations (15, 20, 30, 60 sec), and delay duration (default 5 min), persisted via `UserDefaults`.
- **10-Second Pre-Break Warning Pill:** Non-intrusive floating pill at the top center of your active display with one-click **Delay 5m** and **Skip** controls.
- **Multi-Monitor Frosted-Glass Break Overlay:** Smoothly fades across all connected displays with a calm *"Look 20 feet away"* reminder, live circular progress ring, Skip/Delay buttons, `Esc` shortcut, and optional completion chime.
- **Smart Auto-Pause (Zero Extra Permissions):** Automatically pauses on sleep/lock, after 2 minutes of user inactivity, and during full-screen apps/videos—without requiring Screen Recording or Accessibility permissions.
- **Launch at Login:** Native login item support via `SMAppService.mainApp`.

## Requirements

- macOS 13.0 (Ventura) or later
- Swift 6.0+ / Xcode Command Line Tools

## Build & Install

Compile the release binary:

```bash
swift build -c release
```

Bundle and install `EyeRest.app` into `/Applications`:

```bash
./scripts/bundle.sh
open /Applications/EyeRest.app
```

## License

Copyright © 2026 ireverend
