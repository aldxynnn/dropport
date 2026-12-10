import Foundation
import ObjectiveC
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Nonisolated Memory-Safe Attachment Loader

private nonisolated struct ItemProviderBox: @unchecked Sendable {
    let provider: NSItemProvider
}

private nonisolated enum ShareAttachmentLoader {
    static func stage(_ box: ItemProviderBox, into store: ShareHandoffStore) async -> ShareHandoffItem? {
        let provider = box.provider

        // 1. Prioritize disk-backed file representations for media & documents so large 4K videos
        // stream/copy directly from temporary URLs without buffering in Share Extension RAM.
        let fileTypes: [(UTType, String?)] = [
            (.movie, "mov"),
            (.video, "mp4"),
            (.image, "jpg"),
            (.pdf, "pdf"),
            (.audio, "m4a"),
            (.archive, "zip")
        ]

        for (type, fallbackExt) in fileTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            if let item = await stageFileRepresentation(
                box: box,
                typeIdentifier: type.identifier,
                fallbackExtension: fallbackExt,
                store: store
            ) {
                return item
            }
        }

        // 2. Direct file URLs (e.g. shared from Files app).
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let item = await stageFileRepresentation(
                box: box,
                typeIdentifier: UTType.fileURL.identifier,
                fallbackExtension: nil,
                store: store
            ) {
                return item
            }
            if let item = await stageURLItem(
                box: box,
                typeIdentifier: UTType.fileURL.identifier,
                store: store
            ) {
                return item
            }
        }

        // 3. Web URLs -> Clipboard drop (or file copy if provider yields a file URL).
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let item = await stageURLItem(
                box: box,
                typeIdentifier: UTType.url.identifier,
                store: store
            ) {
                return item
            }
        }

        // 4. Plain text -> Clipboard drop.
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let item = await stageTextItem(box: box, store: store) {
                return item
            }
        }

        // 5. Generic file fallback (arbitrary document types).
        if provider.hasItemConformingToTypeIdentifier(UTType.item.identifier) {
            return await stageFileRepresentation(
                box: box,
                typeIdentifier: UTType.item.identifier,
                fallbackExtension: nil,
                store: store
            )
        }

        return nil
    }

    private static func stageFileRepresentation(
        box: ItemProviderBox,
        typeIdentifier: String,
        fallbackExtension: String?,
        store: ShareHandoffStore
    ) async -> ShareHandoffItem? {
        let suggestedName = box.provider.suggestedName
        return await withCheckedContinuation { continuation in
            _ = box.provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                guard let tempURL else {
                    continuation.resume(returning: nil)
                    return
                }
                let accessed = tempURL.startAccessingSecurityScopedResource()
                defer {
                    if accessed {
                        tempURL.stopAccessingSecurityScopedResource()
                    }
                }
                let item = try? store.enqueueFile(
                    from: tempURL,
                    preferredFilename: suggestedName,
                    fallbackExtension: fallbackExtension
                )
                continuation.resume(returning: item)
            }
        }
    }

    private static func stageURLItem(
        box: ItemProviderBox,
        typeIdentifier: String,
        store: ShareHandoffStore
    ) async -> ShareHandoffItem? {
        let suggestedName = box.provider.suggestedName
        return await withCheckedContinuation { continuation in
            box.provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { rawItem, _ in
                let resolvedURL: URL?
                if let url = rawItem as? URL {
                    resolvedURL = url
                } else if let nsURL = rawItem as? NSURL {
                    resolvedURL = nsURL as URL
                } else if let data = rawItem as? Data,
                          let str = String(data: data, encoding: .utf8) {
                    resolvedURL = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines))
                } else if let str = rawItem as? String {
                    resolvedURL = URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines))
                } else {
                    resolvedURL = nil
                }

                guard let resolvedURL else {
                    continuation.resume(returning: nil)
                    return
                }

                if resolvedURL.isFileURL {
                    let accessed = resolvedURL.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            resolvedURL.stopAccessingSecurityScopedResource()
                        }
                    }
                    let item = try? store.enqueueFile(
                        from: resolvedURL,
                        preferredFilename: suggestedName
                    )
                    continuation.resume(returning: item)
                } else {
                    let item = try? store.enqueueText(resolvedURL.absoluteString)
                    continuation.resume(returning: item)
                }
            }
        }
    }

    private static func stageTextItem(
        box: ItemProviderBox,
        store: ShareHandoffStore
    ) async -> ShareHandoffItem? {
        return await withCheckedContinuation { continuation in
            box.provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { rawItem, _ in
                let text: String?
                if let str = rawItem as? String {
                    text = str
                } else if let nsStr = rawItem as? NSString {
                    text = nsStr as String
                } else if let data = rawItem as? Data {
                    text = String(data: data, encoding: .utf8)
                } else {
                    text = nil
                }

                guard let text else {
                    continuation.resume(returning: nil)
                    return
                }
                let item = try? store.enqueueText(text)
                continuation.resume(returning: item)
            }
        }
    }
}

// MARK: - Share Extension View Model

@MainActor
@Observable
final class ShareExtensionViewModel {
    enum Phase: Equatable {
        case staging
        case ready
        case empty
        case failed(String)
    }

    private(set) var phase: Phase = .staging
    private(set) var stagedItems: [ShareHandoffItem] = []
    private(set) var skippedCount = 0
    let isUsingAppGroup: Bool

    private let store: ShareHandoffStore

    init(store: ShareHandoffStore = ShareHandoffStore()) {
        self.store = store
        self.isUsingAppGroup = store.isUsingAppGroup
    }

    var totalBytes: Int64 {
        stagedItems.reduce(0) { $0 + $1.fileSize }
    }

    func process(extensionItems: [NSExtensionItem]) async {
        phase = .staging
        stagedItems.removeAll()
        skippedCount = 0

        var boxes: [ItemProviderBox] = []
        for item in extensionItems {
            if let attachments = item.attachments {
                for provider in attachments {
                    boxes.append(ItemProviderBox(provider: provider))
                }
            }
        }

        guard !boxes.isEmpty else {
            phase = .empty
            return
        }

        let storeRef = store
        var collected: [ShareHandoffItem] = []
        var skipped = 0

        for box in boxes {
            if let staged = await ShareAttachmentLoader.stage(box, into: storeRef) {
                collected.append(staged)
            } else {
                skipped += 1
            }
        }

        stagedItems = collected
        skippedCount = skipped

        if collected.isEmpty {
            phase = .failed("DropPort could not read the selected item.")
        } else {
            phase = .ready
        }
    }
}

// MARK: - Share Extension UI

private struct ShareExtensionSheetView: View {
    let viewModel: ShareExtensionViewModel
    let onOpenDropPort: () -> Void
    let onDismiss: () -> Void

    private static let brandBlue = Color(red: 0.039, green: 0.400, blue: 1.0)

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                headerBadge

                switch viewModel.phase {
                case .staging:
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("Staging items safely on disk…")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)

                case .ready:
                    stagedItemsSummary

                case .empty:
                    Text("No compatible files or text were shared.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 24)

                case .failed(let message):
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 20)
                }

                if !viewModel.isUsingAppGroup && viewModel.phase == .ready {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("Using local fallback container (App Group unprovisioned in unsigned build).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color(uiColor: .tertiarySystemGroupedBackground))
                    )
                }

                Spacer(minLength: 0)

                actionButtons
            }
            .padding(20)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Share to DropPort")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onDismiss)
                }
            }
        }
    }

    private var headerBadge: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Self.brandBlue.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: "dot.radiowaves.up.forward")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Self.brandBlue)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(headlineText)
                    .font(.headline)
                Text(subtitleText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private var stagedItemsSummary: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(viewModel.stagedItems.prefix(4).enumerated()), id: \.element.id) { idx, item in
                HStack(spacing: 10) {
                    Image(systemName: item.kind == .text ? "text.quote" : "doc.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Self.brandBlue)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Self.brandBlue.opacity(0.10))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.displayName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text(item.kind == .text
                             ? "Clipboard text"
                             : ByteCountFormatter.string(fromByteCount: item.fileSize, countStyle: .file))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.subheadline)
                }
                .padding(.vertical, 8)

                if idx < min(viewModel.stagedItems.count, 4) - 1 {
                    Divider()
                        .padding(.leading, 38)
                }
            }

            if viewModel.stagedItems.count > 4 {
                Divider()
                    .padding(.vertical, 6)
                Text("+ \(viewModel.stagedItems.count - 4) more items queued")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if viewModel.phase == .ready {
                Button(action: onOpenDropPort) {
                    Label("Open DropPort & Share", systemImage: "arrow.up.forward.app.fill")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                }
                .buttonStyle(.borderedProminent)
                .tint(Self.brandBlue)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .controlSize(.large)

                Button("Keep in Queue", action: onDismiss)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            } else if viewModel.phase != .staging {
                Button("Done", action: onDismiss)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var headlineText: String {
        switch viewModel.phase {
        case .staging:
            return "Preparing for DropPort"
        case .ready:
            let count = viewModel.stagedItems.count
            return count == 1 ? "1 Item Ready" : "\(count) Items Ready"
        case .empty:
            return "Nothing to Share"
        case .failed:
            return "Unable to Stage"
        }
    }

    private var subtitleText: String {
        switch viewModel.phase {
        case .staging:
            return "Streaming directly to shared container"
        case .ready:
            let formatted = ByteCountFormatter.string(fromByteCount: viewModel.totalBytes, countStyle: .file)
            return "Queued for local Wi-Fi transfer · \(formatted)"
        case .empty, .failed:
            return "100% local offline handoff"
        }
    }
}

// MARK: - Principal Share View Controller

final class ShareViewController: UIViewController {
    private let viewModel = ShareExtensionViewModel()
    private var stagingTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()

        let sheetView = ShareExtensionSheetView(
            viewModel: viewModel,
            onOpenDropPort: { [weak self] in
                self?.openHostAppAndComplete()
            },
            onDismiss: { [weak self] in
                self?.completeExtension()
            }
        )

        let host = UIHostingController(rootView: sheetView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        stagingTask = Task { @MainActor [weak self] in
            await self?.viewModel.process(extensionItems: items)
        }
    }

    private func completeExtension() {
        stagingTask?.cancel()
        extensionContext?.completeRequest(returningItems: nil)
    }

    private func openHostAppAndComplete() {
        let deepLink = DropPortSharedConfig.handoffDeepLink
        let selector = NSSelectorFromString("openURL:options:completionHandler:")

        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector),
               let methodIMP = class_getMethodImplementation(type(of: current), selector) {
                typealias OpenURLFunc = @convention(c) (
                    AnyObject,
                    Selector,
                    NSURL,
                    NSDictionary,
                    (@convention(block) (Bool) -> Void)?
                ) -> Void
                let openURL = unsafeBitCast(methodIMP, to: OpenURLFunc.self)
                openURL(current, selector, deepLink as NSURL, NSDictionary(), nil)
                break
            }
            responder = current.next
        }

        extensionContext?.completeRequest(returningItems: nil)
    }
}
