// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

// Links, the address, and one-time invitations.

extension ShellModel {
    /// The one-time link made in the open sheet, until someone uses it.
    public var invitation: Conversation? {
        conversations.first { $0.id == content.invitationID }
    }

    public func createInvitation(incognito: Bool) async {
        await work("Could not create a link") { generation in
            let chat = try await self.current {
                try await self.backend.createInvitation(incognito: incognito)
            }
            self.upsert(chat)
            try self.requireSheet(generation)
            self.content.invitationID = chat.id
        }
    }

    /// Changes the name behind an unused one-time link.
    @discardableResult
    public func setIncognito(_ incognito: Bool, for chat: Conversation) -> Task<Void, Never>? {
        guard case .pending(let id) = chat.ref else { return nil }
        return act(on: chat, "Could not change the name") {
            let updated = try await self.current {
                try await self.backend.setIncognito(incognito, connection: id)
            }
            self.upsert(updated)
        }
    }

    /// Finds out what a pasted or scanned link leads to. Tells the other side nothing.
    public func lookUp(_ text: String) async {
        content.offer = nil
        await work("Could not open the link") { _ in
            guard let link = ConnectLink(text) else { throw ChatFailure.invalidLink }
            self.content.offer = try await self.currentSheet {
                try await self.backend.offer(for: link)
            }
        }
    }

    /// Opens the link from the search field, so one tap leads to the choice of a name.
    public func openQueriedLink() async {
        guard let link = queriedLink else { return }
        query = ""
        await openLink(link.value)
    }

    /// Shows where a link leads before anything is sent.
    public func openLink(_ link: String) async {
        sheet = .connect
        await lookUp(link)
    }

    /// The people in the connect sheet. A pasted link hides them.
    public func contacts(matching text: String) -> [Conversation] {
        ConnectLink(searching: text) == nil
            ? ChatList.contacts(conversations, matching: text) : []
    }

    public func discardOffer() { content.offer = nil }

    /// Connects and opens the chat. A failed start can leave a prepared chat to retry from.
    public func connect(incognito: Bool) async {
        guard let offer = content.offer else { return }
        let succeeded = await work("Could not connect") { generation in
            let chat = try await self.current {
                try await self.backend.connect(offer, incognito: incognito)
            }
            self.upsert(chat)
            try self.requireSheet(generation)
            self.sheet = nil
            self.select(chat.id)
        }
        if !succeeded { await refresh() }
    }

    // MARK: Address

    public func loadAddress() async {
        await perform("Could not read your address") {
            self.content.address = try await self.currentSheet { try await self.backend.address() }
        }
    }

    public func createAddress() async {
        await work("Could not create an address") { _ in
            self.content.address = try await self.currentSheet {
                try await self.backend.createAddress()
            }
        }
    }

    /// The old address stops working at once, even if the new one cannot be created. Closing the
    /// sheet in between does not leave the user without one.
    public func replaceAddress() async {
        await work("Could not replace the address") { generation in
            try await self.current { try await self.backend.deleteAddress() }
            if generation == self.sheetGeneration { self.content.address = nil }
            let address = try await self.current { try await self.backend.createAddress() }
            try self.requireSheet(generation)
            self.content.address = address
        }
    }

    public func deleteAddress() async {
        await work("Could not delete the address") { _ in
            try await self.currentSheet { try await self.backend.deleteAddress() }
            self.content.address = nil
        }
    }

    public func set(_ settings: AddressSettings) async {
        await work("Could not change the address") { _ in
            self.content.address = try await self.currentSheet {
                try await self.backend.set(settings)
            }
        }
    }

    public func rotateAddressKeys() async {
        await work("Could not change the keys") { _ in
            self.content.address = try await self.currentSheet {
                try await self.backend.rotateAddressKeys()
            }
        }
    }
}
