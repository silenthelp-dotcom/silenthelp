import XCTest
import SilentHelpCore
@testable import SilentHelp

final class FakeCoach: CoachProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls = 0
    let answer: Coaching?
    init(_ answer: Coaching?) { self.answer = answer }
    var calls: Int { lock.withLock { _calls } }
    func coach(friend: [String], mine: [String]) async -> Coaching? {
        lock.withLock { _calls += 1 }
        return answer
    }
}

@MainActor
final class CoachTests: XCTestCase {
    var base: URL!

    override func setUp() async throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("coach-\(UUID().uuidString)")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: base) }

    func testFallbackAlwaysHasResources() {
        for level in 0...4 {
            let c = Coach.fallback(level: level)
            XCTAssertFalse(c.replies.isEmpty)
            XCTAssertTrue((2...3).contains(c.replies.count))
            XCTAssertTrue(c.replies.allSatisfy { !$0.isEmpty })
            XCTAssertEqual(c.replies.first,
                           "Hey, I'm really glad you told me. That sounds so heavy and you're not alone in it. Are you safe right now?")
            XCTAssertFalse(c.avoid.isEmpty)
            let all = (c.replies + c.avoid + [c.escalationReason ?? ""]).joined(separator: " ")
            XCTAssertTrue(all.contains("988"), "level \(level)")
            XCTAssertTrue(all.contains("741741"), "level \(level)")
            XCTAssertEqual(c.danger, level >= 3)
            if level >= 3 {
                XCTAssertTrue(c.escalationReason?.contains("988") == true)
            }
        }
        XCTAssertEqual(Coach.guidance,
                       "Lead by validating them and asking if they're safe. Stay calm — you don't have to fix it, just be there and keep them talking.")
    }

    func testCoachFallsBackWhenAllProvidersNil() async {
        let f = FakeCoach(nil), s = FakeCoach(nil)
        let c = await Coach.get(friend: ["i dont see the point anymore"], mine: [], level: 3,
                                foundation: f, server: s, smarterChecks: true)
        XCTAssertEqual(c, Coach.fallback(level: 3))
        XCTAssertEqual(f.calls, 1)
        XCTAssertEqual(s.calls, 1)

        let s2 = FakeCoach(Coaching(replies: ["a", "b"], avoid: [], danger: false, escalationReason: nil))
        let c2 = await Coach.get(friend: ["hi"], mine: [], level: 1, foundation: nil, server: s2, smarterChecks: false)
        XCTAssertEqual(s2.calls, 0, "server only when Smarter checks is on")
        XCTAssertEqual(c2, Coach.fallback(level: 1))
    }

    func testCoachPrefersFoundationAndEnforcesResources() async {
        let model = Coaching(replies: ["that sounds really heavy", "im here"], avoid: ["Don't panic"],
                             danger: false, escalationReason: nil)
        let f = FakeCoach(model), s = FakeCoach(nil)
        let low = await Coach.get(friend: ["ugh"], mine: [], level: 1, foundation: f, server: s, smarterChecks: true)
        XCTAssertEqual(low, model)
        XCTAssertEqual(s.calls, 0)

        // Level >= 3: danger is forced on and 988 is always present.
        let high = await Coach.get(friend: ["x"], mine: [], level: 4, foundation: f, server: s, smarterChecks: true)
        XCTAssertTrue(high.danger)
        XCTAssertTrue(high.escalationReason?.contains("988") == true)
        XCTAssertEqual(high.replies, model.replies)

        // Empty replies from a provider count as no answer.
        let empty = FakeCoach(Coaching(replies: ["  "], avoid: [], danger: false, escalationReason: nil))
        let c = await Coach.get(friend: ["x"], mine: [], level: 2, foundation: empty, server: nil, smarterChecks: false)
        XCTAssertEqual(c, Coach.fallback(level: 2))
    }

    func testSlowFoundationTimesOutToNextProvider() async {
        final class Slow: CoachProviding {
            func coach(friend: [String], mine: [String]) async -> Coaching? {
                try? await Task.sleep(for: .seconds(30))
                return Coaching(replies: ["late"], avoid: [], danger: false, escalationReason: nil)
            }
        }
        let c = await Coach.get(friend: ["x"], mine: [], level: 4, foundation: Slow(), server: nil,
                                smarterChecks: false, foundationTimeout: .milliseconds(100))
        XCTAssertEqual(c, Coach.fallback(level: 4))
    }

    func testUrgentBelowLevel3ForcesDanger() async {
        let fb = Coach.fallback(level: 2, urgent: true)
        XCTAssertTrue(fb.danger)
        XCTAssertTrue(fb.escalationReason?.contains("988") == true)
        let model = FakeCoach(Coaching(replies: ["hey"], avoid: [], danger: false, escalationReason: nil))
        let c = await Coach.get(friend: ["x"], mine: [], level: 2, urgent: true,
                                foundation: model, server: nil, smarterChecks: false)
        XCTAssertTrue(c.danger)
        XCTAssertTrue(c.escalationReason?.contains("988") == true)
    }

    func urgentItem(id: UUID, text: String, created: Date, dismissed: Bool = false) -> IncomingItem {
        IncomingItem(id: id, sender: "Jordan", text: text,
                     result: ScanResult(level: 4, tier3: true, matched: true, categories: [], hits: [],
                                        isJoke: false, realRiskSignal: true),
                     level: 4, created: created, dismissed: dismissed)
    }

    func testIncomingStateReloadsWhenIdIsReused() {
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var s = IncomingState()
        XCTAssertTrue(s.load(urgentItem(id: id, text: "first", created: t0)))
        XCTAssertTrue(s.showPopup)
        let g1 = s.generation
        s.coaching = Coach.fallback(level: 4)
        s.showPopup = false  // user dismissed

        // Same message again (e.g. closeIncoming blanked it): no reload, popup stays down.
        XCTAssertFalse(s.load(urgentItem(id: id, text: "", created: t0, dismissed: true)))
        XCTAssertFalse(s.showPopup)
        XCTAssertEqual(s.item?.text, "first")
        XCTAssertEqual(s.generation, g1)

        // New urgent message, same id: reloaded, popup re-armed, coaching reset.
        let newer = urgentItem(id: id, text: "second", created: t0.addingTimeInterval(60))
        XCTAssertTrue(s.load(newer))
        XCTAssertEqual(s.item?.text, "second")
        XCTAssertTrue(s.showPopup)
        XCTAssertNil(s.coaching)
        XCTAssertGreaterThan(s.generation, g1)
        XCTAssertTrue(s.isShowing(newer))
        XCTAssertFalse(s.isShowing(urgentItem(id: id, text: "x", created: t0)))

        // Item vanishes (purged): keep the snapshot.
        XCTAssertFalse(s.load(nil))
        XCTAssertEqual(s.item?.text, "second")
    }

    func testIncomingStateFirstLoadMissing() {
        var s = IncomingState()
        XCTAssertFalse(s.load(nil))
        XCTAssertTrue(s.loaded)
        XCTAssertNil(s.item)
        XCTAssertFalse(s.showPopup)
    }

    func testDismissedPopupStaysDismissed() {
        let store = AppStore(baseDirectory: base)
        let r = ScanResult(level: 4, tier3: true, matched: true, categories: ["self_harm"], hits: [],
                           isJoke: false, realRiskSignal: true)
        let item = IncomingItem(id: UUID(), sender: "Sam", text: "i want to kms", result: r, level: 4, created: Date())
        store.pendingIncoming[item.id] = item
        store.save()
        XCTAssertTrue(UrgentPopup.shouldShow(store.pendingIncoming[item.id]))

        store.dismissPopup(item.id)
        XCTAssertFalse(UrgentPopup.shouldShow(store.pendingIncoming[item.id]))
        XCTAssertEqual(store.pendingIncoming[item.id]?.text, "i want to kms", "popup dismissal keeps the message readable")

        let relaunched = AppStore(baseDirectory: base)
        XCTAssertFalse(UrgentPopup.shouldShow(relaunched.pendingIncoming[item.id]))

        // Gentle items never show the urgent popup.
        let g = IncomingItem(id: UUID(), sender: "A", text: "t",
                             result: ScanResult(level: 2, tier3: false, matched: true, categories: [], hits: [],
                                                isJoke: false, realRiskSignal: false),
                             level: 2, created: Date())
        XCTAssertFalse(UrgentPopup.shouldShow(g))
        XCTAssertFalse(UrgentPopup.shouldShow(nil))
    }

    func testDraftCopyBothVariantsHaveResources() {
        for kind in [DraftKind.myself, .friend] {
            let b = DraftCopy.body(kind)
            XCTAssertTrue(b.contains("988"))
            XCTAssertTrue(b.contains("741741"))
        }
        XCTAssertEqual(DraftCopy.body(.friend),
                       "Hi, I'm worried about a friend. They've said some things that make me think they might not be safe, and I don't know what to do. Can we talk soon?\n\nIf it's urgent: 988 (call or text) or text HOME to 741741.")
        let url = DraftCopy.smsURL(to: "+1 (555) 010-2000", body: "Hi & bye?")
        XCTAssertEqual(url?.absoluteString, "sms:+15550102000&body=Hi%20%26%20bye%3F")
        XCTAssertEqual(DraftCopy.smsURL(to: nil, body: "a b")?.absoluteString, "sms:&body=a%20b")
    }
}
