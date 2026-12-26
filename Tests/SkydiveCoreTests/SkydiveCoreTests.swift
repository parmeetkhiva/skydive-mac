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

    // MARK: - Guardrails: Destructive Action Policy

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

    // MARK: - Google Gemini Vision + Function Calling Planner

    func testGeminiRequestIncludesScreenshotAndAccessibilityMap() throws {
        let ui = DesktopUIContext(
            frontmostAppName: "Notes",
            windowTitle: "All iCloud",
            visibleElements: [
                DesktopUIContext.ElementSummary(role: "AXButton", label: "New Note", center: NormalizedPoint(x: 0.22, y: 0.08))
            ]
        )
        let frame = ScreenFrame(jpegData: Data([0xFF, 0xD8, 0xFF, 0xD9]), width: 1280, height: 720)
        let input = AgentStepInput(
            goal: "Create a new note and write Q4 plan",
            stepNumber: 2,
            maxSteps: 18,
            completedStepLogs: ["Open Notes"],
            latestFrame: frame,
            uiContext: ui,
            mode: .act,
            settings: SkydiveSettings(provider: .gemini),
            apiKey: "test-key"
        )

        let body = GeminiComputerUsePlanner.buildRequestBody(for: input)
        let jsonData = try JSONSerialization.data(withJSONObject: body)
        let jsonStr = String(decoding: jsonData, as: UTF8.self)

        XCTAssertTrue(jsonStr.contains("systemInstruction"))
        XCTAssertTrue(jsonStr.contains("functionDeclarations"))
        XCTAssertTrue(jsonStr.contains("inlineData"))
        XCTAssertTrue(jsonStr.contains("New Note"))
        XCTAssertTrue(jsonStr.contains("task_complete"))
    }

    func testGeminiResponseParserHandlesMultiStepToolCallsAndGridCoordinates() throws {
        let geminiJSON = """
        {
          "candidates": [
            {
              "content": {
                "role": "model",
                "parts": [
                  {
                    "functionCall": {
                      "name": "click",
                      "args": {
                        "x": 500,
                        "y": 250,
                        "button": "left",
                        "click_count": 1,
                        "target_description": "Search Bar"
                      }
                    }
                  },
                  {
                    "functionCall": {
                      "name": "type_text",
                      "args": {
                        "text": "lofi beats",
                        "press_enter": true
                      }
                    }
                  },
                  {
                    "functionCall": {
                      "name": "task_complete",
                      "args": {
                        "summary": "Searched YouTube for lofi beats."
                      }
                    }
                  }
                ]
              }
            }
          ]
        }
        """

        let actions = try GeminiComputerUsePlanner.parseGeminiResponse(data: Data(geminiJSON.utf8))
        XCTAssertEqual(actions.count, 3)
        XCTAssertEqual(
            actions[0],
            .click(point: NormalizedPoint(x: 0.5, y: 0.25), button: .left, clickCount: 1, targetDescription: "Search Bar")
        )
        XCTAssertEqual(actions[1], .typeText(text: "lofi beats", pressEnter: true))
        XCTAssertEqual(actions[2], .taskComplete(summary: "Searched YouTube for lofi beats."))
        XCTAssertTrue(actions[2].terminatesAutonomousLoop)
    }

    // MARK: - Offline Mac Command Planner

    func testOfflinePlannerHandlesChainedAppsURLsAndSystemControls() async throws {
        let planner = OfflineMacCommandPlanner()
        let actions = try await planner.planNextStep(
            AgentStepInput(goal: "open Safari then go to apple.com", settings: SkydiveSettings(provider: .offlineNative))
        )

        XCTAssertEqual(actions.count, 3)
        XCTAssertEqual(actions[0], .openApp(name: "Safari"))
        XCTAssertEqual(actions[1], .wait(milliseconds: 350))
        XCTAssertEqual(actions[2], .systemCommand(.openURL(url: "https://apple.com")))

        let volActions = try await planner.planNextStep(
            AgentStepInput(goal: "set volume to 65%", settings: SkydiveSettings(provider: .offlineNative))
        )
        XCTAssertEqual(volActions.first, .systemCommand(.setVolume(percent: 65)))

        let guideActions = try await planner.planNextStep(
            AgentStepInput(goal: "click Downloads", mode: .guide, settings: SkydiveSettings(provider: .offlineNative))
        )
        XCTAssertEqual(guideActions, [.highlightElementNamed(query: "Downloads", colorHex: "#38BDF8")])
    }

    func testOfflineEmptyTrashTriggersConfirmationGuardrail() async throws {
        let planner = OfflineMacCommandPlanner()
        let actions = try await planner.planNextStep(
            AgentStepInput(goal: "empty trash", settings: SkydiveSettings(provider: .offlineNative))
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

    // MARK: - Local Ollama Vision AI Response Parser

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
        XCTAssertEqual(actions[0], .reply(text: "Opening Safari now.", speak: false))
        XCTAssertEqual(actions[1], .openApp(name: "Safari"))
        XCTAssertEqual(actions[2], .clickElementNamed(query: "New Tab", button: .left, clickCount: 1))
    }
}
