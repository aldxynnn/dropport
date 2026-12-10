<div align="center">
  <img src="DropPort/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="DropPort App Icon" width="112" height="112" style="border-radius: 24px;" />
  <h1>DropPort</h1>
  <p><strong>Local, zero-install AirDrop bridge between iPhone and any browser over Wi-Fi.</strong></p>
  <p>
    <a href="https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml"><img src="https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml/badge.svg" alt="iOS CI" /></a>
    <a href="https://github.com/aldxynnn/dropport/releases/tag/v2.0.1"><img src="https://img.shields.io/badge/Release-v2.0.1-0A66FF" alt="Release v2.0.1" /></a>
    <img src="https://img.shields.io/badge/iOS-18.0%2B-0A66FF" alt="iOS 18.0+" />
    <img src="https://img.shields.io/badge/Swift-6%20%2F%20SwiftUI-F05138" alt="Swift 6 / SwiftUI" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-16A34A" alt="Zero Dependencies" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6E6E73" alt="MIT License" /></a>
  </p>
</div>

---

<div align="center">
  <table>
    <tr>
      <td align="center" valign="top">
        <img src="docs/screenshots/ios-portal.png" alt="DropPort iOS App — Live Portal, QR Code & Pairing PIN" width="230" />
        <br />
        <sub><strong>iOS Portal</strong> · QR &amp; 6-digit PIN pairing</sub>
      </td>
      <td align="center" valign="top">
        <img src="docs/screenshots/dynamic-island.jpg" alt="DropPort Dynamic Island Live Activity & iOS Share Sheet Extension" width="230" />
        <br />
        <sub><strong>Dynamic Island &amp; Share Sheet</strong> · Live status &amp; handoff</sub>
      </td>
      <td align="center" valign="top">
        <img src="docs/screenshots/web-portal.png" alt="DropPort Web Portal — Drag-and-Drop Uploads, Streaming ZIP & Live Clipboard" width="420" />
        <br />
        <sub><strong>Zero-Install Web Portal</strong> · Drag &amp; drop, streaming <code>.zip</code> &amp; clipboard</sub>
      </td>
    </tr>
  </table>
</div>

---

## Why DropPort?

Moving photos, 4K videos, documents, or links between an iPhone and a Windows PC, Android phone, Linux laptop, or guest Mac usually means emailing yourself, uploading to cloud storage, or installing companion apps on both sides.

**DropPort** embeds a streaming HTTP/1.1 server directly inside a native iOS app using Apple's `Network.framework`, paired with an **iOS Share Extension**, **Dynamic Island & Lock Screen Live Activity**, **pure-Swift streaming ZIP downloads**, and **on-device SwiftData transfer history**. Start a portal on your iPhone, scan the QR code (or type the local URL and 6-digit PIN) on any nearby browser, and move files and clipboard text at full LAN speed — **100% offline, with zero cloud servers, zero accounts, and zero third-party packages.**

---

## System Architecture

```mermaid
flowchart LR
    subgraph iPhone["iPhone (iOS 18+ · Zero Third-Party Dependencies)"]
        SE["Share to DropPort<br/>(Share Extension · Disk-Streamed Handoff)"]
        AG[("App Group Container<br/>group.com.aldxynnn.dropport<br/>(with Local Fallback)")]
        APP["DropPort App<br/>(SwiftUI · @Observable · SwiftData History)"]
        LA["Live Activity & Dynamic Island<br/>(WidgetKit · ActivityKit)"]
        SRV["Local HTTP/1.1 Server<br/>(Network.framework NWListener)"]
        ZIP["Pure-Swift Streaming ZIP<br/>(STORE + IEEE 802.3 CRC32)"]
        DISK[("iOS Storage<br/>Files App · Staged Media")]

        SE -->|"Zero-RAM URL Copy"| AG
        AG -->|"Atomic Drain + dropport://handoff"| APP
        APP -->|"Throttled ActivityContent"| LA
        APP <-->|"State · Auth · Transfers"| SRV
        SRV <-->|"64/128 KiB Backpressure Chunks"| DISK
        SRV -->|"GET /api/files/archive.zip"| ZIP
        ZIP -->|"Chunked Read"| DISK
    end

    subgraph LAN["Local Wi-Fi / Personal Hotspot (100% Offline)"]
        WEB["Any Nearby Browser<br/>(Embedded Zero-CDN SPA · Light & Dark)"]
    end

    SRV <-->|"HTTP/1.1 · QR Token / 6-Digit PIN · HttpOnly Cookie"| WEB
```

---

## What's New in v2.0.0

- **iOS Share Extension (`Share to DropPort`)**: Share photos, 4K videos, PDFs, arbitrary files, links, or text directly from Photos, Safari, Files, or any iOS app into DropPort's queue. Uses `loadFileRepresentation` disk-to-disk streaming so Share Extension RAM stays flat under iOS's strict extension memory cap, and degrades gracefully to a local fallback container if App Groups aren't provisioned in unsigned/sideloaded builds.
- **Live Activity & Dynamic Island (`WidgetKit` + `ActivityKit`)**: Displays live portal status, local LAN address, pairing PIN / active peer indicator, and real-time transfer progress & MB/s speed across Lock Screen, StandBy, and Dynamic Island (compact, minimal, and expanded regions) on all iOS 18+ devices — from iPhone XR to Dynamic Island iPhones.
- **One-Click "Download All (.zip)" (`GET /api/files/archive.zip`)**: Powered by a pure-Swift, zero-dependency streaming ZIP (`STORE` method + IEEE 802.3 CRC32 + Data Descriptors) writer with exact upfront `Content-Length`, Zip-Slip sanitization, case-insensitive collision deduplication, and flat memory usage. Appears automatically in the Web Portal whenever 2+ files are shared.
- **Offline Transfer History (`SwiftData`) & Tactile Polish**: Privately persists transfer history (filename, direction, size, timestamp, status) on-device with one-tap clear confirmation, paired with intentional SwiftUI `sensoryFeedback` haptics for portal live, peer connected, transfer complete, and clipboard drop events.

---

## Core Capabilities

- **Zero-Install Companion Web Portal**: Self-contained single-page HTML/CSS/JS served directly from the iOS app bundle (zero CDNs, zero external fonts, adaptive Light & Dark mode).
- **Bidirectional Large File & 4K Video Streaming**:
  - **iPhone → Browser**: Pick media via `PhotosPicker` (disk-backed `FileRepresentation`), import via Files (`fileImporter`), or send via the iOS Share Sheet; download individually with HTTP `Range` (`206 Partial Content`) support or bundled via streaming `.zip`.
  - **Browser → iPhone**: Window-wide drag-and-drop uploads stream via raw `PUT /api/upload` chunks directly to disk into **Files → On My iPhone → DropPort → DropPort Received**, with native **QuickLook** preview, `ShareLink`, and **Save to Photos**.
- **Bidirectional Live Clipboard**: Send URLs, code snippets, or text either way with instant ETag-polled sync and reliable copy fallback on plain HTTP LAN origins.
- **Lifecycle & Simulator Ready**: Automatic Wi-Fi/Hotspot IPv4 discovery (`en0`/`bridge100`), Simulator `127.0.0.1` helper banner, background grace window via `scenePhase`, and orphaned `.part`/staging cleanup.

---

## Engineering & Security Highlights

| Area | Engineering Decision |
|---|---|
| **Byte-Level HTTP/1.1 Parsing** | Hand-rolled parser enforces 16 KiB header caps, max 64 headers, strict byte-level `\r\n\r\n` framing & control-scalar rejection, rejects conflicting duplicate `Content-Length` headers and unsupported `Transfer-Encoding`, and parses RFC 9110 single byte ranges safely. |
| **Chunked Backpressure Streaming** | Uploads stream 64 KiB socket chunks straight to `.part` files with free disk-space checks (`507 Insufficient Storage`); single-file and `.zip` downloads read 128 KiB disk chunks gated on `NWConnection` `.contentProcessed` backpressure — keeping RAM flat even for multi-gigabyte 4K videos. |
| **Pure-Swift Streaming ZIP** | Zero-dependency `StreamingZIPProducer` emits PKWARE-compliant `STORE` entries with streaming IEEE 802.3 CRC32, UTF-8 flags (`0x0808`), exact pre-computed `Content-Length`, Zip-Slip traversal sanitization, and case-insensitive filename deduplication. |
| **Constant-Time Auth & Rate Limiting** | Fresh 256-bit Base64URL QR token + uniform 6-digit PIN per session (`CryptoKit` / `SystemRandomNumberGenerator`). Fixed-width SHA-256 constant-time verification prevents timing leaks; per-client brute-force lockouts return `429 Too Many Requests` + `Retry-After`; QR links auto-exchange for `HttpOnly; SameSite=Strict` cookies and strip `?token=` from browser history. |
| **Path Traversal, Zip Slip & XSS Defense** | Shared `FilenameSanitizer` across app and Share Extension rejects `../`, `..\`, `/`, `\`, NUL bytes, Windows drive prefixes & reserved names, strips Unicode bidi-override spoofing characters, enforces canonical containment (`resolvingSymlinksInPath`), serves files only by opaque UUID allowlist, enforces strict offline CSP, and renders all Web UI text via `textContent` (zero `innerHTML`). |
| **Extension & Concurrency Discipline** | Built with Swift 6 strict concurrency (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, explicit `nonisolated` networking/storage/ZIP cores, `OSAllocatedUnfairLock`), throttled ActivityKit updates (350 ms cadence with instant phase-transition flush), and `NSFileCoordinator`-synchronized App Group handoff with automatic fallback. |

---

## Tech Stack

- **Language & UI**: Swift 6 / SwiftUI (`@Observable`, `sensoryFeedback`), iOS 18.0+
- **Apple Frameworks Only**: `Network`, `CryptoKit`, `SwiftData`, `WidgetKit`, `ActivityKit`, `CoreImage`, `PhotosUI`, `Photos`, `QuickLook`, `UniformTypeIdentifiers`, `CoreTransferable`, `Testing`
- **Third-Party Dependencies**: None

---

## Project Layout

```text
Shared/                                  # Cross-target core (zero duplication)
├── FilenameSanitizer.swift              # Path traversal, Zip Slip, bidi-spoof & RFC 5987 defense
├── ShareHandoffStore.swift              # App Group / fallback disk-streamed handoff queue
└── DropPortActivityAttributes.swift     # ActivityKit attributes & Live Activity formatters

DropPort/                                # Main iOS app target (com.aldxynnn.DropPort)
├── DropPortApp.swift                    # App entry point, SwiftData container, deep link & scenePhase
├── DropPort.entitlements                # App Group entitlement (group.com.aldxynnn.dropport)
├── Info.plist                           # Local Network, Photos, Files, Live Activities & URL scheme
├── Models/
│   ├── PortalModels.swift               # Sendable domain models & API wire DTOs
│   └── TransferHistoryRecord.swift      # SwiftData @Model & TransferHistoryStore
├── Security/
│   └── SessionSecurity.swift            # 256-bit token, 6-digit PIN, cookies, constant-time verify & rate limit
├── Networking/
│   ├── HTTPModels.swift                 # HTTP methods, status codes, byte ranges, parse errors
│   ├── HTTPRequestParser.swift          # Strict byte-level HTTP/1.1 header & Range parser
│   ├── HTTPResponseBuilder.swift        # Security-hardened HTTP response & strict offline CSP builder
│   ├── LocalNetworkAddress.swift        # Local Wi-Fi / Hotspot IPv4 discovery
│   ├── StreamingZIPArchive.swift        # Pure-Swift streaming ZIP (STORE + IEEE 802.3 CRC32) writer
│   ├── HTTPConnectionHandler.swift      # Chunked backpressure upload, file download & archive.zip handler
│   └── LocalHTTPServer.swift            # NWListener server & graceful connection teardown
├── Storage/
│   ├── PortalStorageManager.swift       # Documents/DropPort Received, staging, disk checks, Photos export
│   └── QRCodeGenerator.swift            # Pixel-aligned CoreImage QR renderer
├── State/
│   ├── PortalController.swift           # @MainActor @Observable portal coordinator & haptic triggers
│   └── PortalLiveActivityManager.swift  # Throttled ActivityKit Live Activity lifecycle manager
├── Views/                               # Native SwiftUI views (Beacon, Files, Clipboard, History)
└── WebPortal/
    ├── DropPortPortal.html              # Zero-dependency embedded Web UI with Download All (.zip)
    └── WebPortalBundle.swift            # Bundle HTML loader

DropPortShareExtension/                  # Share Extension target (com.aldxynnn.DropPort.ShareExtension)
├── Info.plist                           # Share Sheet activation rules (images, videos, files, URLs, text)
├── DropPortShareExtension.entitlements  # Shared App Group entitlement
└── ShareViewController.swift            # Memory-safe loadFileRepresentation streamer + SwiftUI sheet

DropPortLiveActivity/                    # WidgetKit Extension target (com.aldxynnn.DropPort.LiveActivity)
├── Info.plist                           # WidgetKit extension configuration
├── DropPortLiveActivityBundle.swift     # @main WidgetBundle entry point
└── DropPortLiveActivityWidget.swift     # Lock Screen banner + Dynamic Island (compact/minimal/expanded)

DropPortTests/
└── DropPortTests.swift                  # 31 Swift Testing unit tests across 8 suites
```

---

## Building & Running

### In Xcode (Recommended)
1. Clone the repository and open `DropPort.xcodeproj` in **Xcode 16+ / 26+** (targeting **iOS 18.0+**):
   ```bash
   git clone https://github.com/aldxynnn/dropport.git
   cd dropport
   open DropPort.xcodeproj
   ```
2. Select an iOS 18+ Simulator or physical iPhone and press **⌘R**.
3. Tap **Start Portal**:
   - **On iPhone**: Scan the QR code with any nearby device or visit the displayed `http://<lan-ip>:<port>` and enter the 6-digit PIN. Monitor live progress on your Lock Screen or Dynamic Island, or share straight from Photos/Files using **Share to DropPort**.
   - **On Simulator**: Tap **Copy** on the Simulator helper banner (`http://127.0.0.1:<port>`) and paste into Safari or Chrome on your Mac.

### Running Unit Tests via CLI
```bash
xcodebuild test \
  -project DropPort.xcodeproj \
  -scheme DropPort \
  -only-testing:DropPortTests \
  -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Sideloading the Unsigned `.ipa`
Pre-built unsigned Release `.ipa` artifacts (with both `DropPortShareExtension.appex` and `DropPortLiveActivity.appex` embedded in `PlugIns/`) are attached to [GitHub Releases](https://github.com/aldxynnn/dropport/releases). Sign and install the `.ipa` on your own device with **AltStore**, **SideStore**, or **Sideloadly** using your personal Apple Developer signing identity.

---

## License

Released under the [MIT License](LICENSE).
