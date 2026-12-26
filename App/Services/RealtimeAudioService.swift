import AVFoundation
import Foundation
import SkydiveCore
import Speech

/// 100% offline-capable macOS voice pipeline using AVAudioEngine + Apple's on-device SFSpeechRecognizer,
/// with real-time RMS audio metering for the HUD waveform and local AVSpeechSynthesizer replies.
@MainActor
final class RealtimeAudioService: ObservableObject {
    @Published private(set) var inputLevel: Double = 0.0
    @Published private(set) var livePartialTranscript: String = ""
    @Published private(set) var isOnDeviceRecognitionActive: Bool = false

    var onFinalTranscript: (String) -> Void = { _ in }
    var onVoiceBargeIn: () -> Void = {}
    var onError: (String) -> Void = { _ in }

    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceCommitTask: Task<Void, Never>?
    private var isCapturing = false
    private var preferOnDevice = true

    func startListening(settings: SkydiveSettings) {
        stopListening()
        preferOnDevice = settings.preferOnDeviceSpeech
        livePartialTranscript = ""

        startAppleSpeechRecognizer()
        startMicrophoneCapture()
    }

    func stopListening() {
        silenceCommitTask?.cancel()
        silenceCommitTask = nil

        if isCapturing {
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.stop()
            isCapturing = false
        }

        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        isOnDeviceRecognitionActive = false
        inputLevel = 0.0
        livePartialTranscript = ""
    }

    func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.06
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    // MARK: - On-Device Offline Apple Speech Recognizer

    private func startAppleSpeechRecognizer() {
        speechRecognizer = SFSpeechRecognizer(locale: Locale.current)
        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            onError("Speech recognition unavailable. Grant Microphone & Speech Recognition in Settings (⌘,).")
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if preferOnDevice && recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
            isOnDeviceRecognitionActive = true
        } else {
            isOnDeviceRecognitionActive = false
        }
        recognitionRequest = req

        recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.livePartialTranscript.isEmpty && !text.isEmpty {
                    self.onVoiceBargeIn()
                }
                self.livePartialTranscript = text
                self.scheduleSilenceCommit(text: text, isFinal: result.isFinal)
            }
        }
    }

    private func scheduleSilenceCommit(text: String, isFinal: Bool) {
        silenceCommitTask?.cancel()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isFinal {
            livePartialTranscript = ""
            onFinalTranscript(trimmed)
            restartSpeechTask()
            return
        }

        silenceCommitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                let committed = self.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !committed.isEmpty else { return }
                self.livePartialTranscript = ""
                self.onFinalTranscript(committed)
                self.restartSpeechTask()
            }
        }
    }

    private func restartSpeechTask() {
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()
        recognitionRequest = nil
        recognitionTask = nil
        if isCapturing {
            startAppleSpeechRecognizer()
        }
    }

    // MARK: - AVAudioEngine Capture & Live Waveform RMS

    private func startMicrophoneCapture() {
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else { return }

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.recognitionRequest?.append(buffer)

            let rms = Self.computeRMS(buffer: buffer)
            Task { @MainActor in
                self.inputLevel = min(1.0, rms * 5.0)
            }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            isCapturing = true
        } catch {
            onError("Microphone error: \(error.localizedDescription)")
        }
    }

    private static func computeRMS(buffer: AVAudioPCMBuffer) -> Double {
        guard let channelData = buffer.floatChannelData?[0] else { return 0 }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<count {
            let sample = channelData[i]
            sum += sample * sample
        }
        return Double(sqrt(sum / Float(count)))
    }
}
