// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A STUN or TURN server in upstream's text form, `turns:user:password@host:port?transport=tcp`.
public struct IceServer: Equatable, Sendable, CustomStringConvertible, CustomReflectable {
    public enum Scheme: String, CaseIterable, Sendable {
        case stun
        case stuns
        case turn
        case turns
    }

    public enum Transport: String, CaseIterable, Sendable {
        case udp
        case tcp
    }

    public var scheme: Scheme
    public var host: String
    public var port: Int
    public var transport: Transport?
    public var username: String
    public var credential: String

    public init(
        scheme: Scheme = .turns, host: String = "", port: Int = 443, transport: Transport? = nil,
        username: String = "", credential: String = ""
    ) {
        self.scheme = scheme
        self.host = host
        self.port = port
        self.transport = transport
        self.username = username
        self.credential = credential
    }

    /// Upstream's own servers with the public login of its apps, `defaultIceServers` in
    /// `WebRTCClient.swift` at the pin.
    public static let presets = [
        IceServer(scheme: .stuns, host: "stun.simplex.im"),
        IceServer(
            scheme: .turns, host: "turn.simplex.im", transport: .tcp, username: "private2",
            credential: "Hxuq2QxUjnhj96Zq2r4HjqHRj"),
    ]

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let colon = text.firstIndex(of: ":"),
            let scheme = Scheme(rawValue: "\(text[..<colon])"),
            let url = URLComponents(
                string: "\(scheme.rawValue)://\(text[text.index(after: colon)...])"),
            let host = url.host, let port = url.port, url.path.isEmpty, url.fragment == nil
        else { return nil }
        let items = url.queryItems ?? []
        guard items.count <= 1, items.allSatisfy({ $0.name == "transport" }) else { return nil }
        let transport = items.first?.value.flatMap(Transport.init)
        guard items.isEmpty || transport != nil else { return nil }
        self.init(
            scheme: scheme, host: host.trimmingCharacters(in: ["[", "]"]), port: port,
            transport: transport, username: url.user ?? "", credential: url.password ?? "")
        guard isValid else { return nil }
    }

    /// Hides the address of this device from the other side.
    public var isRelay: Bool { scheme == .turn || scheme == .turns }

    /// A relay without a login is one that nobody runs.
    public var isValid: Bool {
        !host.isEmpty && !host.contains { $0.isWhitespace || "/?#@".contains($0) }
            && (1...65_535).contains(port)
            && (!isRelay || (!username.isEmpty && !credential.isEmpty))
    }

    /// What WebRTC takes. The login goes beside it.
    public var url: String {
        "\(scheme.rawValue):\(place)" + (transport.map { "?transport=\($0.rawValue)" } ?? "")
    }

    /// For lists, without the login.
    public var name: String { place }

    private var place: String { (host.contains(":") ? "[\(host)]" : host) + ":\(port)" }

    var text: String {
        guard isRelay else { return url }
        let login = [username, credential]
            .map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }
            .joined(separator: ":")
        return "\(scheme.rawValue):\(login)@" + url.dropFirst(scheme.rawValue.count + 1)
    }

    public var description: String { "IceServer(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The calls part of the core's `AppSettings`, for all profiles. It holds logins, so it stays in the
/// core's encrypted database.
public struct CallSettings: Equatable, Sendable {
    /// Every call goes through a relay, so the other side never sees the IP address.
    public var hidesAddress = true
    /// Calls look and ring like phone calls. iOS then knows about them.
    public var usesSystem = true
    /// Empty means the presets.
    public var ownServers: [IceServer] = []
    /// Saved by another app and not readable here. Those are never silently replaced by presets.
    public private(set) var hasUnreadableServers = false

    public init() {}

    init(settings: JSONValue) {
        hidesAddress = settings["webrtcPolicyRelay", default: hidesAddress]
        usesSystem = settings["iosCallKitEnabled", default: usesSystem]
        let saved = settings["webrtcICEServers"]?.array ?? []
        ownServers = saved.compactMap { $0.string.flatMap(IceServer.init) }
        hasUnreadableServers = ownServers.count != saved.count
    }

    /// Keeps servers this app cannot read until the user saves other ones.
    func apply(to settings: inout JSONValue) {
        settings["webrtcPolicyRelay"] = .bool(hidesAddress)
        settings["iosCallKitEnabled"] = .bool(usesSystem)
        guard !hasUnreadableServers else { return }
        settings["webrtcICEServers"] = .array(ownServers.map { .string($0.text) })
    }

    /// Replaces everything that was saved.
    public mutating func setServers(_ servers: [IceServer]) {
        ownServers = servers
        hasUnreadableServers = false
    }

    /// Without `old` this adds one, and without `new` it deletes one. Finds `old` by its value,
    /// because its place can have changed since it was shown.
    public mutating func replaceServer(_ old: IceServer?, with new: IceServer?) {
        var servers = ownServers
        let place = old.flatMap(servers.firstIndex)
        if let place { servers.remove(at: place) }
        if let new, !servers.contains(new) { servers.insert(new, at: place ?? servers.count) }
        setServers(servers)
    }

    public var servers: [IceServer] { ownServers.isEmpty ? IceServer.presets : ownServers }

    /// Why no call can connect with these.
    public var problem: String? {
        if hasUnreadableServers { return "A saved call server cannot be read. Save them again." }
        if hidesAddress, !servers.contains(where: \.isRelay) {
            return "Hiding your IP address needs a TURN server."
        }
        return nil
    }
}
