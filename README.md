<div align="center">
  <img src="DropPort/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="DropPort App Icon" width="112" height="112" style="border-radius: 24px;" />
  <h1>DropPort</h1>
  <p><strong>Local, zero-install AirDrop bridge between iPhone and any browser over Wi-Fi.</strong></p>
  <p>
    <a href="https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml"><img src="https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml/badge.svg" alt="iOS CI" /></a>
    <img src="https://img.shields.io/badge/iOS-18.0%2B-0A66FF" alt="iOS 18.0+" />
    <img src="https://img.shields.io/badge/Swift-6.2%20%2F%20SwiftUI-F05138" alt="Swift / SwiftUI" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-16A34A" alt="Zero Dependencies" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6E6E73" alt="MIT License" /></a>
  </p>
</div>

---

## Why DropPort?

Moving photos, 4K videos, documents, or links between an iPhone and a Windows PC, Android phone, Linux laptop, or guest Mac usually means emailing yourself, uploading to cloud storage, or installing companion apps on both sides.

**DropPort** embeds a lightweight, streaming HTTP/1.1 server directly inside a native iOS app using Apple's `Network.framework`. Start a portal on your iPhone, scan the QR code (or type the local URL and 6-digit PIN) on any nearby device's browser, and transfer files and clipboard text bidirectionally at full LAN speed—**100% offline, with no cloud, no account, and nothing to install on the other device.**

---

## Key Features

- **Zero-Install Companion Web Portal**: Self-contained single-page HTML/CSS/JS served straight from the iOS app bundle (zero CDNs, zero external fonts, Light & Dark adaptive UI).
- **Bidirectional File & Large Video Streaming**:
  - **iPhone → Browser**: Pick photos/videos via `PhotosPicker` (disk-backed `FileRepresentation`, never loaded into RAM) or documents via Files (`fileImporter`), then stream downloads with HTTP `Range` (`206 Partial Content`) support and TCP backpressure.
  - **Browser → iPhone**: Window-wide drag-and-drop uploads stream via raw `PUT /api/upload` chunks directly to disk into **Files → On My iPhone → DropPort → DropPort Received**, with one-tap `ShareLink`, **Save to Photos**, and native **QuickLook** preview.
- **Bidirectional Live Clipboard**: Drop URLs, code snippets, or text either way with instant sync and reliable clipboard copy even over plain HTTP LAN origins.
- **Real-Time Progress & Lifecycle Safety**: Live byte counts and MB/s speed on both iPhone and browser, clean background grace shutdown via `scenePhase`, and automatic cleanup of temporary `.part` and staged files.
- **Simulator & Device Ready**: Automatically detects local Wi-Fi/Hotspot IPv4 (`en0`/`bridge100`) and displays a one-tap `http://127.0.0.1:<port>` copy helper when running in Xcode Simulator.

---

## Security Architecture

DropPort is designed as a strict local-only utility:

| Control | Implementation |
|---|---|
| **100% Local-Only** | Zero outbound network calls, zero analytics, zero cloud relays; embedded Web UI enforces strict offline `Content-Security-Policy`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, and `Cache-Control: no-store`. |
| **Per-Session Auth** | Fresh 256-bit cryptographically random Base64URL QR token + uniform 6-digit pairing PIN per session (`CryptoKit` / `SystemRandomNumberGenerator`). QR links auto-exchange for an `HttpOnly; SameSite=Strict` cookie and immediately strip `?token=` from browser history. |
| **Timing & Brute-Force Defense** | Constant-time SHA-256 verification for tokens, PINs, and cookies; per-client PIN lockout (`429 Too Many Requests` + `Retry-After`) and one-tap credential rotation that immediately revokes active sessions. |
| **HTTP Smuggling & Header Caps** | Enforces 16 KiB max header block, 64 max headers, strict CRLF/scalar validation, rejects conflicting `Content-Length` headers and unsupported `Transfer-Encoding`, and enforces body size limits + free disk-space checks (`507 Insufficient Storage`). |
| **Path Traversal & XSS Defense** | Rejects `../`, `..\`, `/`, `\`, NUL bytes, Windows drive prefixes, strips Unicode bidi-override spoofing characters, enforces canonical directory containment (`resolvingSymlinksInPath`), serves downloads only by opaque UUID allowlist, and renders all Web UI text via `textContent` (zero `innerHTML`). |
| **Memory-Safe Streaming** | Uploads write 64 KiB socket chunks straight to disk; downloads read 128 KiB disk chunks gated on `NWConnection` `.contentProcessed` backpressure—keeping memory flat even for multi-gigabyte videos. |

---

## Tech Stack

- **Language & UI**: Swift 6.2 (Approachable Concurrency), SwiftUI (`@Observable`), iOS 18.0+
- **Apple Frameworks Only**: `Network`, `CryptoKit`, `CoreImage`, `PhotosUI`, `Photos`, `QuickLook`, `UniformTypeIdentifiers`, `CoreTransferable`, `Testing`
- **Third-Party Dependencies**: None

---

## Project Layout

```text
DropPort/
├── DropPortApp.swift                 # App entry point & scenePhase lifecycle
├── Info.plist                        # Local Network, Photos add, and Files app permissions
├── Models/PortalModels.swift         # Sendable domain models & API wire DTOs
├── Security/
│   ├── SessionSecurity.swift         # 256-bit token, 6-digit PIN, cookies, constant-time verify & rate limit
│   └── FilenameSanitizer.swift       # Path traversal rejection, bidi stripping, containment & RFC 5987 headers
├── Networking/
│   ├── HTTPModels.swift              # HTTP methods, status codes, byte ranges, parse errors
│   ├── HTTPRequestParser.swift       # Strict HTTP/1.1 header & Range parser
│   ├── HTTPResponseBuilder.swift     # Security-hardened HTTP response & CSP builder
│   ├── LocalNetworkAddress.swift     # Local Wi-Fi / Hotspot IPv4 discovery
│   ├── HTTPConnectionHandler.swift   # Chunked disk-streaming upload/download handler
│   └── LocalHTTPServer.swift         # NWListener server & graceful connection teardown
├── Storage/
│   ├── PortalStorageManager.swift    # Documents/DropPort Received, staging, disk checks, Photos export
│   └── QRCodeGenerator.swift         # Crisp CoreImage QR renderer
├── State/PortalController.swift      # @MainActor @Observable portal coordinator
├── Views/                            # Native SwiftUI views (Beacon card, Files, Clipboard)
└── WebPortal/
    ├── DropPortPortal.html           # Zero-dependency embedded Web UI companion
    └── WebPortalBundle.swift         # Bundle HTML loader
DropPortTests/
└── DropPortTests.swift               # Swift Testing suites for HTTP, auth, sanitization & storage
```

---

## Building & Running

### In Xcode (Recommended)
1. Clone the repository and open `DropPort.xcodeproj` in **Xcode 26+** (targeting **iOS 18.0+**):
   ```bash
   git clone https://github.com/aldxynnn/dropport.git
   cd dropport
   open DropPort.xcodeproj
   ```
2. Select an iOS 18+ Simulator or physical iPhone and press **⌘R**.
3. Tap **Start Portal**:
   - **On iPhone**: Scan the QR code with any nearby device or visit the displayed `http://<lan-ip>:<port>` and enter the 6-digit PIN.
   - **On Simulator**: Tap **Copy** on the Simulator helper banner (`http://127.0.0.1:<port>`) and paste into Safari or Chrome on your Mac.

### Running Unit Tests via CLI
```bash
xcodebuild test \
  -project DropPort.xcodeproj \
  -scheme DropPort \
  -only-testing:DropPortTests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

### Sideloading the Unsigned `.ipa`
Pre-built unsigned Release `.ipa` artifacts are attached to [GitHub Releases](https://github.com/aldxynnn/dropport/releases). You can sign and install the `.ipa` on your own device using tools such as **AltStore**, **SideStore**, or **Sideloadly** with your personal Apple Developer signing identity.

---

## License

Released under the [MIT License](LICENSE).
