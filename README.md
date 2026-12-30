# Paper to iPhone

A Mac menu bar app that shows the frame you click in [Paper](https://paper.design) on your iPhone, over your own Wi-Fi.

It presses Paper's own Export shortcut (⇧⌘E), moves the PNG from Downloads to `~/paper-mirror`, and serves it to your phone. It does not use Paper's MCP server or your clipboard. This is an unofficial tool, not made by Paper.

## Build and install

You need an Apple silicon Mac on macOS 15 or later, the Xcode command line tools, and Node.js.

```bash
./app/build.sh
```

This installs `~/Applications/Paper to iPhone.app`. Then:

1. Open the app and allow it under System Settings → Privacy & Security → Accessibility.
2. Click its menu bar icon and scan the QR code with an iPhone on the same Wi-Fi.
3. Click a phone-sized frame on the Paper canvas. Allow access to Downloads when macOS asks.

In Safari, use Share → Add to Home Screen to open it full screen. The link stays the same.

Anyone on your Wi-Fi who has the link can see your recent frames, so don't share it.

## Good to know

- Only frames 320 to 500 points wide and at least 1.5 times as tall are sent. Exports of anything else you click go to the Trash.
- Paper's export format must be PNG, the default.
- The app keeps your last 30 frames.

## Make a DMG

```bash
./app/package.sh "<your Developer ID Application identity>"
```

The DMG lands in `dist/` with Node.js inside, so the other Mac needs nothing else. Notarize it before you share it.
