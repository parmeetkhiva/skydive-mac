import Foundation
import XCTest
@testable import SkydiveCore

final class SkydiveCoreTests: XCTestCase {

    // MARK: - Guardrails: Double-Escape Halt

    func testDoubleEscapeTriggersWithinOneSecond() {
        var detector = DoubleEscapeDetector(windowSeconds: 1.0)
        XCTAssertFalse(detector.registerEscape(at: 10.0))
        XCTAssertTrue(detector.registerEscape(at: 10.65))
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

        XCTAssertFalse(guardMonitor.shouldYieldToHumanMouse(x: 100, y: 100, eventUserData: 0, agentIsActing: true))
        XCTAssertFalse(guardMonitor.shouldYieldToHumanMouse(
            x: 420, y: 300, eventUserData: kSkydiveSyntheticEventTag, agentIsActing: true
        ))
        XCTAssertTrue(guardMonitor.shouldYieldToHumanMouse(x: 130, y: 110, eventUserData: 0, agentIsActing: true))

        XCTAssertTrue(guardMonitor.shouldYieldToHumanKey(eventUserData: 0, agentIsActing: true))
        XCTAssertFalse(guardMonitor.shouldYieldToHumanKey(eventUserData: kSkydiveSyntheticEventTag, agentIsActing: true))
        XCTAssertFalse(guardMonitor.shouldYieldToHumanKey(eventUserData: 0, agentIsActing: false))
    }

    // MARK: - Guardrails: Destructive Action Policy (Including Offline Commands)

    func testDestructiveActionPolicyFlagsHighImpactOperations() {
        let policy = DestructiveActionPolicy(enabled: true)

        if case .requireConfirmation(_, let severity) = policy.evaluate(
            .clickElementNamed(query: "Delete Permanently", button: .left, clickCount: 1)
        ) {
            XCTAssertEqual(severity, .high)
        } else {
            XCTFail("Expected destructive AX/OCR click to require confirmation")
        }

        if case .requireConfirmation = policy.evaluate(.systemCommand(.emptyTrash)) {
            // Expected
        } else {
            XCTFail("Expected emptyTrash to require confirmation")
        }

        if case .requireConfirmation = policy.evaluate(.systemCommand(.runShellCommand(command: "sudo rm -rf /tmp/foo"))) {
            // Expected
        } else {
            XCTFail("Expected destructive shell command to require confirmation")
        }

        XCTAssertEqual(policy.evaluate(.systemCommand(.setVolume(percent: 50))), .allow)
    }

    // MARK: - Offline Mac Command Planner

    func testOfflinePlannerHandlesChainedAppsURLsAndTyping() async throws {
        let planner = OfflineMacCommandPlanner()
        let actions = try await planner.planActions(
            userRequest: "open Safari then go to apple.com",
            history: [],
            latestFrame: nil,
            mode: .act,
            settings: SkydiveSettings(),
            apiKey: nil
        )

        XCTAssertEqual(actions.count, 3)
        XCTAssertEqual(actions[0], .openApp(name: "Safari"))
        XCTAssertEqual(actions[1], .wait(milliseconds: 350))
        XCTAssertEqual(actions[2], .systemCommand(.openURL(url: "https://apple.com")))
    }

    func testOfflinePlannerHandlesSystemControlsAndSemanticClicks() async throws {
        let planner = OfflineMacCommandPlanner()
        let settings = SkydiveSettings()

        let volActions = try await planner.planActions(
            userRequest: "set volume to 65%",
            history: [],
            latestFrame: nil,
            mode: .act,
            settings: settings,
            apiKey: nil
        )
        XCTAssertEqual(volActions.first, .systemCommand(.setVolume(percent: 65)))

        let darkActions = try await planner.planActions(
            userRequest: "enable dark mode",
            history: [],
            latestFrame: nil,
            mode: .act,
            settings: settings,
            apiKey: nil
        )
        XCTAssertEqual(darkActions.first, .systemCommand(.toggleDarkMode(enable: true)))

        let clickActions = try await planner.planActions(
            userRequest: "click Downloads",
            history: [],
            latestFrame: nil,
            mode: .act,
            settings: settings,
            apiKey: nil
        )
        XCTAssertEqual(clickActions, [.clickElementNamed(query: "Downloads", button: .left, clickCount: 1)])

        let guideActions = try await planner.planActions(
            userRequest: "click Downloads",
            history: [],
            latestFrame: nil,
            mode: .guide,
            settings: settings,
            apiKey: nil
        )
        XCTAssertEqual(guideActions, [.highlightElementNamed(query: "Downloads", colorHex: "#38BDF8")])
    }

    func testOfflineEmptyTrashTriggersConfirmationGuardrail() async throws {
        let planner = OfflineMacCommandPlanner()
        let actions = try await planner.planActions(
            userRequest: "empty trash",
            history: [],
            latestFrame: nil,
            mode: .act,
            settings: SkydiveSettings(),
            apiKey: nil
        )

        var state = SkydiveSessionState(mode: .act)
        state.enqueuePlannedActions(actions)

        let next = state.prepareNextAction(policy: DestructiveActionPolicy(enabled: true), autoPauseThreshold: 25)
        XCTAssertNil(next)
        if case .awaitingConfirmation(let pending) = state.phase {
            XCTAssertEqual(pending.severity, .high)
        } else {
            XCTFail("Expected awaitingConfirmation for empty trash")
        }

        let approved = state.approvePendingConfirmation()
        XCTAssertEqual(approved, .systemCommand(.emptyTrash))
    }

    // MARK: - Local Vision AI Response Parser

    func testLocalVisionResponseParserExtractsToolCallsAndReply() throws {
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
                      "name": "click_element",
                      "arguments": "{\\"label\\": \\"New Tab\\"}"
                    }
                  }
                ]
              }
            }
          ]
        }
        """

        let actions = try LocalVisionAIPlanner.parseChatCompletionResponse(data: Data(sampleJSON.utf8))
        XCTAssertEqual(actions.count, 3)
        XCTAssertEqual(actions[0], .openApp(name: "Safari"))
        XCTAssertEqual(actions[1], .clickElementNamed(query: "New Tab", button: .left, clickCount: 1))
        XCTAssertEqual(actions[2], .reply(text: "Opening Safari now.", speak: false))
    }

    func testComputerActionParserNormalizesCoordinates() {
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
}
