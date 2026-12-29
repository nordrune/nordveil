// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// `NetworkConfig`: how the core reaches servers. The core forgets it when the app ends, so
/// `ChatClient` keeps a copy in the core's encrypted settings and restores it before connecting.
public struct NetworkConfig: Equatable, Sendable {
    /// Which connections share a transport session, and which get their own proxy credentials.
    public enum Isolation: String, CaseIterable, Sendable {
        case user
        case session
        case server
        case entity
    }

    public enum OnionHosts: CaseIterable, Sendable {
        case no
        case preferred
        case required
    }

    public enum PrivateRouting: String, CaseIterable, Sendable {
        case always
        case unknown
        case unprotected
        case never
    }

    public enum RoutingFallback: String, CaseIterable, Sendable {
        case allow
        case allowProtected
        case prohibit
    }

    public enum WebPort: String, CaseIterable, Sendable {
        case all
        case preset
        case off
    }

    /// Durations are microseconds, as in the core.
    public enum Interval: CaseIterable, Identifiable, Sendable {
        case connect
        case connectInBackground
        case reply
        case replyInBackground
        case perKilobyte
        case ping

        public var id: Self { self }

        var path: [String] {
            switch self {
            case .connect: ["tcpConnectTimeout", "interactiveTimeout"]
            case .connectInBackground: ["tcpConnectTimeout", "backgroundTimeout"]
            case .reply: ["tcpTimeout", "interactiveTimeout"]
            case .replyInBackground: ["tcpTimeout", "backgroundTimeout"]
            case .perKilobyte: ["tcpTimeoutPerKb"]
            case .ping: ["smpPingInterval"]
            }
        }

        public var choices: [Int] {
            switch self {
            case .connect: [10_000_000, 15_000_000, 20_000_000, 30_000_000]
            case .connectInBackground: [30_000_000, 45_000_000, 60_000_000, 90_000_000]
            case .reply: [5_000_000, 7_000_000, 10_000_000, 15_000_000, 20_000_000]
            case .replyInBackground: [15_000_000, 20_000_000, 30_000_000, 45_000_000, 60_000_000]
            case .perKilobyte: [2_500, 5_000, 10_000, 15_000, 20_000, 30_000]
            case .ping:
                [
                    120_000_000, 300_000_000, 600_000_000, 1_200_000_000, 2_400_000_000,
                    3_600_000_000,
                ]
            }
        }
    }

    public enum KeepAliveField: String, CaseIterable, Identifiable, Sendable {
        case keepIdle
        case keepIntvl
        case keepCnt

        public var id: Self { self }

        public var choices: [Int] {
            switch self {
            case .keepIdle: [15, 30, 60, 120, 180]
            case .keepIntvl: [5, 10, 15, 30, 60]
            case .keepCnt: [1, 2, 4, 6, 8]
            }
        }

        var standard: Int {
            switch self {
            case .keepIdle: 30
            case .keepIntvl: 15
            case .keepCnt: 4
            }
        }
    }

    public static let pingCounts = [1, 2, 3, 5, 8]

    var raw: JSONValue

    init(raw: JSONValue) { self.raw = raw }

    /// Upstream's app defaults, which `ChatClient` also uses until the user saves other ones. The
    /// core's own are looser: they never route privately.
    public init() {
        raw = .object([:])
        reset()
    }

    /// Nil also when the core reports a proxy this app cannot read. `hasProxy` tells the two apart.
    public var proxy: SocksProxy? {
        get { raw["socksProxy"]?.string.flatMap(SocksProxy.init) }
        set { raw["socksProxy"] = newValue.map { .string($0.text) } }
    }

    public var hasProxy: Bool { raw["socksProxy"] != nil }

    public var isolation: Isolation {
        get { raw["sessionMode", default: .session] }
        set { raw["sessionMode", default: .session] = newValue }
    }

    /// The core's own default, `onionViaSocks`, uses onion hosts as soon as there is a proxy. It reads
    /// as `no`, and writing any choice replaces it.
    public var onionHosts: OnionHosts {
        get {
            guard raw["hostMode"]?.string == "onion" else { return .no }
            return raw["requiredHostMode", default: false] ? .required : .preferred
        }
        set {
            raw["hostMode"] = .string(newValue == .no ? "public" : "onion")
            raw["requiredHostMode"] = .bool(newValue != .preferred)
        }
    }

    public var privateRouting: PrivateRouting {
        get { raw["smpProxyMode", default: .never] }
        set { raw["smpProxyMode", default: .never] = newValue }
    }

    public var routingFallback: RoutingFallback {
        get { raw["smpProxyFallback", default: .allow] }
        set { raw["smpProxyFallback", default: .allow] = newValue }
    }

    public var webPort: WebPort {
        get { raw["smpWebPortServers", default: .preset] }
        set { raw["smpWebPortServers", default: .preset] = newValue }
    }

    public var pingCount: Int {
        get { raw["smpPingCount", default: 3] }
        set { raw["smpPingCount", default: 3] = newValue }
    }

    public subscript(interval: Interval) -> Int {
        get { interval.path.reduce(raw) { $0?[$1] }?.int ?? 0 }
        set {
            let path = interval.path
            guard path.count == 2 else { return raw[path[0]] = .integer(Int64(newValue)) }
            var group = raw[path[0]] ?? .object([:])
            group[path[1]] = .integer(Int64(newValue))
            raw[path[0]] = group
        }
    }

    /// The core reads a missing record as keep-alive turned off.
    public var keepsAlive: Bool {
        get { raw["tcpKeepAlive"] != nil }
        set {
            guard newValue != keepsAlive else { return }
            raw["tcpKeepAlive"] =
                newValue
                ? .object(
                    Dictionary(
                        uniqueKeysWithValues: KeepAliveField.allCases.map {
                            ($0.rawValue, .integer(Int64($0.standard)))
                        })) : nil
        }
    }

    public subscript(field: KeepAliveField) -> Int {
        get { raw["tcpKeepAlive"]?[field.rawValue]?.int ?? field.standard }
        set {
            guard var record = raw["tcpKeepAlive"] else { return }
            record[field.rawValue] = .integer(Int64(newValue))
            raw["tcpKeepAlive"] = record
        }
    }

    /// `NetCfg.defaults` in the pinned app.
    public mutating func reset() {
        raw["socksProxy"] = nil
        raw["socksMode"] = .string("always")
        raw["hostMode"] = .string("public")
        raw["requiredHostMode"] = .bool(true)
        isolation = .session
        privateRouting = .always
        routingFallback = .allowProtected
        webPort = .preset
        self[.connect] = 15_000_000
        self[.connectInBackground] = 45_000_000
        self[.reply] = 10_000_000
        self[.replyInBackground] = 30_000_000
        self[.perKilobyte] = 10_000
        raw["rcvConcurrency"] = .integer(12)
        keepsAlive = false
        keepsAlive = true
        self[.ping] = 1_200_000_000
        pingCount = 3
        raw["logTLSErrors"] = .bool(false)
    }

    /// `NetCfg.proxyDefaults` in the pinned app, for slow routes such as Tor or a VPN.
    public mutating func useProxyTimeouts() {
        self[.connect] = 30_000_000
        self[.connectInBackground] = 60_000_000
        self[.reply] = 20_000_000
        self[.replyInBackground] = 40_000_000
        self[.perKilobyte] = 15_000
        raw["rcvConcurrency"] = .integer(8)
        self[.ping] = 1_200_000_000
    }
}

/// `SocksProxyWithAuth` in the core's text form, `[user:password@|@]host:port`.
public struct SocksProxy: Equatable, Sendable {
    public enum Access: Equatable, Sendable {
        /// The core makes up credentials for each session, so Tor gives each its own circuit.
        case isolated
        case open
        case login(user: String, password: String)
    }

    public var host: String
    public var port: Int
    public var access: Access

    public init(host: String = "127.0.0.1", port: Int = 9050, access: Access = .isolated) {
        self.host = host
        self.port = port
        self.access = access
    }

    init?(_ text: String) {
        let parts = text.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let address = parts[parts.count - 1]
        guard let colon = address.lastIndex(of: ":"),
            let port = Int(address[address.index(after: colon)...])
        else { return nil }
        host = address[..<colon].trimmingCharacters(in: ["[", "]"])
        self.port = port
        if parts.count == 1 {
            access = .isolated
        } else if let split = parts[0].firstIndex(of: ":") {
            access = .login(
                user: String(parts[0][..<split]),
                password: String(parts[0][parts[0].index(after: split)...]))
        } else {
            access = .open
        }
    }

    var text: String {
        let login =
            switch access {
            case .isolated: ""
            case .open: "@"
            case .login(let user, let password): "\(user):\(password)@"
            }
        return login + (host.contains(":") ? "[\(host)]" : host) + ":\(port)"
    }

    /// The core takes IP addresses only, and its text form has no way to escape `:` and `@`.
    public var isValid: Bool {
        var address = in6_addr()
        let isAddress =
            inet_pton(AF_INET, host, &address) == 1 || inet_pton(AF_INET6, host, &address) == 1
        guard isAddress, (1...65_535).contains(port) else { return false }
        guard case .login(let user, let password) = access else { return true }
        return !user.isEmpty && !(user + password).contains { ":@".contains($0) }
    }
}
