// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Observation

public struct Conversation: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let messages: [Message]
    public let unread: Int

    public init(id: String, name: String, messages: [Message], unread: Int = 0) {
        self.id = id
        self.name = name
        self.messages = messages
        self.unread = unread
    }
}

public struct Message: Identifiable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let isOutgoing: Bool

    public init(id: String, text: String, isOutgoing: Bool) {
        self.id = id
        self.text = text
        self.isOutgoing = isOutgoing
    }
}

/// Root state of the shell. Decrypted content lives only here and only while the gate allows it.
@MainActor
@Observable
public final class ShellModel {
    public typealias Load = @Sendable () async -> [Conversation]
    public typealias Authenticate = @Sendable () async -> Bool

    public private(set) var conversations: [Conversation] = []
    public private(set) var gate: PrivacyGate
    public var selection: Conversation.ID?
    public let isCoreLinked: Bool

    private let load: Load
    private let authenticate: Authenticate
    private var contentGeneration = 0

    public init(
        isCoreLinked: Bool,
        requiresAuthentication: Bool,
        load: @escaping Load,
        authenticate: @escaping Authenticate
    ) {
        self.isCoreLinked = isCoreLinked
        gate = PrivacyGate(requiresAuthentication: requiresAuthentication)
        self.load = load
        self.authenticate = authenticate
    }

    public var selected: Conversation? {
        conversations.first { $0.id == selection }
    }

    /// Changes the lock only after a successful check, so a device that cannot authenticate never
    /// locks its owner out.
    @discardableResult
    public func setRequiresAuthentication(_ required: Bool) -> Task<Void, Never> {
        Task {
            if await authenticate() { send(.requirementChanged(required)) }
        }
    }

    /// Covers and purges before returning. The task finishes any prompt or load that follows.
    @discardableResult
    public func send(_ event: PrivacyGate.Event) -> Task<Void, Never>? {
        let effects = gate.reduce(event)
        if effects.contains(.purgePlaintext) {
            contentGeneration += 1
            conversations = []
        }
        if effects.contains(.authenticate) {
            return Task { await send(.authenticated(authenticate()))?.value }
        }
        if effects.contains(.load) {
            let generation = contentGeneration
            return Task {
                let loaded = await load()
                if generation == contentGeneration { conversations = loaded }
            }
        }
        return nil
    }
}
