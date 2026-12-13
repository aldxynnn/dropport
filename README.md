<div align="center">
  <img src="DropPort/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="DropPort App Icon" width="104" height="104" style="border-radius: 22px;" />
  <h1>DropPort</h1>
  <p>Local Wi-Fi file transfer and clipboard bridge between an iPhone and any nearby browser — built with native Swift 6, SwiftUI, and Apple's <code>Network.framework</code>.</p>
  <p>
    <a href="https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml"><img src="https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml/badge.svg" alt="iOS CI" /></a>
    <a href="https://github.com/aldxynnn/dropport/releases/tag/v2.0.1"><img src="https://img.shields.io/badge/Release-v2.0.1-0A66FF" alt="Release v2.0.1" /></a>
    <img src="https://img.shields.io/badge/iOS-18.0%2B-0A66FF" alt="iOS 18.0+" />
    <img src="https://img.shields.io/badge/Swift-6%20%7C%20SwiftUI-F05138" alt="Swift 6 / SwiftUI" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-16A34A" alt="Zero Dependencies" />
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-6E6E73" alt="MIT License" /></a>
  </p>
</div>

---

<div align="center">
  <table>
    <tr>
      <td align="center" valign="top">
        <img src="docs/screenshots/ios-portal.png" alt="DropPort iOS App — Live Portal, QR Code & Pairing PIN" width="220" />
        <br />
        <sub><strong>iOS Portal</strong> · QR &amp; 6-digit PIN pairing</sub>
      </td>
      <td align="center" valign="top">
        <img src="docs/screenshots/dynamic-island.jpg" alt="DropPort Dynamic Island Live Activity & iOS Share Sheet Extension" width="220" />
        <br />
        <sub><strong>Dynamic Island &amp; Share Sheet</strong> · Live progress &amp; handoff</sub>
      </td>
      <td align="center" valign="top">
        <img src="docs/screenshots/web-portal.png" alt="DropPort Web Portal — Drag-and-Drop Uploads, Streaming ZIP & Live Clipboard" width="400" />
        <br />
        <sub><strong>Embedded Web Portal</strong> · Drag &amp; drop, streaming <code>.zip</code> &amp; clipboard</sub>
      </td>
    </tr>
  </table>
</div>

---

## Overview

DropPort runs an embedded HTTP/1.1 server directly inside a native iOS app using Apple's `Network.framework` (`NWListener` / `NWConnection`). When a portal session starts, any browser on the same Wi-Fi network or Personal Hotspot can scan the QR code or enter a 6-digit PIN to send and receive files or clipboard text with no companion app, cloud server, or third-party dependencies.

### Architecture

```mermaid
flowchart LR
    subgraph iPhone["iPhone (iOS 18+ · Apple Frameworks Only)"]
        SE["Share Extension<br/>(Disk-Streamed Handoff)"]
        AG[("App Group Container<br/>group.com.aldxynnn.dropport<br/>(Local Fallback)")]
        APP["DropPort Host App<br/>(SwiftUI · @Observable · SwiftData)"]
        LA["Live Activity & Dynamic Island<br/>(WidgetKit · ActivityKit)"]
        SRV["Embedded HTTP/1.1 Server<br/>(Network.framework NWListener)"]
        ZIP["Streaming ZIP Producer<br/>(STORE + IEEE 802.3 CRC32)"]
        DISK[("On-Device Storage<br/>Files App · Staged Media")]

        SE -->|"Disk-to-Disk Copy"| AG
        AG -->|"Atomic Drain + dropport://handoff"| APP
        APP -->|"Throttled ActivityContent"| LA
        APP <-->|"Session · Transfers"| SRV
        SRV <-->|"64/128 KiB Backpressure Chunks"| DISK
        SRV -->|"GET /api/files/archive.zip"| ZIP
        ZIP -->|"Chunked Read"| DISK
    end

    subgraph LAN["Same Wi-Fi / Personal Hotspot (Offline LAN)"]
        WEB["Nearby Browser<br/>(Embedded Zero-CDN SPA)"]
    end

    SRV <-->|"HTTP/1.1 · QR Token / 6-Digit PIN · HttpOnly Cookie"| WEB
```

---

## Key Engineering & Security Details

| Area | Implementation |
| :--- | :--- |
| **HTTP/1.1 Parser (`HTTPRequestParser`)** | Hand-written byte-level parser enforcing 16 KiB header limits, max 64 headers, strict `\r\n\r\n` framing, rejection of conflicting duplicate `Content-Length` and unsupported `Transfer-Encoding`, plus RFC 9110 single byte-range parsing (`206 Partial Content`). |
| **Flat-Memory Streaming (`HTTPConnectionHandler`)** | Uploads stream 64 KiB socket chunks directly to `.part` files with free-space checks (`507 Insufficient Storage`). Single-file and `.zip` downloads stream 128 KiB chunks gated by `NWConnection` `.contentProcessed` backpressure so multi-gigabyte videos do not spike RAM. |
| **Pure-Swift Streaming ZIP (`StreamingZIPArchive`)** | Emits PKWARE-compatible `STORE` archives with incremental IEEE 802.3 CRC32, UTF-8 flags (`0x0808`), upfront `Content-Length`, Zip-Slip sanitization, and case-insensitive filename deduplication. |
| **Session Auth & Rate Limiting (`SessionSecurity`)** | Generates a 256-bit Base64URL QR token and 6-digit PIN per session (`CryptoKit` / `SystemRandomNumberGenerator`). Uses fixed-width SHA-256 constant-time equality, per-client brute-force lockouts (`429 Too Many Requests` + `Retry-After`), and `HttpOnly; SameSite=Strict` cookies. |
| **Path & XSS Defense (`FilenameSanitizer`)** | Shared across the host app and Share Extension: rejects traversal (`../`, `..\`), separators, NUL bytes, drive prefixes, and reserved Windows names; strips Unicode bidi-override characters; verifies canonical path containment (`resolvingSymlinksInPath`); serves files only by opaque UUID; enforces strict offline CSP and renders browser UI via `textContent`. |
| **Extensions & Swift 6 Concurrency** | Built with Swift 6 strict concurrency (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`, explicit `nonisolated` networking/storage/ZIP cores, `OSAllocatedUnfairLock`), `loadFileRepresentation` disk-to-disk Share Extension handoff, throttled ActivityKit updates (350 ms cadence), and `SwiftData` local history. |

---

## Architecture Decisions & Trade-offs

1. **Custom `Network.framework` HTTP/1.1 server instead of Vapor, SwiftNIO, or third-party HTTP libraries:**
   - *Why:* Keeps binary size small (~2.2 MB `.ipa`), eliminates third-party dependency maintenance, and provides explicit control over header limits, socket backpressure (`64/128 KiB`), and security headers.
   - *Trade-off:* Supports only the subset of HTTP/1.1 needed by DropPort (no HTTP/2, no `Transfer-Encoding: chunked` request bodies, no multi-range responses).
2. **`STORE` (uncompressed) streaming ZIP instead of DEFLATE:**
   - *Why:* Most phone transfers are already compressed media (HEIC, JPEG, MP4/MOV, PDF). Using `STORE` allows computing the exact upfront `Content-Length` before streaming begins, keeping CPU usage low and memory constant.
   - *Trade-off:* Plain-text or raw uncompressed files are bundled without size reduction.
3. **App Group container with automatic local container fallback (`ShareHandoffStore`):**
   - *Why:* Unsigned/sideloaded builds installed with free Apple accounts often lack provisioned App Group entitlements; falling back gracefully prevents crashes while preserving full functionality on properly signed builds.
   - *Trade-off:* When running without a provisioned App Group, files queued in the Share Extension cannot cross into the host app sandbox automatically.
4. **Embedded single-file HTML/CSS/JS portal (`DropPortPortal.html`) with zero CDNs:**
   - *Why:* Guarantees the companion web UI loads instantaneously on isolated hotspots or offline Wi-Fi networks with no internet access.
   - *Trade-off:* Front-end styling and DOM logic live in vanilla HTML/CSS/JS inside the bundle rather than a compiled web framework.

---

## Known Limitations

- **Local Wi-Fi / Personal Hotspot only:** Both devices must be reachable on the same LAN subnet; DropPort does not relay traffic over the internet or punch through NAT/client-isolation guest Wi-Fi networks.
- **Plain HTTP on LAN (no TLS):** Because browsers do not trust self-signed certificates for arbitrary ephemeral LAN IPs (`http://192.168.x.x:<port>`), traffic runs over local HTTP protected by per-session tokens/PINs. Use only on trusted local networks or your own Personal Hotspot.
- **iOS background execution limits:** iOS suspends background sockets shortly after the app leaves the foreground. Keep DropPort in the foreground (or during brief background grace windows) while active transfers are running.
- **Unsigned `.ipa` sideloading:** GitHub Releases provides an unsigned `.ipa` (`DropPort-v2.0.1-unsigned.ipa`) built by GitHub Actions without Apple App Store distribution certificates. Installing on a physical iPhone requires signing locally via Xcode, AltStore, SideStore, or Sideloadly.
- **Requires iOS 18.0+:** Uses Swift 6 strict concurrency, `@Observable`, `SwiftData`, `ActivityKit`, and modern SwiftUI APIs targeting iOS 18+.

---

## Project Layout

```text
Shared/                       # Cross-target core (FilenameSanitizer, ShareHandoffStore, ActivityAttributes)
DropPort/                     # Main iOS app target (SwiftUI views, Network.framework server, SwiftData, Security)
DropPortShareExtension/       # Share Sheet extension target (disk-streamed handoff)
DropPortLiveActivity/         # WidgetKit / ActivityKit Lock Screen & Dynamic Island extension
DropPortTests/                # 31 Swift Testing unit tests across 8 suites
.github/workflows/ios-ci.yml  # macOS CI: Swift Testing + unsigned Release IPA verification
```

---

## Building & Testing

**Prerequisites:** macOS with Xcode 16+ / 26+ targeting **iOS 18.0+**.

```bash
open DropPort.xcodeproj
```

Run the unit test suite (`31 tests across 8 suites`: HTTP parsing, session auth & rate limiting, filename sanitization, response headers & storage, streaming ZIP & CRC32, Share Extension handoff, Live Activity formatting, SwiftData history) via CLI:

```bash
xcodebuild test \
  -project DropPort.xcodeproj \
  -scheme DropPort \
  -only-testing:DropPortTests \
  -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

Pre-built unsigned Release `.ipa` artifacts (with embedded `DropPortShareExtension.appex` and `DropPortLiveActivity.appex`) are published under [GitHub Releases (`v2.0.1`)](https://github.com/aldxynnn/dropport/releases/tag/v2.0.1).

---

## License

Released under the [MIT License](LICENSE).
