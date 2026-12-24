import Foundation
import Speech
import AVFoundation

/// Push-to-talk, on-device-only speech recognition. No audio or transcript is stored.
@MainActor
final class SpeechInput {
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private(set) var transcript = ""
    private var finalReceived = false

    var isAvailableOnDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    enum Permission { case granted, denied }

    /// Asks for speech-recognition and microphone permission (each prompts once).
    /// Nonisolated: both callbacks arrive on a background queue, and a closure formed in a
    /// @MainActor context would trap there (Swift 6 runtime isolation check).
    nonisolated static func requestPermission() async -> Permission {
        let speech: Bool = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization(Self.resumeHandler(c) { $0 == .authorized })
        }
        guard speech else { return .denied }
        let mic: Bool = await withCheckedContinuation { c in
            AVAudioApplication.requestRecordPermission(completionHandler: Self.resumeHandler(c) { $0 })
        }
        return mic ? .granted : .denied
    }

    // MARK: framework callbacks
    // Built in nonisolated static factories so they carry no actor isolation: AVAudioEngine,
    // Speech and the permission APIs call them on their own background queues.

    nonisolated static func resumeHandler<T: Sendable>(_ c: CheckedContinuation<Bool, Never>,
                                                       _ map: @escaping @Sendable (T) -> Bool) -> @Sendable (T) -> Void {
        { c.resume(returning: map($0)) }
    }

    /// Audio tap: feeds mic buffers to the recognition request (audio render thread).
    nonisolated static func makeTapHandler(_ request: SFSpeechAudioBufferRecognitionRequest)
        -> @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void {
        nonisolated(unsafe) let req = request  // append(_:) is documented as safe from the tap
        return { buffer, _ in req.append(buffer) }
    }

    /// Recognition results (Speech's queue) → `deliver(text, isFinal)`; `deliver` hops to main itself.
    nonisolated static func makeResultHandler(_ deliver: @escaping @Sendable (String, Bool) -> Void)
        -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { result, _ in
            guard let result else { return }
            deliver(result.bestTranscription.formattedString, result.isFinal)
        }
    }

    static var isDenied: Bool {
        let s = SFSpeechRecognizer.authorizationStatus()
        return s == .denied || s == .restricted || AVAudioApplication.shared.recordPermission == .denied
    }

    func start(onPartial: @escaping @Sendable @MainActor (String) -> Void) throws {
        guard isAvailableOnDevice, let recognizer else { throw CocoaError(.featureUnsupported) }
        stopEngine()
        transcript = ""
        finalReceived = false
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            stopEngine()
            throw error
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition = true
        req.shouldReportPartialResults = true
        request = req
        task = recognizer.recognitionTask(with: req, resultHandler: Self.makeResultHandler { [weak self] text, isFinal in
            Task { @MainActor in
                guard let self, self.request != nil else { return }
                self.transcript = text
                if isFinal { self.finalReceived = true }
                onPartial(text)
            }
        })
        do {
            let input = engine.inputNode
            input.removeTap(onBus: 0)
            input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0),
                             block: Self.makeTapHandler(req))
            engine.prepare()
            try engine.start()
        } catch {
            stopEngine()
            throw error
        }
    }

    /// Ends listening: stops the mic, waits briefly for the final result, then releases everything.
    func finish() async -> String {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        for _ in 0..<12 where !finalReceived {   // up to ~0.6 s
            try? await Task.sleep(for: .milliseconds(50))
        }
        let heard = transcript
        stopEngine()
        transcript = ""
        return heard
    }

    /// Immediate teardown, discarding what was heard.
    func cancel() { stopEngine(); transcript = "" }

    private func stopEngine() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
