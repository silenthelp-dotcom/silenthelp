import XCTest
import AVFoundation
import Speech
@testable import SilentHelp

/// C1: framework callbacks built inside the @MainActor SpeechInput must not inherit main-actor
/// isolation. AVAudioEngine and Speech call them on background queues, where an isolated closure
/// traps (Swift 6 runtime isolation check). These run each handler from DispatchQueue.global();
/// a regression crashes the test process.
final class SpeechInputTests: XCTestCase {
    private func onBackground(_ work: @escaping @Sendable () -> Void) {
        let done = expectation(description: "ran on a background queue")
        DispatchQueue.global(qos: .userInitiated).async {
            XCTAssertFalse(Thread.isMainThread)
            work()
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }

    func testTapHandlerRunsOffMain() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        nonisolated(unsafe) let buf = buffer
        let tap = SpeechInput.makeTapHandler(SFSpeechAudioBufferRecognitionRequest())
        onBackground { tap(buf, AVAudioTime(sampleTime: 0, atRate: 16_000)) }
    }

    func testResultHandlerRunsOffMain() {
        final class Box: @unchecked Sendable { var calls = 0 }
        let box = Box()
        let handler = SpeechInput.makeResultHandler { _, _ in box.calls += 1 }
        onBackground { handler(nil, nil) }  // no result: nothing delivered, no trap
        XCTAssertEqual(box.calls, 0)
    }

    func testPermissionResumeHandlerRunsOffMain() async {
        let ok: Bool = await withCheckedContinuation { c in
            let h: @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void =
                SpeechInput.resumeHandler(c) { $0 == .authorized }
            DispatchQueue.global().async { h(.authorized) }
        }
        XCTAssertTrue(ok)
    }
}
