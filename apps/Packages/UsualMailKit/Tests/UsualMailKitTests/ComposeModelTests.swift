import Foundation
import Testing

@testable import UsualMailKit

struct AddressListTests {
    @Test func readsWhatAPersonTypes() {
        let parsed = Address.parseList(
            #"Dana Whitfield <Dana@Lumen.example>, marek@northwind.example; "Olsen, Marek" <marek@olsen.example>,,"#)
        #expect(
            parsed.addresses == [
                Address(name: "Dana Whitfield", email: "dana@lumen.example"),
                Address(email: "marek@northwind.example"),
                Address(name: "Olsen, Marek", email: "marek@olsen.example"),
            ])
        #expect(parsed.invalid.isEmpty)
        #expect(Address.parseList("   ").addresses.isEmpty)
    }

    @Test func entriesThatArentAddressesComeBackAsTyped() {
        let parsed = Address.parseList("dana, a@b, x@y.example, <nope>, two words@x.example")
        #expect(parsed.addresses == [Address(email: "x@y.example")])
        #expect(parsed.invalid == ["dana", "a@b", "<nope>", "two words@x.example"])
    }

    @Test func aPastedListMayHaveOneAddressALine() {
        let parsed = Address.parseList("dana@lumen.example\nPriya Shah <priya@lumen.example>\r\n\nx@y.example\n")
        #expect(parsed.addresses.map(\.email) == ["dana@lumen.example", "priya@lumen.example", "x@y.example"])
        #expect(parsed.addresses[1].name == "Priya Shah" && parsed.invalid.isEmpty)
    }

    @Test func formattingRoundTrips() {
        let list = [
            Address(name: "Dana Whitfield", email: "dana@lumen.example"), Address(email: "a@b.example"),
            Address(name: "Olsen, Marek", email: "marek@olsen.example"),
        ]
        let text = Address.format(list)
        #expect(text == #"Dana Whitfield <dana@lumen.example>, a@b.example, "Olsen, Marek" <marek@olsen.example>"#)
        #expect(Address.parseList(text).addresses == list)
    }
}

struct ReplyDraftTests {
    let sample = SampleData.bundled

    private func inbox(_ id: String) throws -> Inbox { try #require(sample.inboxes.first { $0.id == id }) }
    private func message(_ id: String) throws -> Message { try #require(sample.messages.first { $0.id == id }) }

    @Test func aReplyAnswersTheNewestMessageFromSomeoneElse() throws {
        let detail = try #require(sample.detail(threadId: "thr_7"))  // Lotte answered the inbox's question
        let answered = try #require(detail.answered)
        #expect(answered.id == "msg_7b")
        let reply = DraftInput.reply(to: answered, in: try inbox("inb_harbor"))
        #expect(reply.inboxId == "inb_harbor" && reply.threadId == "thr_7")
        #expect(reply.inReplyToMessageId == "msg_7b" && reply.from == "founder@harborpine.example")
        #expect(reply.to.map(\.email) == ["lotte@brandtphoto.example"])
        #expect(reply.subject == "Re: Photos from the harbour shoot")
        #expect(reply.id == nil && reply.body.isEmpty && reply.quote == true && reply.forwardOf == nil)
    }

    @Test func whenTheInboxWroteLastWithNoAnswerItFollowsUp() throws {
        var detail = try #require(sample.detail(threadId: "thr_9"))
        detail.messages.removeFirst()  // only the inbox's own message is left
        let reply = DraftInput.reply(to: try #require(detail.answered), in: try inbox("inb_harbor"))
        #expect(reply.to.map(\.email) == ["office@quayproperties.example"])
        #expect(reply.inReplyToMessageId == "msg_9b")
        #expect(reply.subject == "Re: Lease renewal")  // not "Re: Re:"
    }

    @Test func aReplyGoesWhereItsSenderAsksAndLeavesFromWhereTheMailCame() throws {
        var mail = try message("msg_1b")
        mail.replyTo = [Address(name: "Lumen contracts", email: "contracts@lumen.example")]
        mail.to = [Address(email: "someone@lumen.example"), Address(email: "Billing@Northwind.example")]
        let reply = DraftInput.reply(to: mail, in: try inbox("inb_northwind"))
        #expect(reply.to.map(\.email) == ["contracts@lumen.example"])
        #expect(reply.from == "billing@northwind.example")  // the company's other address, which the mail came to
    }

    @Test func replyAllCopiesEveryoneElseButTheInboxItself() throws {
        let inbox = try inbox("inb_northwind")
        var mail = try message("msg_1b")
        let dana = Address(name: "Dana Whitfield", email: "dana@lumen.example")
        let priya = Address(name: "Priya Shah", email: "priya@lumen.example")
        let marek = Address(name: "Marek Olsen", email: "marek@northwind.example")
        #expect(!mail.hasOthers(in: inbox))
        mail.to = [Address(name: "Northwind Studio", email: "Hello@Northwind.example"), priya]
        mail.cc = [marek, priya, Address(email: "billing@northwind.example")]
        #expect(mail.hasOthers(in: inbox))
        let all = DraftInput.reply(to: mail, in: inbox, all: true)
        #expect(all.to == [dana])
        #expect(all.cc == [priya, marek])  // each once; neither of the inbox's two addresses
        #expect(all.inboxId == "inb_northwind" && all.threadId == "thr_1" && all.inReplyToMessageId == "msg_1b")
        #expect(DraftInput.reply(to: mail, in: inbox).cc == [])
    }

    @Test func replyAllToTheInboxsOwnMailGoesToItsPeople() throws {
        var mail = try message("msg_9b")
        mail.cc = [Address(email: "lawyer@quayproperties.example")]
        let all = DraftInput.reply(to: mail, in: try inbox("inb_harbor"), all: true)
        #expect(all.to.map(\.email) == ["office@quayproperties.example"])
        #expect(all.cc?.map(\.email) == ["lawyer@quayproperties.example"])
    }

    @Test func mailToOneselfGoesBackToOneself() throws {
        var mail = try message("msg_1a")
        mail.to = [Address(email: "billing@northwind.example")]
        let reply = DraftInput.reply(to: mail, in: try inbox("inb_northwind"), all: true)
        #expect(reply.to.map(\.email) == ["hello@northwind.example"])
    }

    @Test func aForwardPassesOneMailOnToNobodyYet() throws {
        let forward = DraftInput.forward(try message("msg_7b"), from: try inbox("inb_harbor"))
        #expect(forward.forwardOf == "msg_7b" && forward.threadId == nil && forward.inReplyToMessageId == nil)
        #expect(forward.to.isEmpty && forward.subject == "Fwd: Re: Photos from the harbour shoot")
        #expect(forward.inboxId == "inb_harbor" && forward.from == "founder@harborpine.example")
        var again = try message("msg_7b")
        again.subject = "FW: Photos"
        #expect(DraftInput.forward(again, from: nil).subject == "FW: Photos")
    }

    @Test func editingADraftKeepsWhatItIs() throws {
        let input = DraftInput(editing: sample.drafts[0])
        #expect(input.id == "drf_1" && input.inReplyToMessageId == "msg_1b" && input.body == sample.drafts[0].body)
        #expect(input.from == "hello@northwind.example")
        let failed = DraftInput(editing: try #require(sample.drafts.first { $0.id == "drf_4" }))
        #expect(failed.from == "orders@harborpine.example" && failed.forwardOf == nil)
    }

    @Test func whomItGoesToInAFewWords() {
        let dana = Address(name: "Dana Whitfield", email: "dana@lumen.example")
        let priya = Address(email: "priya@lumen.example")
        #expect([dana].inWords == "Dana Whitfield")
        #expect([dana, priya].inWords == "Dana Whitfield and priya@lumen.example")
        #expect([dana, priya, priya, dana].inWords == "Dana Whitfield and 3 others")
        #expect([Address]().inWords.isEmpty)
    }
}

@MainActor
struct AttachmentFileTests {
    @Test func anAttachmentIsFetchedIntoAFileNamedAfterIt() async throws {
        let server = SampleServer()
        let store = try await makeStore(server)
        let message = try #require(SampleData.bundled.messages.first { $0.id == "msg_6a" })
        let url = try #require(await store.file(for: message.attachments[0], in: message))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(url.lastPathComponent == "Invoice-2026-118.pdf")
        #expect(url.path.hasPrefix(MailStore.attachmentFolder.path))
        #expect(try String(contentsOf: url, encoding: .utf8) == "bytes of Invoice-2026-118.pdf")
        #expect(server.requests.last?.pathAndQuery == "/v1/messages/msg_6a/attachments/att_6")
    }

    @Test func fileNamesStayInsideTheirFolder() {
        #expect(MailStore.safeName("../../etc/passwd", fallback: "x") == "_.._etc_passwd")
        #expect(MailStore.safeName("...", fallback: "attachment") == "attachment")
        #expect(MailStore.safeName("a:b\\c.pdf", fallback: "x") == "a_b_c.pdf")
    }
}
