# DropPort

Send files between your iPhone and any browser over local Wi-Fi — fully offline.

[![iOS CI](https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml/badge.svg)](https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-6E6E73)](LICENSE)
![Swift 6](https://img.shields.io/badge/Swift-6%20%2F%20SwiftUI-F05138)
![iOS 18+](https://img.shields.io/badge/iOS-18.0%2B-0A66FF)

**Links:** [Unsigned iOS `.ipa` Releases](https://github.com/aldxynnn/dropport/releases) · [Changelog](CHANGELOG.md)

---

**What:** An iPhone app that lets you send files between your iPhone and any computer browser on the same Wi-Fi — fully offline.

**Why:** AirDrop only works between Apple devices. Sending a big video from an iPhone to a Windows laptop usually means cables, cloud uploads, or installing extra apps.

**Key decisions**
- **A small web server inside the iPhone app (`Network.framework`)** — the computer only needs a browser, nothing to install.
- **Streaming files straight to disk** — uploads stream in 64 KiB chunks and downloads stream in 128 KiB chunks with backpressure, so large 4K videos don't fill up memory.
- **6-digit PIN & QR pairing** — other people on the same Wi-Fi can't access your files; verification uses constant-time comparison, per-client rate limiting, and `HttpOnly` session cookies.
- **No third-party libraries** — built with Apple frameworks only.

**What I learned**
- How HTTP/1.1 works at a low level (header framing, byte ranges, chunked streaming).
- iOS memory limits, background lifecycle, and App Group handoff.

**How I built this:** AI-assisted development. I owned the design and testing on real devices.

---

## Screenshots

| iOS Portal (QR & PIN) | Dynamic Island & Share Sheet | Browser Web Portal |
| :---: | :---: | :---: |
| <img src="docs/screenshots/ios-portal.png" alt="DropPort iOS Portal" width="220" /> | <img src="docs/screenshots/dynamic-island.jpg" alt="DropPort Dynamic Island and Share Sheet" width="220" /> | <img src="docs/screenshots/web-portal.png" alt="DropPort Web Portal" width="400" /> |

---

## Core Features

- **iPhone → Browser downloads:** Pick photos, videos, or files and download them in any browser with HTTP `Range` (`206 Partial Content`) resume support.
- **Browser → iPhone uploads:** Drag and drop files into the browser to stream straight to disk (`Files → On My iPhone → DropPort → DropPort Received`), with QuickLook preview and Save to Photos.
- **QR code & 6-digit PIN pairing:** Scan the QR code or enter the local IP and 6-digit PIN from any device on the same Wi-Fi or hotspot.
- **Shared clipboard:** Send links, notes, or code snippets in either direction with ETag-polled sync.
- **100% offline web UI:** The companion web portal is served directly from the iOS app bundle with no external CDNs or accounts.

---

## Architecture

```mermaid
flowchart LR
    subgraph iPhone["iPhone (iOS 18+ · Apple Frameworks Only)"]
        APP["DropPort App (SwiftUI)"]
        SRV["Local HTTP/1.1 Server (Network.framework NWListener)"]
        DISK[("iOS Storage (Files App / Staging)")]
        APP <-->|"State & Auth"| SRV
        SRV <-->|"Chunked Backpressure Streams"| DISK
    end

    subgraph LAN["Local Wi-Fi / Hotspot (Offline)"]
        WEB["Any Browser (Embedded HTML/CSS/JS)"]
    end

    SRV <-->|"HTTP/1.1 · QR Token / 6-Digit PIN · HttpOnly Cookie"| WEB
```

Key security details: strict byte-level HTTP/1.1 parser (`HTTPRequestParser`), filename sanitization against path traversal and Zip Slip (`FilenameSanitizer`), opaque UUID file IDs, and offline CSP headers.

---

## Tech Stack

- **Language & UI:** Swift 6, SwiftUI (`@Observable`), iOS 18.0+
- **Frameworks:** `Network`, `CryptoKit`, `SwiftData`, `WidgetKit`, `ActivityKit`, `CoreImage`, `PhotosUI`, `QuickLook`, `Testing`
- **Third-Party Dependencies:** None

---

## Getting Started

1. Clone the repo and open `DropPort.xcodeproj` in Xcode 16+ (targeting iOS 18.0+):
   ```bash
   git clone https://github.com/aldxynnn/dropport.git
   cd dropport
   open DropPort.xcodeproj
   ```
2. Select an iOS 18+ Simulator or physical iPhone and run (`⌘R`).
3. Tap **Start Portal**, then scan the QR code or open `http://<lan-ip>:<port>` (or `http://127.0.0.1:<port>` on Simulator) in any browser.

Pre-built unsigned `.ipa` files are available under [GitHub Releases](https://github.com/aldxynnn/dropport/releases) for sideloading via AltStore, SideStore, or Sideloadly.

---

## Testing

```bash
xcodebuild test \
  -project DropPort.xcodeproj \
  -scheme DropPort \
  -only-testing:DropPortTests \
  -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

---

## Extras

- **iOS Share Extension (`Share to DropPort`):** Send photos, videos, or links directly from other iOS apps into the transfer queue.
- **Live Activity & Dynamic Island:** Shows live portal status, LAN address, and transfer progress on Lock Screen and Dynamic Island.
- **Download All (`.zip`):** Pure-Swift streaming ZIP (`STORE` + CRC32) bundle when sharing 2+ files.
- **On-device transfer history (`SwiftData`) & haptics:** Local transfer log with one-tap clear and tactile feedback.

---

## License

MIT — see [LICENSE](LICENSE).
