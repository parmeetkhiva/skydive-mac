import AVFoundation
import Foundation
import SkydiveCore
import Speech

/// Live microphone audio pipeline supporting:
/// - Real-time 24kHz PCM16 streaming to OpenAI Realtime API over WebSocket
/// - Built-in macOS `SFSpeechRecognizer` streaming fallback for Demo / Custom VLM endpoints
/// - Real-time RMS audio level meter for the HUD waveform
/// - Optional spoken responses via `AVSpeechSynthesizer`
@MainActor
final class RealtimeAudioService: ObservableObject {
    @Published private(set) var inputLevel: Double = 0.0
    @Published private(set) var livePartialTranscript: String = ""
    @Published private(set) var isRealtimeConnected: Bool = false

    var onFinalTranscript: (String) -> Void = { _ in }
    var onRealtimeToolCall: (String, String) -> Void = { _, _ in }
    var onVoiceBargeIn: () -> Void = {}
    var onError: (String) -> Void = { _ in }

    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()

    // OpenAI Realtime WebSocket
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    // Apple Speech fallback for Demo / Custom providers
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceCommitTask: Task<Void, Never>?
    private var isCapturing = false

    func startListening(settings: SkydiveSettings, apiKey: String) {
        stopListening()
        livePartialTranscript = ""

        let useOpenAIRealtime = settings.provider == .openAI && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if useOpenAIRealtime {
            connectOpenAIRealtime(settings: settings, apiKey: apiKey)
        } else {
            startAppleSpeechRecognizer()
        }

        startMicrophoneCapture(streamPCMToRealtime: useOpenAIRealtime)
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

        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        isRealtimeConnected = false
        inputLevel = 0.0
        livePartialTranscript = ""
    }

    func sendTextIntoRealtimeSession(_ text: String) {
        guard let ws = webSocketTask, isRealtimeConnected else { return }
        Task {
            if let createMsg = try? RealtimeVoiceProtocol.makeTextInputJSON(text: text),
               let respMsg = try? RealtimeVoiceProtocol.makeResponseCreateJSON() {
                try? await ws.send(.string(createMsg))
                try? await ws.send(.string(respMsg))
            }
        }
    }

    func cancelRealtimeResponse() {
        guard let ws = webSocketTask, isRealtimeConnected else { return }
        Task {
            if let cancelMsg = try? RealtimeVoiceProtocol.makeResponseCancelJSON() {
                try? await ws.send(.string(cancelMsg))
            }
        }
    }

    func speak(_ text: String) {
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.08
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        synthesizer.stopSpeaking(at: .immediate)
    }

    // MARK: - OpenAI Realtime WebSocket

    private func connectOpenAIRealtime(settings: SkydiveSettings, apiKey: String) {
        let base = settings.realtimeWebSocketURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: "\(base)?model=\(settings.realtimeVoiceModel)") else {
            onError("Invalid Realtime WebSocket URL.")
            return
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")

        let ws = URLSession.shared.webSocketTask(with: request)
        ws.resume()
        webSocketTask = ws
        isRealtimeConnected = true

        let instructions = AgentToolsSchema.systemPrompt(
            mode: settings.defaultMode,
            screenWidth: 1280,
            screenHeight: 720,
            customInstructions: settings.customInstructions
        )

        Task {
            if let initJSON = try? RealtimeVoiceProtocol.makeSessionUpdateJSON(
                instructions: instructions,
                voice: settings.realtimeVoiceName,
                enableTools: true
            ) {
                try? await ws.send(.string(initJSON))
            }
        }

        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    if case .string(let text) = message {
                        await MainActor.run {
                            self?.handleRealtimeServerMessage(text)
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        await MainActor.run {
                            self?.isRealtimeConnected = false
                        }
                    }
                    break
                }
            }
        }
    }

    private func handleRealtimeServerMessage(_ json: String) {
        let event = RealtimeVoiceProtocol.parseServerEvent(jsonString: json)
        switch event {
        case .speechStarted:
            onVoiceBargeIn()
        case .userTranscriptCompleted(let text):
            if !text.isEmpty {
                livePartialTranscript = ""
                onFinalTranscript(text)
            }
        case .toolCall(_, let name, let args):
            onRealtimeToolCall(name, args)
        case .error(let msg):
            onError(msg)
        default:
            break
        }
    }

    // MARK: - Local Speech Fallback (Demo / Custom Endpoints)

    private func startAppleSpeechRecognizer() {
        speechRecognizer = SFSpeechRecognizer(locale: Locale.current)
        guard let recognizer = speechRecognizer, recognizer.isAvailable else { return }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        recognitionRequest = req

        recognitionTask = recognizer.recognitionTask(with: req) { [weak self] result, _ in
            guard let result else { return }
            let text = result.bestTranscription.formattedString
            Task { @MainActor [weak self] in
                guard let self else { return }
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
            return
        }

        silenceCommitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 950_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                let committed = self.livePartialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !committed.isEmpty else { return }
                self.livePartialTranscript = ""
                self.onFinalTranscript(committed)
                // Restart recognizer cleanly for the next utterance
                self.recognitionRequest?.endAudio()
                self.recognitionTask?.cancel()
                self.startAppleSpeechRecognizer()
            }
        }
    }

    // MARK: - AVAudioEngine Capture & PCM16 Conversion

    private func startMicrophoneCapture(streamPCMToRealtime: Bool) {
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else { return }

        let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 24_000,
            channels: 1,
            interleaved: true
        )
        let converter = targetFormat.flatMap { AVAudioConverter(from: inputFormat, to: $0) }

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }

            // Feed Apple speech recognizer when active
            self.recognitionRequest?.append(buffer)

            // Compute RMS level for waveform animation
            let rms = Self.computeRMS(buffer: buffer)
            Task { @MainActor in
                self.inputLevel = min(1.0, rms * 5.0)
            }

            // Stream 24kHz PCM16 chunks to OpenAI Realtime API
            if streamPCMToRealtime,
               let targetFormat,
               let converter,
               let pcmData = Self.convertToPCM16Data(buffer: buffer, converter: converter, targetFormat: targetFormat) {
                let b64 = pcmData.base64EncodedString()
                Task { @MainActor [weak self] in
                    guard let ws = self?.webSocketTask, self?.isRealtimeConnected == true else { return }
                    if let payload = try? RealtimeVoiceProtocol.makeAudioAppendJSON(base64PCM16: b64) {
                        try? await ws.send(.string(payload))
                    }
                }
            }
        }

        do {
            audioEngine.prepare()
            try audioEngine.start()
            isCapturing = true
        } catch {
            onError("Microphone capture error: \(error.localizedDescription)")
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

    private static func convertToPCM16Data(
        buffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        targetFormat: AVAudioFormat
    ) -> Data? {
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let outFrames = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames) else {
            return nil
        }

        var error: NSError?
        var provided = false
        converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard error == nil, let int16Ptr = outBuffer.int16ChannelData?[0] else {
            return nil
        }
        return Data(bytes: int16Ptr, count: Int(outBuffer.frameLength) * MemoryLayout<Int16>.size)
    }
}
