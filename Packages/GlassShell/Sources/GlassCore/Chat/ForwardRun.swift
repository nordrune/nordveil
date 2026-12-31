// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The same messages on their way to several chats, one chat after the other. A chat that has them
/// is never asked again, so another try cannot send them twice.
public struct ForwardRun: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case waiting
        case sending
        /// How many of the messages the core took.
        case sent(Int)
        case failed(String)
    }

    struct Stop: Equatable, Sendable {
        let ref: ConversationRef
        let asGroup: Bool
        var state = State.waiting
        var id: Conversation.ID { ref.id }
    }

    let messages: [Message.ID]
    private(set) var stops: [Stop] = []

    init(_ messages: [Message.ID]) { self.messages = messages }

    /// Each chat once, in the order they were chosen. Returns the ones that have to be sent to now.
    mutating func add(_ targets: [Conversation]) -> [Conversation.ID] {
        var added: [Conversation.ID] = []
        for target in targets where !added.contains(target.id) {
            if let index = stops.firstIndex(where: { $0.id == target.id }) {
                guard case .failed = stops[index].state else { continue }
                stops[index].state = .waiting
            } else {
                stops.append(Stop(ref: target.ref, asGroup: target.sendsAsGroup))
            }
            added.append(target.id)
        }
        return added
    }

    mutating func set(_ state: State, for id: Conversation.ID) {
        guard let index = stops.firstIndex(where: { $0.id == id }) else { return }
        stops[index].state = state
    }

    public func state(of id: Conversation.ID) -> State? { stops.first { $0.id == id }?.state }

    public var failed: [Conversation.ID] {
        stops.filter { if case .failed = $0.state { true } else { false } }.map(\.id)
    }

    /// Nil when every one of `ids` got everything. The same problem is told once for all its chats.
    func report(on ids: [Conversation.ID], name: (Conversation.ID) -> String?) -> ShellAlert? {
        var problems: [(text: String, chats: [String])] = []
        var failures = 0
        for id in ids {
            let text: String
            switch state(of: id) {
            case .sent(let count) where count < messages.count:
                text = "\(count) of \(messages.count) messages were sent."
            case .failed(let reason):
                text = reason
                failures += 1
            default: continue
            }
            let chat = name(id) ?? "A chat"
            if let index = problems.firstIndex(where: { $0.text == text }) {
                problems[index].chats.append(chat)
            } else {
                problems.append((text, [chat]))
            }
        }
        guard !problems.isEmpty else { return nil }
        let title =
            failures == 0
            ? "Not everything was forwarded"
            : failures < ids.count ? "Not forwarded to everyone" : Self.failure(messages.count)
        let lines = problems.map { problem in
            ids.count == 1 ? problem.text : "\(problem.chats.formatted()): \(problem.text)"
        }
        return ShellAlert(title: title, message: lines.joined(separator: "\n"))
    }

    static func failure(_ count: Int) -> String {
        count == 1 ? "Message not forwarded" : "Messages not forwarded"
    }
}
