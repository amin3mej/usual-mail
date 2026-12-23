import Foundation
import Testing

@testable import UsualMailKit

/// Changing how an inbox sends from Settings: what the form starts with, that only a change is sent, and what it
/// refuses.
@MainActor
struct SendingFormTests {
    private func loadedStore(_ server: SampleServer) async throws -> MailStore {
        let store = try await makeStore(server)
        await store.loadFromDisk()
        return store
    }

    private func form(_ store: MailStore, _ inboxId: String) throws -> SendingForm {
        SendingForm(inbox: try #require(store.lists.inbox(id: inboxId)))
    }

    /// An IMAP inbox with one added address.
    private func imap(in store: MailStore) throws -> Inbox {
        var inbox = try #require(store.lists.inbox(id: "inb_harbor"))
        inbox.provider = .imap
        inbox.sending = InboxSending(
            addresses: [
                SendAddress(email: inbox.address, name: "Harbor", source: .inbox),
                SendAddress(email: "orders@harbor.example", name: "Harbor Orders", source: .person),
            ], signature: "Harbor Goods")
        return inbox
    }

    @Test func itStartsWithWhatTheInboxHasAndSendsNothingUnchanged() async throws {
        let server = SampleServer()
        let store = try await loadedStore(server)
        let inbox = try #require(store.lists.inbox(id: "inb_northwind"))
        let form = SendingForm(inbox: inbox)
        #expect(form.name == inbox.sending?.name ?? "")
        #expect(form.signature == inbox.sending?.signature)
        let asked = server.requests.count
        #expect(await form.save(in: store))
        #expect(server.requests.count == asked)
    }

    @Test func onlyWhatChangedIsSentAndTheInboxTakesIt() async throws {
        let server = SampleServer()
        let store = try await loadedStore(server)
        let form = try form(store, "inb_northwind")
        form.signature = "Mira Castellan\nNorthwind Studio\n\n"
        #expect(await form.save(in: store))
        #expect(
            server.requests.last?.jsonBody
                == json(#"{"sending":{"signature":"Mira Castellan\nNorthwind Studio"}}"#))
        #expect(store.lists.inbox(id: "inb_northwind")?.sending?.signature == "Mira Castellan\nNorthwind Studio")
    }

    @Test func anEmptiedNameGoesBackToTheMailboxs() async throws {
        let server = SampleServer()
        let store = try await loadedStore(server)
        let first = try form(store, "inb_personal")
        first.name = "  Mira  "
        #expect(await first.save(in: store))
        #expect(server.requests.last?.jsonBody == json(#"{"sending":{"name":"Mira"}}"#))
        let again = try form(store, "inb_personal")
        #expect(again.name == "Mira" && again.mailboxName == nil)
        again.name = " "
        #expect(await again.save(in: store))
        #expect(server.requests.last?.jsonBody == json(#"{"sending":{"name":null}}"#))
    }

    @Test func gmailsOtherAddressesAreShownNotTyped() async throws {
        let store = try await loadedStore(SampleServer())
        var inbox = try #require(store.lists.inbox(id: "inb_northwind"))
        inbox.provider = .gmail
        inbox.sending = InboxSending(addresses: [
            SendAddress(email: inbox.address, name: "Northwind"),
            SendAddress(email: "press@northwind.example", name: "Press", source: .mailbox),
        ])
        let form = SendingForm(inbox: inbox)
        #expect(!form.addsAliases && !form.mayAddAlias && form.aliases.isEmpty)
        #expect(form.mailboxAddresses.map(\.email) == ["press@northwind.example"])
        #expect(form.mailboxName == "Northwind")
        form.addAlias()
        #expect(form.aliases.isEmpty)
    }

    @Test func onImapThePersonAddsAndRemovesAddresses() async throws {
        let server = SampleServer()
        let store = try await loadedStore(server)
        let form = SendingForm(inbox: try imap(in: store))
        #expect(form.aliases.map(\.email) == ["orders@harbor.example"])
        form.addAlias()
        // A row left empty is nothing to save.
        let asked = server.requests.count
        #expect(await form.save(in: store))
        #expect(server.requests.count == asked)

        form.aliases[1].email = "Help <HELP@harbor.example>"
        #expect(await form.save(in: store))
        #expect(
            server.requests.last?.jsonBody
                == json(
                    #"{"sending":{"aliases":[{"name":"Harbor Orders","email":"orders@harbor.example"},{"name":"Help","email":"help@harbor.example"}]}}"#
                ))
        form.removeAlias(form.aliases[0].id)
        #expect(await form.save(in: store))
        #expect(
            server.requests.last?.jsonBody
                == json(#"{"sending":{"aliases":[{"name":"Help","email":"help@harbor.example"}]}}"#))
    }

    @Test func whatIsNoAddressIsSaidBeforeTheServerIsAsked() async throws {
        let server = SampleServer()
        let store = try await loadedStore(server)
        let form = SendingForm(inbox: try imap(in: store))
        let asked = server.requests.count
        form.addAlias()
        form.aliases[1].email = "help at harbor"
        #expect(await form.save(in: store) == false)
        #expect(form.refusal == "“help at harbor” isn't a mail address.")
        form.aliases[1] = .init(name: "Help")
        #expect(await form.save(in: store) == false)
        #expect(form.refusal == "Type the address that goes with “Help”.")
        form.removeAlias(form.aliases[1].id)
        form.signature = String(repeating: "a", count: 2_001)
        #expect(await form.save(in: store) == false)
        #expect(form.refusal?.contains("at most") == true)
        #expect(server.requests.count == asked)
    }

    @Test func aRefusalOfTheServersIsSaidInTheForm() async throws {
        let server = SampleServer()
        server.failOnce(
            "PATCH /v1/inboxes/inb_northwind", with: .error("invalid", "That name is too long.", status: 400))
        let store = try await loadedStore(server)
        let form = try form(store, "inb_northwind")
        form.name = "Another name"
        #expect(await form.save(in: store) == false)
        #expect(form.refusal == "That name is too long." && !form.isSaving)
        #expect(store.problem == nil)
        #expect(await form.save(in: store))
        #expect(form.refusal == nil)
    }
}
