// FineTune/Audio/Tabs/TabLink.swift
import Foundation
import Network
import os

/// The local connection that the browser add-on opens. It accepts this Mac only, and only browser add-ons: a web page
/// cannot fake the `Origin` that the browser sends. Another program or add-on can, so both sides must also know the
/// pairing code before anything else is said.
@MainActor
final class TabLink {
    nonisolated static let port: UInt16 = 47831
    nonisolated static let chromiumAddOnID = "dfdbaaecepcligjkajajmbfekbmcnkfp"

    var onMessage: ((_ connection: Int, _ message: TabMessage) -> Void)?
    var onOpen: ((_ connection: Int, _ remotePort: UInt16) -> Void)?
    var onClose: ((_ connection: Int) -> Void)?

    private let port: UInt16
    private var listener: NWListener?
    private var connections: [Int: NWConnection] = [:]
    private var nextID = 1
    /// Sound goes straight from here to its player. On the main thread it would stop whenever the app is busy for a moment.
    private let queue = DispatchQueue(label: "homewide.tab-link", qos: .userInteractive)
    private let sinks = OSAllocatedUnfairLock<[String: @Sendable (Data) -> Void]>(initialState: [:])
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Homewide", category: "TabLink")

    private let code: () throws -> String
    /// What the other side has to answer, and the connections that did.
    private var challenges: [Int: String] = [:]
    private var trusted: Set<Int> = []

    init(port: UInt16 = TabLink.port, code: @escaping () throws -> String = { try TabSecret.load() }) {
        self.port = port
        self.code = code
    }

    nonisolated static func isAllowed(origin: String?) -> Bool {
        guard let origin else { return false }
        return origin == "chrome-extension://\(chromiumAddOnID)"
            || origin.hasPrefix("moz-extension://") || origin.hasPrefix("safari-web-extension://")
    }

    /// Where the sound of one tab goes from now on. Until there is a sink, it arrives as a message.
    func setSink(_ sink: (@Sendable (Data) -> Void)?, connection: Int, id: String) {
        sinks.withLock { $0["\(connection) \(id)"] = sink }
    }

    func start() {
        guard listener == nil else { return }
        let socket = NWProtocolWebSocket.Options()
        socket.autoReplyPing = true
        socket.maximumMessageSize = 1 << 20
        socket.setClientRequestHandler(queue) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value
            return NWProtocolWebSocket.Response(status: Self.isAllowed(origin: origin) ? .accept : .reject, subprotocol: nil)
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(socket, at: 0)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self else { return connection.cancel() }
                    self.accept(connection)
                }
            }
            listener.stateUpdateHandler = { [logger] state in
                if case .failed(let error) = state { logger.error("Browser link failed: \(error.localizedDescription, privacy: .public)") }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            logger.error("Browser link could not start: \(error.localizedDescription, privacy: .public)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.values.forEach { $0.cancel() }
    }

    func send(_ message: [String: any Sendable], to connection: Int) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        let context = NWConnection.ContentContext(identifier: "message", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        connections[connection]?.send(content: data, contentContext: context, completion: .idempotent)
    }

    private func accept(_ connection: NWConnection) {
        let id = nextID
        nextID += 1
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self, sinks] state in
            switch state {
            case .ready:
                Self.receive(from: connection, id: id, sinks: sinks) { message in
                    Self.onMain {
                        guard let self, self.connections[id] != nil else { return }
                        guard let message else { return self.close(id) }
                        if self.trusted.contains(id) { self.onMessage?(id, message) } else { self.greet(id, message) }
                    }
                }
            case .failed, .cancelled: Self.onMain { self?.close(id) }
            default: break
            }
        }
        connection.start(queue: queue)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            if let self, !self.trusted.contains(id) { self.close(id) }
        }
    }

    /// hello -> prove -> proof -> ready. Anything else from a stranger ends the connection.
    private func greet(_ id: Int, _ message: TabMessage) {
        do {
            if message.type == "hello", challenges[id] == nil, let theirs = message.nonce, (16...64).contains(theirs.count) {
                let ours = TabSecret.random(), challenge = "\(theirs)|\(ours)"
                challenges[id] = challenge
                return send(["type": "prove", "nonce": ours, "proof": TabSecret.proof("homewide", challenge, code: try code())], to: id)
            }
            if message.type == "proof", let challenge = challenges[id], TabSecret.isValid(message.proof, "add-on", challenge, code: try code()) {
                trusted.insert(id)
                if case .hostPort(_, let remote) = connections[id]?.endpoint { onOpen?(id, remote.rawValue) }
                return send(["type": "ready"], to: id)
            }
            logger.warning("Browser link refused: it does not know the pairing code")
        } catch {
            logger.error("Browser link has no pairing code: \(error.localizedDescription, privacy: .public)")
        }
        close(id)
    }

    /// Unlike tasks, blocks on the main queue keep their order.
    private nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }

    /// Hands over every message, and nil at the end.
    private nonisolated static func receive(from connection: NWConnection, id: Int, sinks: OSAllocatedUnfairLock<[String: @Sendable (Data) -> Void]>,
                                            handler: @escaping @Sendable (TabMessage?) -> Void) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data, !data.isEmpty else { return handler(nil) }
            if let message = try? JSONDecoder().decode(TabMessage.self, from: data) {
                if message.type == "sound", let sink = sinks.withLock({ $0["\(id) \(message.id)"] }) {
                    if let sound = message.data.flatMap({ Data(base64Encoded: $0) }) { sink(sound) }
                } else {
                    handler(message)
                }
            }
            receive(from: connection, id: id, sinks: sinks, handler: handler)
        }
    }

    private func close(_ id: Int) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        connection.cancel()
        challenges[id] = nil
        if trusted.remove(id) != nil { onClose?(id) }
    }
}
