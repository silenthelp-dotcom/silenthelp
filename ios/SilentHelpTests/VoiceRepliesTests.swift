import XCTest
import SilentHelpCore
@testable import SilentHelp

private struct FixedReply: ReplyProviding {
    let answer: String?
    func reply(to messages: [ChatTurn]) async -> String? { answer }
}

@MainActor
final class VoiceRepliesTests: XCTestCase {
    var base: URL!
    var store: AppStore!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString)")
        store = AppStore(baseDirectory: base)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    func makeAnalyzer() -> Analyzer {
        Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend, deep: nil, notifier: FakeNotifier())
    }

    func testGuidedFallbackWhenNoProviders() async {
        let history = [ChatTurn(role: .user, text: "my day was fine")]
        let r = await VoiceReplies.get(messages: history, guide: .reflect, foundation: nil)
        XCTAssertEqual(r, Guide.reflect.prompts[0])
        let history2 = history + [ChatTurn(role: .bot, text: r), ChatTurn(role: .user, text: "it was ok")]
        let r2 = await VoiceReplies.get(messages: history2, guide: .reflect, foundation: nil)
        XCTAssertEqual(r2, Guide.reflect.prompts[1])
    }

    func testFoundationPreferredThenGuided() async {
        let h = [ChatTurn(role: .user, text: "hi")]
        let a = await VoiceReplies.get(messages: h, guide: .plan, foundation: FixedReply(answer: "F"))
        XCTAssertEqual(a, "F")
        let b = await VoiceReplies.get(messages: h, guide: .plan, foundation: FixedReply(answer: nil))
        XCTAssertEqual(b, Guide.plan.prompts[0])
        let c = await VoiceReplies.get(messages: h, guide: .plan, foundation: nil, urgent: true)
        XCTAssertEqual(c, VoiceChat.safeFallback)
    }

    func testQuickTagIsImmediate() {
        XCTAssertEqual(VoiceReplies.quickTag("i want to kms").alert, .urgent)
        XCTAssertTrue(VoiceReplies.quickTag("kms this test 💀").isJoke)
    }

    func testSeriousTurnTaggedUrgent() async {
        let t = await VoiceReplies.tag("i want to kms", analyzer: makeAnalyzer())
        XCTAssertEqual(t.alert, .urgent)
        XCTAssertFalse(t.isJoke)
    }

    func testJokeTurnTagged() async {
        let t = await VoiceReplies.tag("kms this test 💀", analyzer: makeAnalyzer())
        XCTAssertTrue(t.isJoke)
        XCTAssertNotEqual(t.alert, .urgent)
    }

    func testGuidesMatchSource() {
        XCTAssertEqual(Guide.allCases.map(\.title), ["Reflect on your day", "Prepare for your appointment", "Review an agreed goal"])
        XCTAssertTrue(Guide.allCases.allSatisfy { $0.prompts.count == 3 })
    }
}
