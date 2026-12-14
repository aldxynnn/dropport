# DropPort — System Architecture (`v2.0.1`)

DropPort is a zero-dependency **iOS 18+ local LAN file transfer and clipboard bridge** built with **Swift 6** (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` with explicit `nonisolated` networking, storage, and ZIP cores), **SwiftUI**, **SwiftData**, **`Network.framework`**, a **Share Extension**, and **ActivityKit / WidgetKit** Live Activities.

## 1. High-Level Topology

```mermaid
flowchart TB
    subgraph Extensions["iOS Extensions"]
        SE["DropPortShareExtension<br/>(loadFileRepresentation -> 64 KiB Disk Stream)"]
        LA["DropPortLiveActivity<br/>(Dynamic Island & Lock Screen Widget)"]
    end

    subgraph Shared["Shared Core (Cross-Target)"]
        FS["FilenameSanitizer<br/>(Traversal, Bidi, Windows Reserved, RFC 5987)"]
        SH["ShareHandoffStore<br/>(NSFileCoordinator + App Group / Local Fallback)"]
        AA["DropPortActivityAttributes<br/>(ContentState & Pure Formatters)"]
    end

    subgraph Host["DropPort Host App (Swift 6 · SwiftUI · @Observable)"]
        PC["PortalController<br/>(Session Generation Guard + Coalesced Handoff)"]
        SEC["SessionAuthenticator<br/>(256-bit Token, 6-Digit PIN, SHA-256 Constant-Time, 429 Lockout)"]
        SRV["LocalHTTPServer (NWListener)<br/>+ HTTPConnectionHandler (64/128 KiB Streaming)"]
        PAR["HTTPRequestParser & HTTPResponseBuilder<br/>(16 KiB Cap, Anti-Smuggling, RFC 9110 Range, CSP)"]
        ZIP["StreamingZIPProducer<br/>(STORE Method, IEEE 802.3 CRC32, Data Descriptors)"]
        STG["PortalStorageManager<br/>(Documents/DropPort Received, 50 MB Disk Buffer)"]
        HIS["TransferHistoryStore<br/>(SwiftData groupContainer: .none, 200-Row Cap)"]
    end

    subgraph Browser["Nearby Browser (Same Wi-Fi / Hotspot)"]
        SPA["DropPortPortal.html<br/>(Zero-CDN Single-File SPA, textContent DOM)"]
    end

    SE -->|"Disk-to-Disk Copy"| SH
    SH -->|"dropport://handoff + Atomic Drain"| PC
    PC -->|"350 ms Throttled Updates"| LA
    PC <-->|"Lifecycle · State Snapshot"| SRV
    SRV --> PAR
    SRV --> SEC
    SRV -->|"64 KiB .part Stream"| STG
    SRV -->|"128 KiB contentProcessed"| ZIP --> STG
    PC --> HIS
    SPA <-->|"HTTP/1.1 · QR Token / PIN · HttpOnly Cookie"| SRV
```

## 2. Host App, Share Extension & Live Activity Lifecycle

1. **Swift 6 Concurrency & Session Isolation (`PortalController`):**
   - `PortalController` is `@MainActor` (`@Observable`) and stamps each portal session with a monotonic `sessionGeneration` counter. Stale `NWListener` state changes, peer-activity pings, or transfer progress updates from a previous session are ignored after `stopPortal()` or restart.
   - `LocalNetworkMonitor` wraps `NWPathMonitor` as a `nonisolated` type so its `deinit` cancellation stays outside `@MainActor`.
   - `TransferHistoryStore` configures SwiftData with `groupContainer: .none` so history persists in the host app's `Application Support` container even on unsigned/sideloaded builds without provisioned App Group entitlements, pruning records beyond `200` entries.
2. **Share Extension Handoff (`ShareViewController` + `ShareHandoffStore`):**
   - Incoming attachments load via `NSItemProvider.loadFileRepresentation` and stream in `64 KiB` `autoreleasepool` chunks to `queue.json` (coordinated via `NSFileCoordinator`) inside `group.com.aldxynnn.dropport`, degrading cleanly to a local fallback container if App Groups are unprovisioned.
   - Tapping **Open DropPort & Share** walks the `UIResponder` chain to `UIApplication.open(dropport://handoff)` (with an `extensionContext.open` fallback).
   - `PortalController.importPendingShareHandoffs` coalesces concurrent cold-start triggers (`.task`, `scenePhase == .active`, and `.onOpenURL`) and tracks unstarted handoff imports so `dropport://handoff` reliably auto-starts the portal regardless of callback ordering.
3. **Background Grace & Live Activity (`PortalLiveActivityManager`):**
   - Backgrounding starts a `UIBackgroundTask` with a 20-second idle grace window; active transfers keep the portal alive until completion (or OS expiration), then shut down cleanly.
   - ActivityKit updates are throttled to `0.35s` for transfer speed/progress ticks, while phase changes, PIN rotations, and completions flush immediately.

## 3. Embedded HTTP/1.1 Server, Streaming & ZIP Engine

- **Strict Byte-Level Request Parsing (`HTTPRequestParser`):**
  - Enforces `16 KiB` max header block size, `2048`-byte max request line, `64` max headers, and strict `\r\n\r\n` framing.
  - Rejects blank mid-header lines, ASCII control characters, conflicting duplicate `Content-Length` headers, and any `Transfer-Encoding` header (`501 Not Implemented`) to prevent HTTP request smuggling.
  - Parses RFC 9110 single byte ranges (`bytes=start-end`, `bytes=start-`, `bytes=-suffix`) with strict ASCII-digit validation, returning `206 Partial Content`, `416 Range Not Satisfiable`, or falling back to `200 OK` on multi-range/malformed specs.
- **Constant-Memory Socket Streaming (`HTTPConnectionHandler`):**
  - **Uploads (`PUT /api/upload`):** Verifies `Content-Length` (`<= 10 GiB`) and free space (`50 MB` cushion, returning `507 Insufficient Storage`), streams `64 KiB` socket chunks into `tmp/DropPortUploads/<UUID>.part`, and atomically moves finalized files into `Documents/DropPort Received` (visible in the iOS Files app). Finalization ownership detaches from peer socket teardown once all bytes are on disk.
  - **Downloads (`GET /api/files/<id>` & `archive.zip`):** Streams `128 KiB` chunks inside `autoreleasepool`, gating the next read on `NWConnection`'s `.contentProcessed` callback for TCP backpressure.
- **Streaming Multi-File ZIP (`StreamingZIPProducer`):**
  - Validates regular files and pre-computes exact `Local File Header` + payload + `Data Descriptor` + `Central Directory` + `EOCD` byte offsets upfront so `GET /api/files/archive.zip` emits an exact `Content-Length` before streaming byte 1.
  - Uses `STORE` (method `0`), general-purpose bit flag `0x0808` (Data Descriptor + UTF-8 filenames), incremental IEEE 802.3 CRC32, Zip-Slip sanitization, and case-insensitive filename deduplication.

## 4. Security & Embedded Browser Portal

- **Authentication (`SessionAuthenticator`):** Each portal session generates a fresh 256-bit Base64URL QR token, 256-bit session cookie, and 6-digit PIN (`CryptoKit` / `SystemRandomNumberGenerator`). Verification uses fixed-width SHA-256 constant-time XOR equality, rejects non-PIN characters, bounds tracked rate-limit buckets (`max 256`), and enforces per-client brute-force lockouts (`5` failures -> `60s` `429 Too Many Requests` + `Retry-After`).
- **Response & Cookie Hardening (`HTTPResponseBuilder`):** Issues `HttpOnly; SameSite=Strict` cookies, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`, `Cache-Control: no-store`, and an offline-only `Content-Security-Policy` (`default-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'`).
- **Path & XSS Defense (`FilenameSanitizer` & `DropPortPortal.html`):** Rejects traversal (`../`, `..\`), separators, NUL bytes, Windows drive prefixes, and reserved names; strips Unicode bidi-override scalars; checks `resolvingSymlinksInPath()` containment; encodes `Content-Disposition` per RFC 5987; strips `?token=` immediately via `history.replaceState`; and builds all browser DOM via `textContent` / `createTextNode` with zero external CDNs.

## 5. Implementation Reference

| Component | Purpose | Key Files |
| :--- | :--- | :--- |
| **App State & Lifecycle** | `@Observable` portal state, session generations, handoff coalescing, background grace | [`PortalController.swift`](../DropPort/State/PortalController.swift), [`DropPortApp.swift`](../DropPort/DropPortApp.swift) |
| **HTTP/1.1 Server** | `NWListener` lifecycle, request framing, anti-smuggling parser, `64/128 KiB` streaming | [`LocalHTTPServer.swift`](../DropPort/Networking/LocalHTTPServer.swift), [`HTTPRequestParser.swift`](../DropPort/Networking/HTTPRequestParser.swift), [`HTTPConnectionHandler.swift`](../DropPort/Networking/HTTPConnectionHandler.swift), [`HTTPResponseBuilder.swift`](../DropPort/Networking/HTTPResponseBuilder.swift) |
| **Streaming ZIP & CRC32** | Constant-RAM PKWARE `STORE` producer with upfront `Content-Length` | [`StreamingZIPArchive.swift`](../DropPort/Networking/StreamingZIPArchive.swift) |
| **Security & Sanitization** | Token/PIN generation, constant-time compare, brute-force lockout, path/header safety | [`SessionSecurity.swift`](../DropPort/Security/SessionSecurity.swift), [`FilenameSanitizer.swift`](../Shared/FilenameSanitizer.swift) |
| **Storage & Persistence** | `50 MB` free-space checks, collision-safe `.part` finalization, SwiftData history | [`PortalStorageManager.swift`](../DropPort/Storage/PortalStorageManager.swift), [`TransferHistoryRecord.swift`](../DropPort/Models/TransferHistoryRecord.swift) |
| **Extensions & Live Activity** | Disk-streamed Share Sheet handoff and throttled Dynamic Island / Lock Screen UI | [`ShareHandoffStore.swift`](../Shared/ShareHandoffStore.swift), [`ShareViewController.swift`](../DropPortShareExtension/ShareViewController.swift), [`PortalLiveActivityManager.swift`](../DropPort/State/PortalLiveActivityManager.swift), [`DropPortLiveActivityWidget.swift`](../DropPortLiveActivity/DropPortLiveActivityWidget.swift) |
| **Embedded Web Portal** | Zero-CDN single-file HTML/CSS/JS portal served directly from the app bundle | [`DropPortPortal.html`](../DropPort/WebPortal/DropPortPortal.html), [`WebPortalBundle.swift`](../DropPort/WebPortal/WebPortalBundle.swift) |

### Key Architecture Trade-offs

1. **Custom `Network.framework` HTTP/1.1 server instead of Vapor or SwiftNIO:** Keeps the `.ipa` at ~2.1 MB with zero external dependencies and direct control over `64/128 KiB` socket backpressure, at the cost of supporting only the HTTP/1.1 subset needed by DropPort (no HTTP/2 or `Transfer-Encoding: chunked` request bodies).
2. **Uncompressed `STORE` streaming ZIP instead of DEFLATE:** Phone media (HEIC, JPEG, MP4/MOV, PDF) is already compressed; `STORE` enables exact upfront `Content-Length` calculation and low CPU/RAM usage, though uncompressed text files are bundled without compression.
3. **App Group container with automatic local fallback (`ShareHandoffStore`):** Prevents crashes on free/sideloaded builds without provisioned App Group entitlements, though files queued from the Share Extension require matching signing/App Group provisioning to cross into the host app sandbox automatically.
4. **Embedded single-file HTML/CSS/JS portal (`DropPortPortal.html`):** Guarantees offline loading on isolated hotspots with zero CDN dependencies, keeping front-end logic in vanilla DOM APIs instead of a compiled web framework.
