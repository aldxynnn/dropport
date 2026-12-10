import Foundation
import Network
import os

nonisolated final class LocalHTTPServer: @unchecked Sendable {
    private let serverQueue = DispatchQueue(label: "com.dropport.http.server", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.aldxynnn.DropPort", category: "LocalHTTPServer")

    // Accessed exclusively on `serverQueue`.
    private var listener: NWListener?
    private var activeConnections: [UUID: HTTPConnectionHandler] = [:]
    private var handlers: LocalHTTPServerHandlers?
    private var onStateChange: (@Sendable (PortalLifecycleState) -> Void)?

    func start(
        preferredPort: UInt16? = nil,
        handlers: LocalHTTPServerHandlers,
        onStateChange: @escaping @Sendable (PortalLifecycleState) -> Void
    ) {
        serverQueue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue(notify: false)
            self.handlers = handlers
            self.onStateChange = onStateChange

            onStateChange(.starting)

            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true

            let listener: NWListener
            do {
                if let preferredPort, let nwPort = NWEndpoint.Port(rawValue: preferredPort) {
                    listener = try NWListener(using: parameters, on: nwPort)
                } else {
                    listener = try NWListener(using: parameters)
                }
            } catch {
                self.logger.error("Failed to create NWListener: \(error.localizedDescription, privacy: .public)")
                onStateChange(.failed("Could not open local port: \(error.localizedDescription)"))
                return
            }

            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    if let port = self.listener?.port?.rawValue {
                        self.logger.info("DropPort server listening on port \(port)")
                        self.onStateChange?(.running(port: port))
                    } else {
                        self.onStateChange?(.failed("Local port unavailable."))
                    }
                case .failed(let error):
                    self.logger.error("NWListener failed: \(error.localizedDescription, privacy: .public)")
                    self.stopOnQueue(notify: false)
                    self.onStateChange?(.failed("Local server stopped: \(error.localizedDescription)"))
                case .cancelled:
                    break
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] nwConnection in
                self?.acceptConnection(nwConnection)
            }

            self.listener = listener
            listener.start(queue: self.serverQueue)
        }
    }

    func stop() {
        serverQueue.async { [weak self] in
            self?.stopOnQueue(notify: true)
        }
    }

    private func acceptConnection(_ nwConnection: NWConnection) {
        guard let handlers else {
            nwConnection.cancel()
            return
        }

        let handler = HTTPConnectionHandler(
            connection: nwConnection,
            handlers: handlers
        ) { [weak self] connectionID in
            self?.serverQueue.async { [weak self] in
                self?.activeConnections.removeValue(forKey: connectionID)
            }
        }

        activeConnections[handler.id] = handler
        handler.start()
    }

    private func stopOnQueue(notify: Bool) {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil

        let connections = Array(activeConnections.values)
        activeConnections.removeAll()
        for connection in connections {
            connection.cancel()
        }

        if notify {
            onStateChange?(.stopped)
        }
    }
}
