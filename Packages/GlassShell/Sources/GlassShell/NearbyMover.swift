// SPDX-License-Identifier: AGPL-3.0-only
#if canImport(Network)
    import Foundation
    import GlassCore
    import Network
    import Security

    /// Two iPhones side by side, over Wi-Fi or straight from one to the other. Bonjour announces a random
    /// name, and the system's TLS lets nobody in without the key in the QR code.
    public struct NearbyMover: MoveTransport {
        public init() {}

        public func makeCode() throws -> MoveCode {
            func random(_ count: Int) throws -> [UInt8] {
                var bytes = [UInt8](repeating: 0, count: count)
                guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
                    throw MoveFailure.unavailable
                }
                return bytes
            }
            guard
                let code = MoveCode(
                    service: try random(MoveCode.serviceByteCount),
                    key: try random(MoveCode.keyByteCount))
            else { throw MoveFailure.unavailable }
            return code
        }

        public func accept(_ code: MoveCode) async throws -> any MoveChannel {
            try await MoveSender(code: code).accept()
        }

        public func connect(_ code: MoveCode) async throws -> any MoveChannel {
            try await MoveReceiver(code: code).connect()
        }

        public func freeBytes() -> Int64? {
            let values = try? URL.temporaryDirectory.resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
            ])
            // The first one counts what the system would clear for us, and is zero when it cannot tell.
            return [
                values?.volumeAvailableCapacityForImportantUsage,
                values?.volumeAvailableCapacity.map(Int64.init),
            ].compactMap(\.self).max()
        }
    }

    private enum MoveLink {
        static let service = "_nordveil-move._tcp"
        static let queue = DispatchQueue(label: "move.link")
        /// iOS asks for the local network while the search is already running, and says no until then.
        static let permissionLimit = DispatchTimeInterval.seconds(30)
        static let handshakeLimit = DispatchTimeInterval.seconds(10)
        /// ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256. The only suite with a key of our own that also makes
        /// fresh keys for each connection, and the system offers it in TLS 1.2 only.
        private static let suite = tls_ciphersuite_t(rawValue: 0xCCAC)

        static func parameters(_ code: MoveCode) throws -> NWParameters {
            guard let suite else { throw MoveFailure.unavailable }
            let tls = NWProtocolTLS.Options()
            let options = tls.securityProtocolOptions
            sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
            sec_protocol_options_append_tls_ciphersuite(options, suite)
            sec_protocol_options_set_tls_resumption_enabled(options, false)
            sec_protocol_options_set_tls_tickets_enabled(options, false)
            sec_protocol_options_add_pre_shared_key(
                options, dispatchData(code.key), dispatchData(Data(code.serviceID.utf8)))
            let tcp = NWProtocolTCP.Options()
            // An iPhone that is gone has to be noticed while the other one waits for its word.
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 5
            tcp.keepaliveInterval = 3
            tcp.keepaliveCount = 5
            return nearby(NWParameters(tls: tls, tcp: tcp))
        }

        static func nearby(_ parameters: NWParameters) -> NWParameters {
            parameters.includePeerToPeer = true
            parameters.prohibitedInterfaceTypes = [.cellular]
            return parameters
        }

        /// The system falls back to another suite without a word when it does not like one.
        static func isTrusted(_ connection: NWConnection) -> Bool {
            let metadata = connection.metadata(definition: NWProtocolTLS.definition)
            guard let tls = metadata as? NWProtocolTLS.Metadata else { return false }
            let security = tls.securityProtocolMetadata
            return sec_protocol_metadata_get_negotiated_tls_ciphersuite(security) == suite
                && sec_protocol_metadata_get_negotiated_tls_protocol_version(security) == .TLSv12
        }

        static func isDenied(_ error: NWError) -> Bool {
            if case .dns(let code) = error {
                code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied)
            } else {
                false
            }
        }

        private static func dispatchData(_ data: Data) -> dispatch_data_t {
            data.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t
        }
    }

    /// The old iPhone. Lets one connection in, and gives the code up after three that failed to prove
    /// that they know it.
    private struct MoveSender {
        private static let strangerLimit = 3
        private static let pendingLimit = 4

        private enum Event {
            case listener(NWListener.State)
            case denied
            case incoming(NWConnection)
            case changed(NWConnection, NWConnection.State)
            case expired(NWConnection)
        }

        let code: MoveCode

        func accept() async throws -> any MoveChannel {
            let (events, feed) = AsyncStream<Event>.makeStream()
            let listener = try NWListener(using: MoveLink.parameters(code))
            listener.service = NWListener.Service(name: code.serviceID, type: MoveLink.service)
            listener.stateUpdateHandler = { feed.yield(.listener($0)) }
            listener.newConnectionHandler = { feed.yield(.incoming($0)) }
            var pending: [NWConnection] = []
            defer {
                listener.cancel()
                pending.forEach { $0.cancel() }
                feed.finish()
            }
            listener.start(queue: MoveLink.queue)
            var strangers = 0
            var mayListen = false
            for await event in events {
                switch event {
                case .listener(.ready): mayListen = true
                case .listener(.failed): throw MoveFailure.unavailable
                case .listener(.waiting(let error)) where MoveLink.isDenied(error):
                    mayListen = false
                    MoveLink.queue.asyncAfter(deadline: .now() + MoveLink.permissionLimit) {
                        feed.yield(.denied)
                    }
                case .listener: break
                case .denied: if !mayListen { throw MoveFailure.noLocalNetwork }
                case .incoming(let connection):
                    guard pending.count < Self.pendingLimit else {
                        connection.cancel()
                        continue
                    }
                    pending.append(connection)
                    connection.stateUpdateHandler = { feed.yield(.changed(connection, $0)) }
                    connection.start(queue: MoveLink.queue)
                    MoveLink.queue.asyncAfter(deadline: .now() + MoveLink.handshakeLimit) {
                        feed.yield(.expired(connection))
                    }
                case .changed(let connection, .ready):
                    guard let index = pending.firstIndex(where: { $0 === connection }) else {
                        continue
                    }
                    pending.remove(at: index)
                    connection.stateUpdateHandler = nil
                    guard MoveLink.isTrusted(connection) else {
                        connection.cancel()
                        strangers += 1
                        break
                    }
                    return NearbyChannel(connection: connection)
                case .changed(let connection, .failed(let error)),
                    .changed(let connection, .waiting(let error)):
                    if drop(connection, from: &pending), Self.isRefusal(error) { strangers += 1 }
                case .changed: break
                // A bad network looks the same, so this only makes room.
                case .expired(let connection): _ = drop(connection, from: &pending)
                }
                guard strangers < Self.strangerLimit else { throw MoveFailure.tooManyStrangers }
            }
            throw CancellationError()
        }

        private func drop(_ connection: NWConnection, from pending: inout [NWConnection]) -> Bool {
            guard let index = pending.firstIndex(where: { $0 === connection }) else { return false }
            pending.remove(at: index)
            connection.stateUpdateHandler = nil
            connection.cancel()
            return true
        }

        /// The system tries several addresses at once and closes all but the fastest. Those knew the code
        /// or never got to say so.
        private static func isRefusal(_ error: NWError) -> Bool {
            guard case .tls(let status) = error else { return false }
            return ![errSSLClosedNoNotify, errSSLClosedGraceful, errSSLClosedAbort].contains(status)
        }
    }

    /// The new iPhone. Looks for the announced name until it appears.
    private struct MoveReceiver {
        private static let retryDelay = DispatchTimeInterval.seconds(1)

        private enum Event {
            case browser(NWBrowser.State)
            case denied
            case found(NWEndpoint)
            case changed(NWConnection, NWConnection.State)
            case expired(NWConnection)
        }

        let code: MoveCode

        func connect() async throws -> any MoveChannel {
            let (events, feed) = AsyncStream<Event>.makeStream()
            let browser = NWBrowser(
                for: .bonjour(type: MoveLink.service, domain: nil),
                using: MoveLink.nearby(NWParameters()))
            browser.stateUpdateHandler = { feed.yield(.browser($0)) }
            browser.browseResultsChangedHandler = { [serviceID = code.serviceID] results, _ in
                let match = results.first {
                    if case .service(serviceID, _, _, _) = $0.endpoint { true } else { false }
                }
                if let match { feed.yield(.found(match.endpoint)) }
            }
            var current: NWConnection?
            defer {
                browser.cancel()
                current?.cancel()
                feed.finish()
            }
            browser.start(queue: MoveLink.queue)
            var maySearch = false
            for await event in events {
                switch event {
                case .browser(.ready): maySearch = true
                case .browser(.failed): throw MoveFailure.unavailable
                case .browser(.waiting(let error)) where MoveLink.isDenied(error):
                    maySearch = false
                    MoveLink.queue.asyncAfter(deadline: .now() + MoveLink.permissionLimit) {
                        feed.yield(.denied)
                    }
                case .browser: break
                case .denied: if !maySearch { throw MoveFailure.noLocalNetwork }
                case .found(let endpoint):
                    guard current == nil else { continue }
                    let connection = NWConnection(
                        to: endpoint, using: try MoveLink.parameters(code))
                    current = connection
                    connection.stateUpdateHandler = { feed.yield(.changed(connection, $0)) }
                    connection.start(queue: MoveLink.queue)
                    MoveLink.queue.asyncAfter(deadline: .now() + MoveLink.handshakeLimit) {
                        feed.yield(.expired(connection))
                    }
                case .changed(let connection, let state):
                    guard connection === current else { continue }
                    switch state {
                    case .ready:
                        connection.stateUpdateHandler = nil
                        guard MoveLink.isTrusted(connection) else { throw MoveFailure.wrongCode }
                        current = nil
                        return NearbyChannel(connection: connection)
                    case .waiting(.tls), .failed(.tls): throw MoveFailure.wrongCode
                    case .waiting(let error) where MoveLink.isDenied(error):
                        throw MoveFailure.noLocalNetwork
                    // A refused connection waits for another network, and that never comes.
                    case .waiting, .failed:
                        current = nil
                        retry(connection, feed)
                    default: break
                    }
                case .expired(let connection):
                    guard connection === current else { continue }
                    current = nil
                    retry(connection, feed)
                }
            }
            throw CancellationError()
        }

        private func retry(
            _ connection: NWConnection, _ feed: AsyncStream<Event>.Continuation
        ) {
            connection.stateUpdateHandler = nil
            connection.cancel()
            let endpoint = connection.endpoint
            MoveLink.queue.asyncAfter(deadline: .now() + Self.retryDelay) {
                feed.yield(.found(endpoint))
            }
        }
    }

    private struct NearbyChannel: MoveChannel {
        private static let flushLimit = DispatchTimeInterval.seconds(1)
        let connection: NWConnection

        func send(_ data: Data) async throws {
            try await cancelling {
                try await withCheckedThrowingContinuation {
                    (done: CheckedContinuation<Void, any Error>) in
                    connection.send(
                        content: data,
                        completion: .contentProcessed { error in
                            if let error { done.resume(throwing: error) } else { done.resume() }
                        })
                }
            }
        }

        func receive() async throws -> Data? {
            let data = try await cancelling {
                try await withCheckedThrowingContinuation {
                    (done: CheckedContinuation<Data?, any Error>) in
                    connection.receive(
                        minimumIncompleteLength: 1, maximumLength: MoveFrame.maxChunk
                    ) { data, _, _, error in
                        if let data, !data.isEmpty {
                            done.resume(returning: data)
                        } else if let error {
                            done.resume(throwing: error)
                        } else {
                            done.resume(returning: nil)
                        }
                    }
                }
            }
            // A cancelled connection can look like one that was closed.
            if data == nil { try Task.checkCancellation() }
            return data
        }

        func close() async {
            guard !Task.isCancelled else { return connection.cancel() }
            // An iPhone that is gone takes nothing any more.
            MoveLink.queue.asyncAfter(deadline: .now() + Self.flushLimit) { connection.cancel() }
            await withTaskCancellationHandler {
                await withCheckedContinuation { done in
                    connection.send(
                        content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in done.resume() })
                }
            } onCancel: {
                connection.cancel()
            }
            connection.cancel()
        }

        /// The system answers every open call when the connection is cancelled.
        private func cancelling<Value: Sendable>(
            _ work: () async throws -> Value
        ) async throws -> Value {
            do {
                return try await withTaskCancellationHandler {
                    try await work()
                } onCancel: {
                    connection.cancel()
                }
            } catch is NWError {
                try Task.checkCancellation()
                throw MoveFailure.cutShort
            }
        }
    }
#endif
