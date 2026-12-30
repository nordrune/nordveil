// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// A server address the user typed, reduced to one safe command argument. The core checks the rest.
public struct ServerAddress: Hashable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        /// Messages.
        case smp
        /// Files and media.
        case xftp
    }

    public let text: String
    public let kind: Kind
    public let hosts: [String]

    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = text.range(of: "://"),
            let kind = Kind(rawValue: String(text[..<scheme.lowerBound])),
            text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 }),
            let at = text.lastIndex(of: "@"), at > scheme.upperBound
        else { return nil }
        let hosts = text[text.index(after: at)...].split(separator: ",").map { host in
            host.hasPrefix("[")
                ? String(host.prefix { $0 != "]" }.dropFirst())
                : String(host.prefix { $0 != ":" })
        }
        guard !hosts.isEmpty, hosts.allSatisfy({ !$0.isEmpty }) else { return nil }
        self.text = text
        self.kind = kind
        self.hosts = hosts
    }

    /// What to show in a list. The rest of an address is a key.
    public var name: String { hosts[0] }
}

/// `UserServer`.
public struct ChatServer: Identifiable, Equatable, Sendable {
    var raw: JSONValue

    public var address: String { raw["server", default: ""] }
    public var id: String { address }
    public var name: String { ServerAddress(address)?.name ?? address }
    public var isPreset: Bool { raw["preset", default: false] }
    var isDeleted: Bool { raw["deleted", default: false] }
    var isSaved: Bool { raw["serverId"] != nil }

    public var isEnabled: Bool {
        get { raw["enabled", default: false] }
        set { raw["enabled"] = .bool(newValue) }
    }
}

/// `UserChatRelay`: a server that channels can use.
public struct ChatRelay: Identifiable, Equatable, Sendable {
    var raw: JSONValue

    public var address: String { raw["address", default: ""] }
    public var id: String { address }
    public var name: String { raw["relayProfile"]?["displayName"]?.string ?? host }
    public var host: String { URL(string: address)?.host() ?? address }
    public var isEnabled: Bool { raw["enabled", default: false] }
    var isDeleted: Bool { raw["deleted", default: false] }
    /// Nil until the core has saved it.
    var savedID: Int64? { raw["chatRelayId"]?.int.map(Int64.init) }
}

/// `ServerOperator`: a company that runs preset servers.
public struct ServerOperator: Identifiable, Equatable, Sendable {
    public enum Role: CaseIterable, Identifiable, Sendable {
        case receiveMessages
        case routeMessages
        case sendFiles
        case receiveFiles

        public var id: Self { self }

        var path: (record: String, field: String) {
            switch self {
            case .receiveMessages: ("smpRoles", "storage")
            case .routeMessages: ("smpRoles", "proxy")
            case .sendFiles: ("xftpRoles", "storage")
            case .receiveFiles: ("xftpRoles", "proxy")
            }
        }
    }

    var raw: JSONValue

    public var id: Int { raw["operatorId", default: 0] }
    public var name: String { raw["tradeName", default: ""] }
    public var domains: [String] { raw["serverDomains"]?.array?.compactMap(\.string) ?? [] }

    public var isEnabled: Bool {
        get { raw["enabled", default: false] }
        set { raw["enabled"] = .bool(newValue) }
    }

    public subscript(role: Role) -> Bool {
        get { raw[role.path.record]?[role.path.field]?.bool ?? false }
        set {
            var roles = raw[role.path.record] ?? .object([:])
            roles[role.path.field] = .bool(newValue)
            raw[role.path.record] = roles
        }
    }
}

/// The servers of one profile, in the core's groups: one for each operator, and one for the rest.
public struct ServerList: Equatable, Sendable {
    public struct Group: Identifiable, Equatable, Sendable {
        var raw: JSONValue

        public var `operator`: ServerOperator? { raw["operator"].map(ServerOperator.init) }
        /// Zero for servers without an operator. The core counts operators from one.
        public var id: Int { self.operator?.id ?? 0 }

        /// Without the ones marked for deletion.
        public func servers(_ kind: ServerAddress.Kind) -> [ChatServer] {
            all(kind).filter { !$0.isDeleted }
        }

        /// They stay in the record as they came, because the core takes a missing one as deleted.
        public var relays: [ChatRelay] {
            (raw["chatRelays"]?.array ?? []).map(ChatRelay.init).filter { !$0.isDeleted }
        }

        fileprivate func all(_ kind: ServerAddress.Kind) -> [ChatServer] {
            raw["\(kind.rawValue)Servers"]?.array?.map(ChatServer.init) ?? []
        }

        fileprivate mutating func replace(_ kind: ServerAddress.Kind, with servers: [ChatServer]) {
            raw["\(kind.rawValue)Servers"] = .array(servers.map(\.raw))
        }
    }

    public private(set) var groups: [Group]

    init(raw: [JSONValue]) { groups = raw.map(Group.init) }
    public init() { groups = [] }

    var raw: JSONValue { .array(groups.map(\.raw)) }

    public func contains(_ address: ServerAddress) -> Bool {
        groups.contains { $0.servers(address.kind).contains { $0.address == address.text } }
    }

    public mutating func setEnabled(_ isEnabled: Bool, _ server: ChatServer) {
        edit(server) { $0.isEnabled = isEnabled }
    }

    /// The core removes a saved server when it comes back marked. Preset servers can only be off.
    public mutating func remove(_ server: ChatServer) {
        guard !server.isPreset else { return }
        edit(server) { $0.raw["deleted"] = .bool(true) }
    }

    /// Puts a server where the core will list it: with the operator that owns its domain, if any.
    public mutating func add(_ address: ServerAddress) {
        guard !contains(address) else { return }
        let server = ChatServer(
            raw: .object([
                "server": .string(address.text), "preset": .bool(false), "enabled": .bool(true),
                "deleted": .bool(false), "roles": .object([:]),
            ]))
        let owner = groups.firstIndex { group in
            group.operator?.domains.contains { domain in
                address.hosts.contains { $0 == domain || $0.hasSuffix("." + domain) }
            } == true
        }
        if let index = owner ?? groups.firstIndex(where: { $0.operator == nil }) {
            groups[index].replace(address.kind, with: groups[index].all(address.kind) + [server])
        } else {
            var group = Group(
                raw: .object([
                    "smpServers": .array([]), "xftpServers": .array([]), "chatRelays": .array([]),
                ]))
            group.replace(address.kind, with: [server])
            groups.append(group)
        }
    }

    mutating func setOperators(_ operators: [ServerOperator]) {
        for index in groups.indices {
            if let updated = operators.first(where: { $0.id == groups[index].id }) {
                groups[index].raw["operator"] = updated.raw
            }
        }
    }

    private mutating func edit(_ server: ChatServer, _ change: (inout ChatServer) -> Void) {
        for index in groups.indices {
            for kind in ServerAddress.Kind.allCases {
                var servers = groups[index].all(kind)
                guard let position = servers.firstIndex(where: { $0.id == server.id }) else {
                    continue
                }
                change(&servers[position])
                // The core knows nothing of a server it never saved, so there is nothing to mark.
                if servers[position].isDeleted, !servers[position].isSaved {
                    servers.remove(at: position)
                }
                groups[index].replace(kind, with: servers)
            }
        }
    }
}

public enum ServerTest: Equatable, Sendable {
    case passed
    case failed(String)
}
