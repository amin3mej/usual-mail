import Foundation
import Testing

@testable import UsualMailKit

/// Send whose answer never comes, as when the network changes at that moment: the mail goes out once, with everything on
/// it, and the person hears how it stands (`ComposeModel+Sending`).
@MainActor
struct ComposeUnansweredTests {
    let send = "POST /v1/drafts/drf_1/send"
    let look = "GET /v1/drafts/drf_1"

    /// The sample's draft with a file on it, open in a composer.
    private func opened(_ time: HandClock = HandClock()) async throws -> (SampleServer, MailStore, ComposeModel) {
        let server = SampleServer()
        _ = server.changeDraft("drf_1", by: .person(deviceId: "dev_test")) {
            $0.files = [DraftFile(id: "dfl_9", filename: "offer.pdf", mimeType: "application/pdf", size: 10)]
        }
        let store = MailStore(client: server.client(), local: try await LocalStore.sample(), clock: { time.now })
        await store.refresh()
        await store.loadServerInfo()
        let model = await composer(.draft("drf_1"), store)
        #expect(model.files.count == 1)
        return (server, store, model)
    }

    @Test func oneThatWentAllTheSameIsFollowedAsSent() async throws {
        let time = HandClock()
        let (server, store, model) = try await opened(time)
        server.loseAnswer(send)
        #expect(await model.send())
        #expect(model.phase == .finished)
        #expect(server.answers(send) == 1 && server.draft("drf_1")?.state == .queued)
        // It can be taken back as long as ever.
        #expect(store.shownOutgoing?.state == .held(until: time.now.addingTimeInterval(10)))
        #expect(server.data.drafts.count == SampleData.bundled.drafts.count)
    }

    @Test func withNoAnswerAtAllItStaysAndSaysItMayBeOnItsWay() async throws {
        let (server, store, model) = try await opened()
        server.loseAnswer(send)
        server.loseAnswer(look)
        #expect(await !model.send())
        #expect(model.phase == .writing && model.problem == ComposeModel.maybeOnItsWay)
        #expect(store.shownOutgoing == nil)
        // Pressed again: the one that is on its way is it.
        #expect(await model.send())
        #expect(model.phase == .finished && store.shownOutgoing?.id == "drf_1")
        #expect(server.draft("drf_1")?.state == .queued)
        #expect(server.data.drafts.count == SampleData.bundled.drafts.count)
    }

    @Test func pressedAgainAfterItWentOutItIsntSentTwice() async throws {
        let (server, store, model) = try await opened()
        server.loseAnswer(send)
        server.loseAnswer(look)
        #expect(await !model.send())
        // Ten seconds later it has gone, and its draft with it.
        _ = server.letGo("drf_1")
        let before = server.data.drafts
        #expect(await model.send())
        #expect(model.phase == .finished)
        let shown = try #require(store.shownOutgoing)
        #expect(shown.id == "drf_1" && shown.state == .sent(note: nil) && shown.people == "Dana Whitfield")
        #expect(server.data.drafts == before && !server.draftRequests.contains("POST /v1/drafts"))
    }

    @Test func aRequestThatGotLostIsAskedOnceMore() async throws {
        let (server, store, model) = try await opened()
        server.failOnce(send, with: .raw("Bad gateway", status: 502))
        #expect(await model.send())
        #expect(server.draftRequests.filter { $0 == send }.count == 2)
        #expect(server.draft("drf_1")?.state == .queued && store.shownOutgoing?.id == "drf_1")
    }

    @Test func aServerThatKeepsFailingIsSaidSo() async throws {
        let (server, _, model) = try await opened()
        server.state.withLock {
            $0.failures[send] = Array(
                repeating: .error("internal", "The server had a problem", status: 500), count: 2)
        }
        #expect(await !model.send())
        #expect(model.phase == .writing && model.problem == "The server had a problem")
        #expect(server.draftRequests.filter { $0 == send }.count == 2)
        #expect(await model.send())
    }

    @Test func oneThatTookTooLongIsntAskedAboutAtOnce() async throws {
        let (server, _, model) = try await opened()
        server.loseAnswer(send, .timedOut)
        #expect(await !model.send())
        #expect(model.problem == ComposeModel.maybeOnItsWay && !server.draftRequests.contains(look))
    }

    @Test func offlineNothingWentOut() async throws {
        let (server, _, model) = try await opened()
        server.failOnce(send, with: .noConnection)
        #expect(await !model.send())
        #expect(model.problem == "Can't reach your server. This device is offline." && model.unansweredSend == nil)
        #expect(!server.draftRequests.contains(look))
    }

    @Test func theEventThatItWaitsClosesTheMatter() async throws {
        let (server, store, model) = try await opened()
        server.loseAnswer(send)
        server.loseAnswer(look)
        #expect(await !model.send())
        await store.receive(.draftChanged(try #require(server.draft("drf_1"))))
        #expect(model.phase == .gone(ComposeModel.onItsWay))
        #expect(store.shownOutgoing?.canBeTakenBack == true)
    }

    @Test func aRefreshAfterItWentOutDoesToo() async throws {
        let (server, store, model) = try await opened()
        server.loseAnswer(send)
        server.loseAnswer(look)
        #expect(await !model.send())
        _ = server.letGo("drf_1")
        await store.refresh()
        #expect(model.phase == .gone(ComposeModel.alreadySent))
        #expect(store.shownOutgoing?.state == .sent(note: nil))
    }

    @Test func whatIsWrittenAfterwardsIsAMailOfItsOwn() async throws {
        let time = HandClock()
        let (server, store, model) = try await opened(time)
        let went = model.body
        server.loseAnswer(send)
        server.loseAnswer(look)
        #expect(await !model.send())
        model.body = "One more thing."
        #expect(await model.save())
        let own = try #require(model.draftId)
        #expect(own != "drf_1" && server.draft(own)?.body == "One more thing.")
        #expect(server.draft("drf_1")?.body == went && server.draft("drf_1")?.state == .queued)
        #expect(model.note == ComposeModel.parted(.going, withoutFiles: true) && model.files.isEmpty)
        #expect(store.shownOutgoing?.id == "drf_1")
        // Send, pressed as it became one, isn't about it; a moment later it goes too.
        #expect(await !model.send() && model.problem == ComposeModel.notThisOne)
        time.advance(by: 5)
        #expect(await model.send())
        #expect(server.draft(own)?.state == .queued && server.draft("drf_1")?.state == .queued)
    }

    @Test func aPlannedOneThatWentThroughIsShownPlanned() async throws {
        let time = HandClock()
        let (server, store, model) = try await opened(time)
        let monday = time.now.addingTimeInterval(86_400)
        server.loseAnswer(send)
        #expect(await model.send(at: monday))
        #expect(store.shownOutgoing?.state == .planned(monday))
    }

    @Test(arguments: [
        (URLError.Code.networkConnectionLost, true), (.timedOut, true), (.badServerResponse, true),
        (.notConnectedToInternet, false), (.cannotConnectToHost, false), (.cannotFindHost, false),
        (.secureConnectionFailed, false),
    ]) func whetherARequestMayHaveArrived(_ code: URLError.Code, _ may: Bool) {
        #expect(APIError.unreachable("", cause: code).mayHaveArrived == may)
    }

    @Test func anAnswerSaysWhetherItDid() {
        #expect(APIError.server(code: .internal, message: "", status: 502).mayHaveArrived)
        #expect(APIError.unexpectedResponse(status: 200, detail: "").mayHaveArrived)
        #expect(APIError.unreachable("").mayHaveArrived)
        #expect(!APIError.server(code: .conflict, message: "", status: 409).mayHaveArrived)
        #expect(!APIError.sample.mayHaveArrived && !APIError.notPaired.mayHaveArrived)
    }
}
