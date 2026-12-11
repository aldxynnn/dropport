# DropPort

Offline LAN file, 4K video, and clipboard transfer between an iPhone and any computer browser over local Wi-Fi — built with Apple frameworks only.

[![iOS CI](https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml/badge.svg)](https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-6E6E73)](LICENSE)
![Swift 6](https://img.shields.io/badge/Swift-6%20%2F%20SwiftUI-F05138)
![iOS 18+](https://img.shields.io/badge/iOS-18.0%2B-0A66FF)

**Unsigned iOS `.ipa` Releases:** [GitHub Releases](https://github.com/aldxynnn/dropport/releases) · **Changelog:** [CHANGELOG.md](CHANGELOG.md)

---

## Overview & Key Engineering Decisions

AirDrop only works between Apple devices, so transferring large photos or 4K videos from an iPhone to a Windows PC or Linux laptop usually requires USB cables, cloud uploads, or installing companion apps on both machines.

DropPort embeds a custom HTTP/1.1 streaming server inside a native SwiftUI iOS app using Apple's `Network.framework` (`NWListener`). Any nearby device on the same Wi-Fi or personal hotspot simply opens a browser, scans the QR code (or enters the 6-digit PIN), and transfers files at LAN speed — completely offline:

- **Byte-level HTTP/1.1 server with zero third-party packages:** `HTTPRequestParser` enforces 16 KiB header caps, strict `\r\n\r\n` framing, and RFC 9110 single byte-range (`206 Partial Content`) parsing for resumable downloads.
- **Disk-backed chunked streaming with backpressure:** Uploads stream 64 KiB socket chunks straight to `.part` files (with free-space checks returning `507 Insufficient Storage`), and downloads read 128 KiB disk chunks gated on `NWConnection` backpressure — keeping RAM flat even on multi-gigabyte 4K videos.
- **Session security on shared Wi-Fi:** Each portal generates a 256-bit QR token and a 6-digit PIN verified in constant time (SHA-256 via `CryptoKit`), with per-client rate limiting (`429 Too Many Requests`), `HttpOnly; SameSite=Strict` cookies, strict offline CSP, and `FilenameSanitizer` defense against path traversal and Zip Slip.
- **Swift 6 strict concurrency:** Uses `@MainActor` UI state (`@Observable`) with explicit `nonisolated` networking, storage, and archive cores.

---

## Screenshots

| iOS Portal (QR & 6-Digit PIN) | Dynamic Island & Share Sheet | Browser Web Portal |
| :---: | :---: | :---: |
| <img src="docs/screenshots/ios-portal.png" alt="DropPort iOS Portal" width="220" /> | <img src="docs/screenshots/dynamic-island.jpg" alt="DropPort Dynamic Island and Share Sheet" width="220" /> | <img src="docs/screenshots/web-portal.png" alt="DropPort Web Portal" width="400" /> |

---

## Core Capabilities

- **Self-contained browser UI:** Single-page HTML/CSS/JS served directly from the iOS app bundle (no CDNs, no external fonts, Light & Dark mode).
- **Bidirectional large-file streaming:** Pick media via `PhotosPicker` or `fileImporter` to download from any browser with `Range` resume support, or drag-and-drop uploads from a browser straight into **Files → On My iPhone → DropPort → DropPort Received** with QuickLook preview and Save to Photos.
- **Live shared clipboard:** Send URLs, code snippets, or notes in either direction with ETag-polled sync.
- **Automatic Wi-Fi / Hotspot discovery:** Detects local IPv4 (`en0`/`bridge100`), provides a Simulator `127.0.0.1` helper banner, and cleans up orphaned `.part`/staging files on lifecycle transitions.

---

## System Architecture

```mermaid
flowchart LR
    subgraph iPhone["iPhone (iOS 18+ · Apple Frameworks Only)"]
        SE["Share Extension (Disk-Streamed Handoff)"]
        APP["DropPort App (SwiftUI · @Observable · SwiftData)"]
        SRV["Local HTTP/1.1 Server (Network.framework NWListener)"]
        DISK[("iOS Storage (Files App · Staging)")]
        SE -->|"App Group / Fallback"| APP
        APP <-->|"State · Auth · Transfers"| SRV
        SRV <-->|"64/128 KiB Backpressure Chunks"| DISK
    end

    subgraph LAN["Local Wi-Fi / Personal Hotspot (Offline)"]
        WEB["Any Nearby Browser (Embedded HTML/CSS/JS)"]
    end

    SRV <-->|"HTTP/1.1 · QR Token / 6-Digit PIN · HttpOnly Cookie"| WEB
```

---

## Project Layout

```text
Shared/                              # Cross-target core shared by app & extensions
├── FilenameSanitizer.swift          # Path traversal, Zip Slip & RFC 5987 filename defense
├── ShareHandoffStore.swift          # App Group / local fallback disk-streamed handoff queue
└── DropPortActivityAttributes.swift # ActivityKit attributes & progress formatters

DropPort/                            # Main iOS app target (Swift 6 / SwiftUI)
├── Models/                          # Sendable domain models & SwiftData TransferHistoryRecord
├── Security/SessionSecurity.swift   # 256-bit token, 6-digit PIN, cookies & rate limiting
├── Networking/                      # HTTPRequestParser, HTTPResponseBuilder, LocalHTTPServer,
│                                    # HTTPConnectionHandler, StreamingZIPArchive, LocalNetworkAddress
├── Storage/                         # PortalStorageManager, QRCodeGenerator
├── State/                           # PortalController, PortalLiveActivityManager
├── Views/                           # SwiftUI views (Beacon, Files, Clipboard, History)
└── WebPortal/DropPortPortal.html    # Embedded offline companion Web UI

DropPortShareExtension/              # iOS Share Sheet extension ("Share to DropPort")
DropPortLiveActivity/                # WidgetKit + ActivityKit Lock Screen & Dynamic Island UI
DropPortTests/DropPortTests.swift    # Swift Testing unit test suites
```

---

## Building & Testing

1. Open `DropPort.xcodeproj` in **Xcode 16+** (targeting **iOS 18.0+**):
   ```bash
   git clone https://github.com/aldxynnn/dropport.git
   cd dropport
   open DropPort.xcodeproj
   ```
2. Select an iOS 18+ Simulator or physical iPhone, run (`⌘R`), and tap **Start Portal**.
3. Run unit tests via CLI:
   ```bash
   xcodebuild test \
     -project DropPort.xcodeproj \
     -scheme DropPort \
     -only-testing:DropPortTests \
     -parallel-testing-enabled NO \
     -destination 'platform=iOS Simulator,name=iPhone 16'
   ```

Pre-built unsigned `.ipa` builds (including both app extensions) are attached to [GitHub Releases](https://github.com/aldxynnn/dropport/releases) for sideloading via AltStore, SideStore, or Sideloadly.

---

## Additional Features

- **iOS Share Extension (`Share to DropPort`):** Disk-streamed handoff (`loadFileRepresentation`) from Photos, Safari, or Files within iOS extension memory limits.
- **Live Activity & Dynamic Island:** Real-time portal status, pairing PIN, and transfer throughput across Lock Screen, StandBy, and Dynamic Island (`WidgetKit` + `ActivityKit`).
- **Pure-Swift streaming ZIP (`GET /api/files/archive.zip`):** Zero-dependency `STORE` + IEEE 802.3 CRC32 archive writer with pre-computed `Content-Length` when sharing multiple files.
- **Offline transfer history (`SwiftData`) & haptics:** On-device transfer log with one-tap clear and SwiftUI `sensoryFeedback`.

## License

MIT — see [LICENSE](LICENSE).
