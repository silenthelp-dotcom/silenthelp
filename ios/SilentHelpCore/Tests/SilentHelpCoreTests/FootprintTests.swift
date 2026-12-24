import XCTest
import Darwin
@testable import SilentHelpCore

/// Approximates the keyboard extension's detector-attributable memory: the
/// `phys_footprint` growth from loading the bundle and warming the detector.
/// Run alone (`swift test --filter FootprintTests`) so nothing else has loaded it.
final class FootprintTests: XCTestCase {
    static func physFootprint() -> UInt64 { vmInfo().phys_footprint }

    /// Lifetime peak of phys_footprint (what jetsam limits are checked against).
    static func peakFootprint() -> UInt64 { UInt64(max(0, vmInfo().ledger_phys_footprint_peak)) }

    static func vmInfo() -> task_vm_info_data_t {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? info : task_vm_info_data_t()
    }

    static let messages = [
        "hey whats up", "kms this test 💀", "that movie killed me lmao", "i have the pills saved up",
        "i feel worthless and hopeless", "i want to die", "nobody would miss me", "i hate myself",
        "see you at practice tomorrow", "lol i'm dead 😂", "can you send me the notes from class",
        "i'm so tired of everything", "this is my goodbye", "i cut myself last night",
        "what time is the game", "ugh this homework is killing me", "i want to kms lol",
        "i've been thinking about ending it", "love you mom", "i'm fine dont worry about it",
    ]

    func testDetectorFootprint() {
        let mb = { (b: UInt64) in String(format: "%.1f MB", Double(b) / 1_048_576) }
        let before = Self.physFootprint()
        _ = Layer1Bundle.shared
        let afterBundle = Self.physFootprint()
        let t0 = Date()
        for m in Self.messages { _ = Detector.scan(m) }
        let warm = Date().timeIntervalSince(t0)
        let afterScan = Self.physFootprint()
        let long = String(repeating: "i feel like everything is falling apart and i dont know ", count: 10)
        for _ in 0..<5 { _ = Detector.scan(long) }
        let afterLong = Self.physFootprint()
        print("FOOTPRINT before=\(mb(before)) bundle=+\(mb(afterBundle - before)) "
              + "scan20=+\(mb(afterScan - before)) long5=+\(mb(afterLong - before)) "
              + "total=\(mb(afterLong)) peak=\(mb(Self.peakFootprint())) warm20=\(String(format: "%.2f", warm))s")
        XCTAssertGreaterThan(before, 0)
        // Loose ceiling so a regression fails (was ~168 MB before Task 13, ~34 MB after).
        XCTAssertLessThan(afterLong - before, 60 * 1_048_576, "detector footprint regressed")
    }
}
