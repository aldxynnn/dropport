# Changelog

## v2.0.1
- Fixed Share Extension host app handoff and embedded README screenshots.

## v2.0.0
- **iOS Share Extension (`Share to DropPort`):** Share photos, 4K videos, PDFs, files, links, or text directly from Photos, Safari, Files, or other iOS apps using disk-to-disk streaming (`loadFileRepresentation`) with App Group / local fallback container.
- **Live Activity & Dynamic Island (`WidgetKit` + `ActivityKit`):** Live portal status, local LAN address, pairing PIN / active peer indicator, and transfer progress & MB/s speed across Lock Screen, StandBy, and Dynamic Island on iOS 18+.
- **One-Click "Download All (.zip)" (`GET /api/files/archive.zip`):** Pure-Swift streaming ZIP (`STORE` + IEEE 802.3 CRC32) writer with pre-computed `Content-Length`, Zip-Slip sanitization, and collision deduplication.
- **Offline Transfer History (`SwiftData`) & Haptics:** On-device transfer history with one-tap clear and SwiftUI `sensoryFeedback`.

## v1.0.0
- Initial release: embedded offline HTTP/1.1 server inside iOS using `Network.framework`, QR + 6-digit PIN pairing, bidirectional file streaming, and shared live clipboard.
