// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Members and bot commands in the text of the composer.

extension ShellModel {
    private var composerMentions: Mentions.Names {
        get {
            if editTarget != nil { return editMentions }
            return selection.flatMap { draftMentions[$0] } ?? [:]
        }
        set {
            if editTarget != nil {
                editMentions = newValue
            } else if let selection {
                draftMentions[selection] = newValue
                draftsChanged()
            }
        }
    }

    /// Reads who is in the open group. A failure stays quiet, because only the picker needs it.
    public func loadThreadMembers() async {
        guard case .group(let id)? = selected?.ref, selected?.canSend == true, !isReadingMembers
        else { return }
        let chat = selection
        let generation = contentGeneration
        isReadingMembers = true
        await perform(nil) {
            let members = try await self.current { try await self.backend.members(of: id) }
            if self.selection == chat { self.threadMembers = members }
        }
        guard generation == contentGeneration else { return }
        isReadingMembers = false
        if selection != chat { await loadThreadMembers() }
    }

    /// The name being typed after `@` in a group. Nil anywhere else, where the core takes none.
    public func mentionQuery(in text: String, selection: NSRange) -> MentionQuery? {
        guard case .group? = selected?.ref, text.contains("@") else { return nil }
        return Mentions.query(
            in: text, selection: selection, chosen: composerMentions,
            names: threadMembers.flatMap { [$0.name, $0.displayName] })
    }

    public func members(for query: MentionQuery) -> [GroupMember] {
        Mentions.members(
            threadMembers, matching: query.text, except: selected?.group?.memberID)
    }

    /// The members the text names already.
    public func mentioned(in text: String) -> Set<GroupMember.ID> {
        Set(Mentions.used(composerMentions, in: text).values)
    }

    /// Nil when the text names as many as the core takes.
    public func mention(
        _ member: GroupMember, for query: MentionQuery, in text: String
    ) -> TextEdit? {
        let used = mentioned(in: text)
        guard used.count < Mentions.limit || used.contains(member.id) else { return nil }
        let result = Mentions.insert(member, for: query, in: text, chosen: composerMentions)
        composerMentions = result.chosen
        return result.edit
    }

    /// Puts the command of a bot into the composer, where the user can still change it. It takes the
    /// place of another command, and goes after any other text.
    public func fill(_ command: String) {
        guard let chat = selected, chat.canSend, editTarget == nil, recording == nil else { return }
        endSearch()
        let text = (drafts[chat.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let isCommand = text.hasPrefix("/") && !text.contains(where: \.isWhitespace)
        drafts[chat.id] = text.isEmpty || isCommand ? command : "\(text) \(command)"
        draftResets += 1
        wantsReplyFocus = true
    }
}
