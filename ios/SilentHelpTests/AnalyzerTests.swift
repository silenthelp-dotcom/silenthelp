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

/// Ignores the request for `delay` (cooperatively cancellable), then answers.
final class SlowDeep: DeepChecking {
    let delay: Duration
    let answer: Int?
    init(_ delay: Duration, answer: Int?) { self.delay = delay; self.answer = answer }
    func level(text: String, history: [String]) async -> Int? {
        try? await Task.sleep(for: delay)
        return answer
    }
}

@MainActor
final class FakeNotifier: Notifying {
    struct Post: Equatable { let alert: Alert; let sender: String?; let itemID: UUID }
    var posts: [Post] = []
    /// Simulates UNUserNotificationCenter.add taking time; the post only lands after it.
    var addDelay: Duration?
    func post(_ alert: Alert, sender: String?, itemID: UUID) async {
        if let addDelay { try? await Task.sleep(for: addDelay) }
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

    func testDuplicateFromBothAutomationsIsAnalyzedOnce() async {
        final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_000_000) }
        let clock = Clock()
        let a = Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend, deep: nil,
                         notifier: notifier, duplicateWindow: 15, now: { clock.t })
        let first = await a.analyzeIncoming(text: "i want to kms", sender: "Jordan")
        let dup = await a.analyzeIncoming(text: "i want to kms", sender: "Jordan")
        XCTAssertEqual(first, .urgent)
        XCTAssertEqual(dup, .none)
        XCTAssertEqual(notifier.posts.count, 1)
        // A different message from the same friend is still analyzed.
        let other = await a.analyzeIncoming(text: "nobody would care if i was gone", sender: "Jordan")
        XCTAssertNotEqual(other, .none)
        // After the window, the same text counts again.
        clock.t += 16
        let later = await a.analyzeIncoming(text: "i want to kms", sender: "Jordan")
        XCTAssertEqual(later, .urgent)
    }

    func testDeepCheckSkippedWhenRulesAreAlreadyUrgent() async {
        let deep = FakeDeep(0)
        let r = await makeAnalyzer(deep).analyzeSelf(text: "i want to kms", source: .voice)
        XCTAssertEqual(r.2, .urgent)
        XCTAssertEqual(deep.calls, 0)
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

    // T9
    func testInterruptionLevel() {
        XCTAssertEqual(Notifier.interruptionLevel(for: .urgent), Notifier.timeSensitiveEnabled ? .timeSensitive : .active)
        for a in [Alert.gentle, .checkIn, .none] { XCTAssertEqual(Notifier.interruptionLevel(for: a), .active) }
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

    // I1: a hung deep check must not hold the intent; the rules' level stands.
    func testDeepCheckTimesOutToRulesLevel() async {
        let a = Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend,
                         deep: SlowDeep(.seconds(30), answer: 4), notifier: notifier, deepTimeout: .milliseconds(200))
        let start = ContinuousClock.now
        let alert = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(5))
        XCTAssertEqual(alert, Decision.alert(level: Detector.scan("i am so stressed").level, tier3: false, isJoke: false))
        XCTAssertNotEqual(alert, .urgent, "the slow model's 4 was not used")
    }

    func testDeepCheckWithinTimeoutIsUsed() async {
        let a = Analyzer(store: store, history: store.senderHistory, trend: store.jokeTrend,
                         deep: SlowDeep(.milliseconds(10), answer: 4), notifier: notifier, deepTimeout: .seconds(4))
        let alert = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        XCTAssertEqual(alert, .urgent)
    }

    // I2: only concerning or joking friend messages are logged, without the friend's name.
    func testNeutralFriendMessageNotLogged() async {
        let a = makeAnalyzer(nil)
        _ = await a.analyzeIncoming(text: "whats the chem homework", sender: "Sam")
        XCTAssertTrue(store.events.isEmpty)
        _ = await a.analyzeIncoming(text: "kms this test 💀", sender: "Sam")
        XCTAssertEqual(store.events.count, 1, "a joke is logged (joke trend / battery)")
        XCTAssertTrue(store.events[0].isJoke)
    }

    func testFriendEventHasNoName() async {
        let a = makeAnalyzer(nil)
        _ = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        XCTAssertEqual(store.events.count, 1)
        XCTAssertNil(store.events[0].subject)
        XCTAssertEqual(store.events[0].source, .friend)
    }

    // I3: the notification request is awaited before analyzeIncoming (and the intent) returns.
    func testNotificationAwaitedBeforeReturn() async {
        notifier.addDelay = .milliseconds(150)
        let a = makeAnalyzer(nil)
        _ = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        XCTAssertEqual(notifier.posts.map(\.alert), [.urgent])
    }

    // M8: Delete everything while a message is being checked: the check writes nothing.
    func testWipeDuringCheckWritesNothing() async {
        final class WipingDeep: DeepChecking {
            let store: AppStore
            init(_ s: AppStore) { store = s }
            func level(text: String, history: [String]) async -> Int? {
                await MainActor.run { store.wipeEverything() }
                return 3
            }
        }
        let a = makeAnalyzer(WipingDeep(store))
        let alert = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        XCTAssertEqual(alert, .none)
        XCTAssertTrue(store.pendingIncoming.isEmpty)
        XCTAssertTrue(store.events.isEmpty)
        XCTAssertTrue(store.senderHistory.recent("Sam").isEmpty)
        XCTAssertTrue(notifier.posts.isEmpty)
        let selfResult = await a.analyzeSelf(text: "i am so stressed", source: .checkText)
        XCTAssertGreaterThanOrEqual(selfResult.1, 1, "the result is still returned to the screen")
        XCTAssertTrue(store.events.isEmpty)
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

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ d: Date) { _now = d }
    var now: Date { get { lock.withLock { _now } } set { lock.withLock { _now = newValue } } }
}

@MainActor
final class AnalyzerFollowUpTests: XCTestCase {
    var base: URL!
    var store: AppStore!
    var notifier: FakeNotifier!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("analyzer2-\(UUID().uuidString)")
        store = AppStore(baseDirectory: base)
        notifier = FakeNotifier()
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    func makeAnalyzer(_ deep: DeepChecking?, trend: JokeTrend? = nil) -> Analyzer {
        Analyzer(store: store, history: store.senderHistory, trend: trend ?? store.jokeTrend, deep: deep, notifier: notifier)
    }

    func testAnonymousSendersDoNotSuppressEachOther() async {
        let a = makeAnalyzer(nil)
        let first = await a.analyzeIncoming(text: "i want to kms", sender: nil)
        let second = await a.analyzeIncoming(text: "i want to kms", sender: "  ")
        XCTAssertEqual([first, second], [.urgent, .urgent])
        XCTAssertEqual(notifier.posts.count, 2)
        XCTAssertEqual(store.pendingIncoming.count, 2, "anonymous messages always get their own item")
        XCTAssertNotEqual(notifier.posts[0].itemID, notifier.posts[1].itemID)
    }

    func testOnePendingItemPerSender() async {
        let a = makeAnalyzer(nil)
        _ = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        _ = await a.analyzeIncoming(text: "i want to kms", sender: "Alex")
        _ = await a.analyzeIncoming(text: "i want to die tonight", sender: "Sam")
        let sam = store.pendingIncoming.values.filter { $0.sender == "Sam" }
        XCTAssertEqual(sam.count, 1)
        XCTAssertEqual(sam.first?.text, "i want to die tonight")
        XCTAssertFalse(store.pendingIncoming.values.contains { $0.text == "i want to kms" && $0.sender == "Sam" },
                       "previous text is purged")
        XCTAssertEqual(store.pendingIncoming.values.filter { $0.sender == "Alex" }.count, 1)
        XCTAssertEqual(store.pendingIncoming.count, 2)
        // Every notification posted for Sam opens the live item.
        for p in notifier.posts where p.sender == "Sam" {
            XCTAssertNotNil(store.pendingIncoming[p.itemID])
        }
    }

    /// C2: a milder follow-up must not replace an unopened urgent item or its notification.
    func testUrgentThenGentleKeepsUrgentItem() async throws {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        store = AppStore(baseDirectory: base.appendingPathComponent("c2a"), now: { clock.now })
        let a = makeAnalyzer(nil)
        let u = await a.analyzeIncoming(text: "im going to kill myself tonight", sender: "Sam")
        XCTAssertEqual(u, .urgent)
        clock.now = clock.now.addingTimeInterval(120)  // past the 90 s cooldown
        let g = await a.analyzeIncoming(text: "thanks for listening", sender: "Sam")
        XCTAssertEqual(g, .gentle, "precondition: the follow-up alone is gentle")
        let sam = store.pendingIncoming.values.filter { $0.sender == "Sam" }
        XCTAssertEqual(sam.count, 1)
        let item = try XCTUnwrap(sam.first)
        XCTAssertEqual(item.text, "im going to kill myself tonight", "the most severe text is kept")
        XCTAssertEqual(item.level, 4)
        XCTAssertEqual(Decision.alert(level: item.level, tier3: item.result.tier3, isJoke: item.result.isJoke), .urgent)
        XCTAssertTrue(UrgentPopup.shouldShow(item), "urgent popup still shows")
        // The urgent banner's identifier (the item id) is never re-posted with a milder alert.
        XCTAssertEqual(notifier.posts.map(\.alert), [.urgent])
        XCTAssertFalse(notifier.posts.contains { $0.itemID == item.id && $0.alert != .urgent })
    }

    func testGentleThenUrgentUpgrades() async throws {
        let a = makeAnalyzer(FakeDeep(2))
        let g = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        let u = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        XCTAssertEqual([g, u], [.gentle, .urgent])
        let sam = store.pendingIncoming.values.filter { $0.sender == "Sam" }
        XCTAssertEqual(sam.count, 1)
        let item = try XCTUnwrap(sam.first)
        XCTAssertEqual(item.text, "i want to kms")
        XCTAssertEqual(item.level, 4)
        XCTAssertTrue(UrgentPopup.shouldShow(item))
        XCTAssertEqual(notifier.posts.map(\.alert), [.gentle, .urgent])
        XCTAssertEqual(notifier.posts[0].itemID, notifier.posts[1].itemID, "same id: urgent replaces the gentle banner")
    }

    func testMergeKeepsTier3() {
        func r(_ tier3: Bool, _ level: Int) -> ScanResult {
            ScanResult(level: level, tier3: tier3, matched: true, categories: [], hits: [], isJoke: false, realRiskSignal: false)
        }
        let id = UUID()
        let old = IncomingItem(id: id, sender: "Sam", text: "a", result: r(true, 3), level: 3, created: Date(timeIntervalSince1970: 1))
        let new = IncomingItem(id: UUID(), sender: "Sam", text: "b", result: r(false, 3), level: 3, created: Date(timeIntervalSince1970: 2))
        let m = IncomingItem.merge(old: old, new: new)
        XCTAssertEqual(m.id, id)
        XCTAssertTrue(m.result.tier3)
        XCTAssertEqual(m.text, "a", "the urgent (tier-3) message's text is kept")
        XCTAssertFalse(m.dismissed)
    }

    func testModelZeroOnJokeStillRecordsTrend() async {
        let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
        let trend = JokeTrend(store: base.appendingPathComponent("jokes-test.json"), now: { clock.now })
        let deep = FakeDeep(0)
        let a = makeAnalyzer(deep, trend: trend)
        XCTAssertTrue(Detector.scan("kms this test 💀").isJoke)
        for day in 0..<5 {
            clock.now = Date(timeIntervalSince1970: 1_800_000_000 + Double(day) * 86400)
            _ = await a.analyzeIncoming(text: "kms this test 💀", sender: "Sam")
        }
        XCTAssertGreaterThan(deep.calls, 0, "deep check consulted and answered 0")
        XCTAssertTrue(store.events.allSatisfy { $0.level == 0 })
        // 5 joke days were recorded even though the model said 0 → check-in now due.
        XCTAssertEqual(notifier.posts.last?.alert, .checkIn)
    }

    func testCooldownSameLevelBlockedHigherBreaksThrough() async {
        let a = makeAnalyzer(FakeDeep(2))
        let g1 = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        let g2 = await a.analyzeIncoming(text: "i am so stressed", sender: "Sam")
        let u = await a.analyzeIncoming(text: "i want to kms", sender: "Sam")
        XCTAssertEqual([g1, g2, u], [.gentle, .gentle, .urgent])
        XCTAssertEqual(notifier.posts.map(\.alert), [.gentle, .urgent], "repeat at same level is held back")
    }

    func testNoClaimForNoneAlert() async {
        // A genuine joke ("kms this test 💀") is capped to 1 and stays silent → no claim is made.
        let a = makeAnalyzer(FakeDeep(0))
        let alert = await a.analyzeIncoming(text: "kms this test 💀", sender: "Sam")
        XCTAssertEqual(alert, .none)
        XCTAssertTrue(notifier.posts.isEmpty)
        // Had the .none message claimed, a level-0 claim would be refused.
        XCTAssertTrue(store.senderHistory.claimNotification("Sam", level: 0))
    }

    func testEverydayStressFromFriendAlertsEvenIfModelLowers() async {
        let a = makeAnalyzer(FakeDeep(0))
        let alert = await a.analyzeIncoming(text: "im stressed", sender: "Sam")
        XCTAssertEqual(alert, .gentle)
        XCTAssertEqual(notifier.posts.map(\.alert), [.gentle])
    }
}
