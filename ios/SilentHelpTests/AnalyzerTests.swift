import XCTest
import SilentHelpCore
@testable import SilentHelp

final class FakeDeep: DeepChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    let answer: Int?
    init(_ answer: Int?) { self.answer = answer }
    var calls: Int { lock.withLock { _calls } }
    func level(text: String, history: [String]) async -> Int? {
        lock.withLock { _calls += 1 }
        return answer
    }
}

@MainActor
final class FakeNotifier: Notifying {
    struct Post: Equatable { let alert: Alert; let sender: String?; let itemID: UUID }
    var posts: [Post] = []
    func post(_ alert: Alert, sender: String?, itemID: UUID) {
        posts.append(Post(alert: alert, sender: sender, itemID: itemID))
    }
}

@MainActor
final class AnalyzerTests: XCTestCase {
    var base: URL!
    var store: AppStore!
    var notifier: FakeNotifier!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("analyzer-\(UUID().uuidString)")
        store = AppStore(baseDirectory: base)
        notifier = FakeNotifier()
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    func makeAnalyzer(_ deep: DeepChecking?) -> Analyzer {
        Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend, deep: deep, notifier: notifier)
    }

    // Review Focus 2
    func testEmptyTextNoAlert() async {
        let deep = FakeDeep(4)
        let a = makeAnalyzer(deep)
        let alert = await a.analyzeIncoming(text: "", sender: "Sam")
        XCTAssertEqual(alert, .none)
        XCTAssertTrue(notifier.posts.isEmpty)
        XCTAssertEqual(deep.calls, 0)
        XCTAssertTrue(store.pendingIncoming.isEmpty)
        XCTAssertTrue(store.events.isEmpty)
    }

    func testWhitespaceOnlyNoAlert() async {
        let deep = FakeDeep(4)
        let a = makeAnalyzer(deep)
        let alert = await a.analyzeIncoming(text: "  \n\t  ", sender: nil)
        XCTAssertEqual(alert, .none)
        XCTAssertTrue(notifier.posts.isEmpty)
        XCTAssertEqual(deep.calls, 0)
        XCTAssertTrue(store.pendingIncoming.isEmpty)
    }

    func testNilSenderUsesAFriend() async {
        let a = makeAnalyzer(nil)
        let alert = await a.analyzeIncoming(text: "i want to kms", sender: nil)
        XCTAssertEqual(alert, .urgent)
        XCTAssertEqual(notifier.posts.count, 1)
        XCTAssertNil(notifier.posts.first?.sender)
        XCTAssertEqual(NotificationCopy.make(.gentle, sender: nil, style: .gentle).body,
                       "A friend might be going through something. Want help with what to say?")
        XCTAssertEqual(NotificationCopy.make(.gentle, sender: "  ", style: .gentle).body,
                       "A friend might be going through something. Want help with what to say?")
        XCTAssertEqual(NotificationCopy.make(.checkIn, sender: nil, style: .gentle).body,
                       "A friend has joked about this a lot this week — might be worth checking in.")
        XCTAssertEqual(NotificationCopy.make(.gentle, sender: "Sam", style: .gentle).body,
                       "Sam might be going through something. Want help with what to say?")
    }

    func testUrgentCopyIgnoresStyle() {
        for style in [NotifyStyle.gentle, .direct] {
            let c = NotificationCopy.make(.urgent, sender: "Sam", style: style)
            XCTAssertEqual(c.title, "This sounds serious")
            XCTAssertEqual(c.body, "Tap for what to say and who to call.")
        }
        XCTAssertEqual(NotificationCopy.make(.gentle, sender: "Sam", style: .direct).title, "Check on Sam")
    }

    // Review Focus 1: refusal/failure (nil) falls back to the rules' level.
    func testRefusalUsesRulesLevel() async {
        let deep = FakeDeep(nil)
        let a = makeAnalyzer(deep)
        let serious = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        XCTAssertEqual(serious, .urgent)
        let joke = await a.analyzeIncoming(text: "kms this test 💀", sender: "Alex")
        XCTAssertEqual(joke, .none)
        XCTAssertEqual(notifier.posts.map(\.alert), [.urgent])
    }

    func testDeepNotCalledForLevel0() async {
        let deep = FakeDeep(4)
        let a = makeAnalyzer(deep)
        let alert = await a.analyzeIncoming(text: "whats the chem homework", sender: "Sam")
        XCTAssertEqual(alert, .none)
        XCTAssertEqual(deep.calls, 0)
    }

    func testDeepCanRaiseLevel() async {
        let deep = FakeDeep(4)
        let a = makeAnalyzer(deep)
        let alert = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        XCTAssertEqual(deep.calls, 1)
        XCTAssertEqual(alert, .urgent)
    }

    func testJokeAfterDisclosureStaysSerious() async {
        let a = makeAnalyzer(nil)
        _ = await a.analyzeIncoming(text: "nobody would care if i was gone", sender: "Sam")
        let alert = await a.analyzeIncoming(text: "lol jk", sender: "Sam")
        XCTAssertNotEqual(alert, .none)
    }

    func testMovieJokeNoNotification() async {
        let a = makeAnalyzer(nil)
        let alert = await a.analyzeIncoming(text: "i would kms then watch this movie", sender: "Sam")
        XCTAssertEqual(alert, .none)
        XCTAssertTrue(notifier.posts.isEmpty)
        XCTAssertTrue(store.pendingIncoming.isEmpty)
    }

    func testAlertCreatesItemMatchingNotification() async {
        let a = makeAnalyzer(nil)
        _ = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        let id = try! XCTUnwrap(notifier.posts.first?.itemID)
        let item = try! XCTUnwrap(store.pendingIncoming[id])
        XCTAssertEqual(item.text, "i want to kms")
        XCTAssertEqual(item.sender, "Sam")
        XCTAssertEqual(item.level, 4)
        XCTAssertEqual(store.events.count, 1)
        XCTAssertEqual(store.events.first?.source, .friend)
    }
}
