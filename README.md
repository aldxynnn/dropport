# DropPort — Offline LAN File Transfer & Clipboard Bridge

**DropPort turns an iPhone into a temporary local web portal so you can move photos, 4K videos, files, and clipboard text to or from any nearby browser with no cables, cloud servers, or internet.**

The app runs an embedded HTTP/1.1 server directly on the iPhone using Apple's `Network.framework`. Start a portal session and scan the QR code or enter the 6-digit PIN from any browser on the same Wi-Fi or Personal Hotspot to upload, download, grab everything as a streaming `.zip`, or sync clipboard links.

[![iOS CI](https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml/badge.svg)](https://github.com/aldxynnn/dropport/actions/workflows/ios-ci.yml)
[![Release](https://img.shields.io/badge/Release-v2.0.1-0A66FF)](https://github.com/aldxynnn/dropport/releases/tag/v2.0.1)
[![iOS](https://img.shields.io/badge/iOS-18.0%2B-0A66FF)](DropPort.xcodeproj)
[![Swift](https://img.shields.io/badge/Swift-6%20%7C%20Zero%20Dependencies-F05138)](DropPort.xcodeproj)
[![License](https://img.shields.io/badge/License-MIT-475569)](LICENSE)

**Stack:** iOS 18+ (Swift 6, SwiftUI, SwiftData, `Network.framework`) · Extensions (Share Extension, WidgetKit / ActivityKit) · Web Portal (Zero-CDN HTML/CSS/JS)

---

## Try it in 1 minute

| How | Where | Setup |
| :--- | :--- | :--- |
| **Sideload unsigned `.ipa`** | [Releases (`v2.0.1`)](https://github.com/aldxynnn/dropport/releases/tag/v2.0.1) | Sign & install `DropPort-v2.0.1-unsigned.ipa` (~2.1 MB) with AltStore, SideStore, or Sideloadly |
| **Build from source** | `DropPort.xcodeproj` | Open in Xcode 16+ / 26+ and run the `DropPort` scheme on an iPhone or iOS Simulator |
| **Connect from browser** | Shown in app (`http://<ip>:<port>`) | Scan the QR code (auto-authenticates) or type the 6-digit pairing PIN |

**Suggested walkthrough:** tap **Start Portal** on iPhone → open the local URL (or scan the QR code) in a laptop browser → drag a large video into **Send to iPhone** to see it stream into the Files app (`On My iPhone → DropPort`) → pick 2+ photos on iPhone and click **Download All (.zip)** in the browser.

---

## Screenshots

| iOS Portal & Pairing | Dynamic Island & Share Sheet | Embedded Web Portal |
| :---: | :---: | :---: |
| <img src="docs/screenshots/ios-portal.png" alt="DropPort iOS app showing live local URL, QR code, and 6-digit pairing PIN" width="220" /> | <img src="docs/screenshots/dynamic-island.jpg" alt="DropPort Dynamic Island Live Activity pill and iOS Share Sheet extension" width="220" /> | <img src="docs/screenshots/web-portal.png" alt="DropPort embedded browser portal with drag-and-drop uploads, streaming ZIP download, and live clipboard" width="380" /> |

---

## What I built

### iOS app & extensions
- **Zero-dependency Swift 6 host app.** Built with SwiftUI, `@Observable`, `PhotosPicker` (`Transferable` disk staging), QuickLook previews, and `SwiftData` transfer history (`TransferHistoryStore`, capped at 200 records).
- **Share Extension (`DropPortShareExtension`).** Shares photos, videos, documents, URLs, or text from any iOS app via `loadFileRepresentation` disk-to-disk streaming (`64 KiB` chunks) and launches the host app via `dropport://handoff`.
- **Live Activity & Dynamic Island (`DropPortLiveActivity`).** Displays the active local address, pairing PIN, transfer direction, and live speed/progress with `350 ms` ActivityKit throttling.

### Embedded HTTP/1.1 server & streaming ZIP
- **Hand-written HTTP/1.1 parser & server (`NWListener`).** Enforces `16 KiB` header limits, `64` max headers, strict `\r\n\r\n` framing, anti-smuggling checks (conflicting `Content-Length` and `Transfer-Encoding`), and RFC 9110 single byte-range (`206 Partial Content`) downloads.
- **Flat-memory socket streaming.** Uploads stream `64 KiB` chunks directly to `.part` files after checking free storage (`50 MB` buffer, `507 Insufficient Storage`); downloads stream `128 KiB` chunks gated by `NWConnection` `.contentProcessed` backpressure.
- **Pure-Swift streaming `.zip` (`StreamingZIPArchive`).** Emits PKWARE `STORE` archives with incremental IEEE 802.3 CRC32, UTF-8 flags (`0x0808`), upfront `Content-Length`, Zip-Slip sanitization, and case-insensitive filename deduplication.
- **Per-session security (`SessionSecurity`, `FilenameSanitizer`).** Generates a 256-bit Base64URL QR token and 6-digit PIN per session, compares secrets in constant time over SHA-256, enforces per-client `429` brute-force lockouts, and sets `HttpOnly; SameSite=Strict` cookies.

### Embedded browser portal
- **Single-file zero-CDN SPA (`DropPortPortal.html`).** Served offline from the app bundle under a strict `Content-Security-Policy`, immediately strips `?token=` from the address bar via `history.replaceState`, and renders all filenames and clipboard text via `textContent` with zero `innerHTML`.

```mermaid
flowchart LR
    SE["Share Extension<br/>(Disk Handoff)"] -->|"dropport://handoff"| APP["DropPort Host App<br/>(Swift 6 · SwiftUI · SwiftData)"]
    APP -->|"Throttled Updates"| LA["Dynamic Island<br/>& Live Activity"]
    APP <-->|"64/128 KiB Streaming"| SRV["Embedded HTTP/1.1 Server<br/>(Network.framework + Streaming ZIP)"]
    SRV <-->|"HTTP/1.1 · QR Token / PIN · Cookie"| WEB["Nearby Browser<br/>(Zero-CDN Embedded SPA)"]
```

Full component details, protocol rules, security controls, and trade-offs are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

---

## Problems I ran into

- **App Group sandbox crashes on unsigned builds.** SwiftData's default `ModelConfiguration` automatically binds to `group.com.aldxynnn.dropport` when the entitlement exists, causing `CoreData` sandbox write denials on unsigned Simulator/sideloaded builds. Explicitly isolating `TransferHistoryStore` with `groupContainer: .none` and adding a local fallback in `ShareHandoffStore` fixed both without breaking App Group handoff on signed builds.
- **Share Extension cold-start launch & drain race.** `extensionContext.open` does not reliably open `dropport://handoff` from a Share Extension on iOS 18, and on cold launch `.task` and `.onOpenURL` could race to drain `queue.json`—leaving the `handoff` call with an empty queue so the portal never auto-started. Walking the `UIResponder` chain to `UIApplication.open` and coalescing concurrent drains in `PortalController` solved both.
- **Streaming multi-file `.zip` with an upfront `Content-Length`.** Browsers only show accurate download progress when `Content-Length` is known before byte 1, yet computing CRC32 upfront requires reading every file twice. Pre-planning exact `STORE` header, payload, `Data Descriptor` (`0x0808`), and Central Directory byte offsets lets DropPort emit the exact `Content-Length` immediately and stream gigabytes in constant memory.

---

## Known limitations

- **Local Wi-Fi / Personal Hotspot only:** Both devices must be reachable on the same LAN subnet (client-isolation guest Wi-Fi blocks peer-to-peer HTTP).
- **Plain HTTP on LAN (no TLS):** Browsers reject untrusted self-signed certificates for ephemeral LAN IPs (`http://192.168.x.x:<port>`), so traffic uses local HTTP protected by per-session tokens/PINs; use only on trusted networks.
- **iOS background socket limits:** iOS suspends background sockets shortly after leaving the foreground; keep DropPort open (or within its background transfer window) during active transfers.
- **Unsigned `.ipa` distribution:** GitHub Releases provides an unsigned `.ipa` that requires local signing via Xcode, AltStore, SideStore, or Sideloadly to install on a physical iPhone.

---

## Tests & CI

GitHub Actions ([`ios-ci.yml`](.github/workflows/ios-ci.yml)) runs Swift Testing in **Swift 6 language mode** and verifies the unsigned Release `.ipa` (with embedded `DropPortShareExtension.appex` and `DropPortLiveActivity.appex`) on every push:

| Suite / Check | What is verified | Count |
| :--- | :--- | :---: |
| **HTTP Parser & Range** | Framing, `16 KiB` / `64` header limits, smuggling rejection, RFC 9110 byte ranges | 10 |
| **Session Security & Auth** | 256-bit token & 6-digit PIN format, constant-time verify, `429` lockout & bucket cap | 5 |
| **Filename & Path Safety** | Traversal, NUL, drive letters, bidi overrides, Windows reserved names, RFC 5987 headers | 5 |
| **HTTP Responses & Storage** | CSP/security headers, `HttpOnly; SameSite=Strict` cookies, `.part` upload finalization | 2 |
| **Streaming ZIP & CRC32** | IEEE 802.3 CRC32 vectors, multi-file binary ZIP layout, Zip-Slip dedup, truncation checks | 5 |
| **Share Extension Handoff** | App Group / fallback resolution, `NSFileCoordinator` atomic drain, extension derivation | 3 |
| **Live Activity Formatting** | Host labels, speed/progress formatting, extension-preserving truncation, state mapping | 3 |
| **Transfer History (SwiftData)** | Persistent config (`groupContainer: .none`), newest-first sorting, `200`-record pruning | 2 |
| **Loopback HTTP Integration** | Real `LocalHTTPServer` + `URLSession` end-to-end auth, `429`, upload, `206` range, `.zip`, logout | 1 |

---

## Run locally

**Requirements:** macOS with Xcode 16+ / 26+ targeting **iOS 18.0+**.

```bash
open DropPort.xcodeproj
```

Run all **36 Swift Testing tests across 9 suites** via CLI:

```bash
xcodebuild test \
  -project DropPort.xcodeproj \
  -scheme DropPort \
  -only-testing:DropPortTests \
  -parallel-testing-enabled NO \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

---

Built by [Aldiyanto](https://github.com/aldxynnn) · [MIT License](LICENSE)
