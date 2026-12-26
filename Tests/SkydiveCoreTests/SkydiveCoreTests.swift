import Foundation
import XCTest
@testable import SkydiveCore

final class SkydiveCoreTests: XCTestCase {

    // MARK: - Guardrails: Double-Escape Halt

    func testDoubleEscapeTriggersWithinOneSecond() {
        var detector = DoubleEscapeDetector(windowSeconds: 1.0)
        XCTAssertFalse(detector.registerEscape(at: 10.0))
        XCTAssertTrue(detector.registerEscape(at: 10.65))
        // Resets after trigger so third press starts fresh
        XCTAssertFalse(detector.registerEscape(at: 10.9))
    }

    func testDoubleEscapeDoesNotTriggerOutsideWindow() {
        var detector = DoubleEscapeDetector(windowSeconds: 1.0)
        XCTAssertFalse(detector.registerEscape(at: 10.0))
        XCTAssertFalse(detector.registerEscape(at: 11.25))
    }

    // MARK: - Guardrails: Hardware Priority Override

    func testHardwarePriorityIgnoresSyntheticEventsAndYieldsToHumanMouse() {
        var guardMonitor = HardwarePriorityGuard(mouseOverrideThresholdPx: 14.0)

        // Initial seed
        XCTAssertFalse(guardMonitor.shouldYieldToHumanMouse(x: 100, y: 100, eventUserData: 0, agentIsActing: true))

        // Synthetic agent cursor move is ignored
        XCTAssertFalse(guardMonitor.shouldYieldToHumanMouse(
            x: 420, y: 300, eventUserData: kSkydiveSyntheticEventTag, agentIsActing: true
        ))

        // Real human mouse movement > 14px immediately yields control
        XCTAssertTrue(guardMonitor.shouldYieldToHumanMouse(x: 130, y: 110, eventUserData: 0, agentIsActing: true))

        // Real human keystroke yields when acting; synthetic keystroke does not
        XCTAssertTrue(guardMonitor.shouldYieldToHumanKey(eventUserData: 0, agentIsActing: true))
        XCTAssertFalse(guardMonitor.shouldYieldToHumanKey(eventUserData: kSkydiveSyntheticEventTag, agentIsActing: true))
        XCTAssertFalse(guardMonitor.shouldYieldToHumanKey(eventUserData: 0, agentIsActing: false))
    }

    // MARK: - Guardrails: Destructive Action Policy

    func testDestructiveActionPolicyFlagsHighImpactOperations() {
        let policy = DestructiveActionPolicy(enabled: true)

        let deleteClick = ComputerAction.click(
            point: NormalizedPoint(x: 0.5, y: 0.5),
            button: .left,
            clickCount: 1,
            targetDescription: "Delete Permanently"
        )
        if case .requireConfirmation(_, let severity) = policy.evaluate(deleteClick) {
            XCTAssertEqual(severity, .high)
        } else {
            XCTFail("Expected destructive click to require confirmation")
        }

        let cmdDelete = ComputerAction.hotkey(keys: ["cmd", "shift", "delete"], description: "Empty Trash")
        if case .requireConfirmation = policy.evaluate(cmdDelete) {
            // Expected
        } else {
            XCTFail("Expected Cmd+Shift+Delete to require confirmation")
        }

        let rmRf = ComputerAction.typeText(text: "rm -rf ~/Desktop/work", pressEnter: true)
        if case .requireConfirmation = policy.evaluate(rmRf) {
            // Expected
        } else {
            XCTFail("Expected rm -rf command to require confirmation")
        }

        let benignClick = ComputerAction.click(
            point: NormalizedPoint(x: 0.2, y: 0.2),
            button: .left,
            clickCount: 1,
            targetDescription: "New Tab"
        )
        XCTAssertEqual(policy.evaluate(benignClick), .allow)
    }

    // MARK: - Tool Parsing & Coordinate Normalization

    func testComputerActionParserNormalizesPixelAndRatioCoordinates() {
        let click = ComputerActionParser.parse(
            toolName: "click",
            argumentsJSON: #"{"x": 640, "y": 360, "button": "left", "click_count": 2, "target_description": "Submit"}"#
        )
        XCTAssertEqual(
            click,
            .click(point: NormalizedPoint(x: 0.5, y: 0.5), button: .left, clickCount: 2, targetDescription: "Submit")
        )

        let note = ComputerActionParser.parse(
            toolName: "pin_note",
            argumentsJSON: ##"{"x": 0.25, "y": 0.75, "text": "Check totals", "color_hex": "#F59E0B"}"##
        )
        if case .annotate(let ann) = note {
            XCTAssertEqual(ann.colorHex, "#F59E0B")
            XCTAssertEqual(ann.kind, .note(at: NormalizedPoint(x: 0.25, y: 0.75), text: "Check totals"))
        } else {
            XCTFail("Expected pin_note annotation")
        }
    }

    func testOpenAIVisionResponseParserExtractsToolCallsAndReply() throws {
        let sampleJSON = """
        {
          "choices": [
            {
              "message": {
                "content": "Opening Safari now.",
                "tool_calls": [
                  {
                    "id": "call_1",
                    "type": "function",
                    "function": {
                      "name": "open_app",
                      "arguments": "{\\"name\\": \\"Safari\\"}"
                    }
                  },
                  {
                    "id": "call_2",
                    "type": "function",
                    "function": {
                      "name": "show_pointer",
                      "arguments": "{\\"x\\": 0.3, \\"y\\": 0.1, \\"label\\": \\"Address bar\\"}"
                    }
                  }
                ]
              }
            }
          ]
        }
        """

        let actions = try OpenAIVisionPlanner.parseChatCompletionResponse(data: Data(sampleJSON.utf8))
        XCTAssertEqual(actions.count, 3)
        XCTAssertEqual(actions[0], .openApp(name: "Safari"))
        if case .annotate(let ann) = actions[1] {
            XCTAssertEqual(ann.kind, .pointer(at: NormalizedPoint(x: 0.3, y: 0.1), label: "Address bar"))
        } else {
            XCTFail("Expected show_pointer annotation")
        }
        XCTAssertEqual(actions[2], .reply(text: "Opening Safari now.", speak: false))
    }

    // MARK: - Realtime WebSocket Protocol

    func testRealtimeVoiceProtocolEncodeAndDecode() throws {
        let initJSON = try RealtimeVoiceProtocol.makeSessionUpdateJSON(instructions: "Be fast", voice: "alloy")
        XCTAssertTrue(initJSON.contains("session.update"))
        XCTAssertTrue(initJSON.contains("server_vad"))

        let event1 = RealtimeVoiceProtocol.parseServerEvent(
            jsonString: #"{"type":"conversation.item.input_audio_transcription.completed","transcript":"  open Notes  "}"#
        )
        XCTAssertEqual(event1, .userTranscriptCompleted(text: "open Notes"))

        let event2 = RealtimeVoiceProtocol.parseServerEvent(
            jsonString: #"{"type":"response.function_call_arguments.done","call_id":"c1","name":"clear_annotations","arguments":"{}"}"#
        )
        XCTAssertEqual(event2, .toolCall(callId: "c1", name: "clear_annotations", argumentsJSON: "{}"))
    }

    // MARK: - Session State Machine (Voice + Text + Guide Mode + Steering)

    func testSessionUnifiedVoiceTextAndGuideMode() {
        var state = SkydiveSessionState(mode: .guide)
        state.startSession(listening: true)
        XCTAssertEqual(state.phase, .listening)

        // Mute mic and switch to typing in the same session
        state.toggleMicrophone()
        XCTAssertTrue(state.isMicrophoneMuted)

        state.submitUserUtterance("show me where to click", viaVoice: false)
        XCTAssertEqual(state.phase, .thinking)

        // In Guide mode, a click is converted into an on-screen pointer annotation instead of taking over the mouse
        state.enqueuePlannedActions([
            .click(point: NormalizedPoint(x: 0.4, y: 0.3), button: .left, clickCount: 1, targetDescription: "Export CSV")
        ])

        let prepared = state.prepareNextAction(policy: DestructiveActionPolicy(), autoPauseThreshold: 25)
        if case .annotate(let ann) = prepared {
            XCTAssertEqual(ann.kind, .pointer(at: NormalizedPoint(x: 0.4, y: 0.3), label: "Export CSV"))
            XCTAssertEqual(state.annotations.count, 1)
        } else {
            XCTFail("Expected click in Guide mode to convert to visual pointer")
        }

        // Clear marks via natural utterance
        state.submitUserUtterance("clear marks", viaVoice: true)
        XCTAssertTrue(state.annotations.isEmpty)
    }

    func testDemoPlannerTriggersDestructiveConfirmationFlow() async throws {
        let planner = DemoComputerUsePlanner()
        let actions = try await planner.planActions(
            userRequest: "delete file permanently",
            history: [],
            latestFrame: nil,
            mode: .act,
            settings: SkydiveSettings(provider: .demo),
            apiKey: nil
        )

        var state = SkydiveSessionState(mode: .act)
        state.enqueuePlannedActions(actions)

        // Should pause for confirmation rather than executing directly
        let next = state.prepareNextAction(policy: DestructiveActionPolicy(enabled: true), autoPauseThreshold: 25)
        XCTAssertNil(next)
        if case .awaitingConfirmation(let pending) = state.phase {
            XCTAssertEqual(pending.severity, .high)
        } else {
            XCTFail("Expected awaitingConfirmation phase")
        }

        // Approve releases the action
        let approved = state.approvePendingConfirmation()
        XCTAssertNotNil(approved)
    }
}
