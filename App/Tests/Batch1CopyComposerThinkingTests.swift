import AgentKit
@testable import Clio
import UIKit
import XCTest

@MainActor
final class Batch1CopyComposerThinkingTests: XCTestCase {
    func testClipboardFeedbackStripsInvisibleArtifacts() {
        let dirty = "Hello\u{200B} Clio\u{FEFF}\u{00A0}0.38"
        XCTAssertEqual(ClipboardFeedback.cleanedText(dirty), "Hello Clio\u{00A0}0.38")
        XCTAssertEqual(ClipboardFeedback.cleanedText(dirty, normalizeSpaces: true), "Hello Clio 0.38")
    }

    func testFloatingToastOverlayExemptsEditAndContextMenusButBlocksAlerts() {
        XCTAssertTrue(FloatingToastWindowFilter.isExemptOverlayWindowClassName("UIRemoteKeyboardWindow"))
        XCTAssertTrue(FloatingToastWindowFilter.isExemptOverlayWindowClassName("UITextEffectsWindow"))
        XCTAssertTrue(FloatingToastWindowFilter.isExemptOverlayWindowClassName("_UIContextMenuContainerWindow"))
        XCTAssertTrue(FloatingToastWindowFilter.isExemptOverlayWindowClassName("_UIEditMenuOverlayWindow"))
        XCTAssertTrue(FloatingToastWindowFilter.isExemptOverlayWindowClassName("UIPopoverPresentationWindow"))
        XCTAssertFalse(FloatingToastWindowFilter.isExemptOverlayWindowClassName("_UIAlertControllerShimPresenterWindow"))
        XCTAssertFalse(FloatingToastWindowFilter.isExemptOverlayWindowClassName("UIAlertWindow"))
    }

    func testScrollLockingCollectionViewSuppressesImplicitScrollRectToVisible() {
        let layout = UICollectionViewFlowLayout()
        let collection = ChatScrollLockingCollectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), collectionViewLayout: layout)
        collection.contentSize = CGSize(width: 390, height: 3000)
        collection.contentOffset = CGPoint(x: 0, y: 1200)
        collection.suppressImplicitScrollToVisible = true

        collection.scrollRectToVisible(CGRect(x: 0, y: 100, width: 390, height: 40), animated: false)
        XCTAssertEqual(collection.contentOffset.y, 1200, accuracy: 0.5)
    }

    func testComposerLayoutMathGrowsFromOneToSixLinesThenScrolls() {
        let oneLine = ChatComposerLayoutMath.resolvedHeight(
            fittingHeight: 34,
            lineHeight: 20,
            verticalInset: 14,
            minHeight: 36,
            maxLines: 6
        )
        XCTAssertEqual(oneLine.height, 36)
        XCTAssertFalse(oneLine.scrollable)

        let fourLines = ChatComposerLayoutMath.resolvedHeight(
            fittingHeight: 94,
            lineHeight: 20,
            verticalInset: 14,
            minHeight: 36,
            maxLines: 6
        )
        XCTAssertEqual(fourLines.height, 94)
        XCTAssertFalse(fourLines.scrollable)

        let eightLines = ChatComposerLayoutMath.resolvedHeight(
            fittingHeight: 174,
            lineHeight: 20,
            verticalInset: 14,
            minHeight: 36,
            maxLines: 6
        )
        XCTAssertEqual(eightLines.height, 134)
        XCTAssertTrue(eightLines.scrollable)
    }

    func testThinkingSliderProjectsRequestFulfillment() {
        let stops: [ThinkingSelection] = [.inheritDefault, .effort("low"), .effort("high")]
        let alias = ThinkingSliderModel(
            offeredSelections: stops, savedSelection: .effort("medium"),
            fulfillment: .fulfilled(effective: .effort("high", budget: 1024), migratedFrom: .effort("medium"), note: nil)
        )
        XCTAssertTrue(alias.isCurrent(.effort("high")))
        XCTAssertEqual(alias.savedSelection, .effort("medium"))
        let fallback = ThinkingSliderModel(
            offeredSelections: stops, savedSelection: .effort("max"),
            fulfillment: .unfulfilledSelection(requested: .effort("max"), reason: "")
        )
        XCTAssertTrue(fallback.defaultFallback)
        XCTAssertNil(fallback.activeIndex)
        let blocked = ThinkingSliderModel(
            offeredSelections: stops, savedSelection: .explicitOff,
            fulfillment: .unfulfilledExplicitOff(reason: "")
        )
        XCTAssertTrue(blocked.blockedOff)
        XCTAssertFalse(blocked.defaultFallback)
        XCTAssertNil(blocked.activeIndex)
    }

    func testThinkingSliderModelSeparatesDefaultResetAndMatchesModelStopCounts() {
        // DeepSeek V4 Flash: 4 real stops (off, low, high, max) + inheritDefault reset
        let deepseekOffered: [ThinkingSelection] = [.inheritDefault, .explicitOff, .effort("low"), .effort("high"), .effort("max")]
        let defaultModel = ThinkingSliderModel(offeredSelections: deepseekOffered, savedSelection: .inheritDefault)
        XCTAssertEqual(defaultModel.stops.count, 4)
        XCTAssertNil(defaultModel.activeIndex)
        XCTAssertTrue(defaultModel.isDefault)
        XCTAssertFalse(defaultModel.canResetToDefault)

        let highModel = ThinkingSliderModel(offeredSelections: deepseekOffered, savedSelection: .effort("high"))
        XCTAssertEqual(highModel.activeIndex, 2)
        XCTAssertTrue(highModel.canResetToDefault)
        XCTAssertFalse(highModel.isUnfulfilled)

        // Unfulfilled selection (e.g. saved "medium" when switching to DeepSeek V4 Flash)
        let unfulfilled = ThinkingSliderModel(offeredSelections: deepseekOffered, savedSelection: .effort("medium"))
        XCTAssertTrue(unfulfilled.isUnfulfilled)
        XCTAssertNil(unfulfilled.activeIndex)
        XCTAssertTrue(unfulfilled.canResetToDefault)

        // Non-thinking model (only .inheritDefault)
        let nonThinking = ThinkingSliderModel(offeredSelections: [.inheritDefault], savedSelection: .inheritDefault)
        XCTAssertFalse(nonThinking.hasAdjustableStops)

        // Detent snapping math
        XCTAssertEqual(ThinkingSliderModel.stopIndex(forNormalizedX: 0.0, count: 4), 0)
        XCTAssertEqual(ThinkingSliderModel.stopIndex(forNormalizedX: 0.34, count: 4), 1)
        XCTAssertEqual(ThinkingSliderModel.stopIndex(forNormalizedX: 0.67, count: 4), 2)
        XCTAssertEqual(ThinkingSliderModel.stopIndex(forNormalizedX: 1.0, count: 4), 3)
    }

    func testMainstreamThinkingTitlesAndDisableProbeStyleOrdering() {
        XCTAssertEqual(ThinkingSelection.inheritDefault.title, "默认")
        XCTAssertEqual(ThinkingSelection.explicitOff.title, "关闭")
        XCTAssertEqual(ThinkingSelection.effort("minimal").title, "极低")
        XCTAssertEqual(ThinkingSelection.effort("low").title, "低")
        XCTAssertEqual(ThinkingSelection.effort("medium").title, "中")
        XCTAssertEqual(ThinkingSelection.effort("high").title, "高")
        XCTAssertEqual(ThinkingSelection.effort("xhigh").title, "极高")
        XCTAssertEqual(ThinkingSelection.effort("max").title, "最高")

        let relay = Endpoint(id: "relay", name: "Relay", kind: .openai, baseURL: "https://relay.example.com/v1", models: ["deepseek-v4.1-flash"])
        let dsStyles = TeamModel.candidateDisableStyles(for: relay, model: "deepseek-v4.1-flash")
        XCTAssertEqual(dsStyles.first, .effort)
        XCTAssertTrue(dsStyles.contains(.deepseek))
        XCTAssertTrue(dsStyles.contains(.qwen))

        let qwenStyles = TeamModel.candidateDisableStyles(for: relay, model: "qwen3-235b")
        XCTAssertTrue(qwenStyles.contains(.qwen))
        XCTAssertTrue(qwenStyles.contains(.effort))

        // DeepSeek official V3.2 and Anthropic-compat endpoints support explicitOff out of the box
        let dsKey = EndpointContractKey(origin: "https://api.deepseek.com", protocolKind: "anthropic", route: "/v1/messages", modelID: "deepseek-v3.2")
        let dsContract = ThinkingRuleResolver.contract(for: dsKey, style: nil)
        XCTAssertTrue(dsContract.canExplicitlyDisable)
        XCTAssertTrue(dsContract.offeredSelections.contains(.explicitOff))

        // DeepSeek Flash never offers 「中」 ("medium") — strictly off / low / high / max.
        XCTAssertEqual(ThinkingStyle.deepseek.levels(thinks: true), [.auto, .off, .low, .high, .max])
        let dsFlashKey = EndpointContractKey(origin: "https://api.deepseek.com", protocolKind: "openai", route: "/v1/chat/completions", modelID: "deepseek-v4.1-flash")
        let dsFlashContract = ThinkingRuleResolver.contract(for: dsFlashKey, style: .deepseek)
        XCTAssertEqual(
            dsFlashContract.offeredSelections,
            [.inheritDefault, .explicitOff, .effort("low"), .effort("high"), .effort("max")]
        )

        // Probed efforts on a DeepSeek relay never inject "medium" into saved ManualThinkingRule.
        let relayKey = EndpointContractKey(origin: "https://relay.example.com", protocolKind: "openai", route: "/v1/chat/completions", modelID: "deepseek-v4.1-flash")
        let relayContract = ThinkingRuleResolver.contract(for: relayKey, style: nil)
        let resolvedEfforts = TeamModel.resolvedProbedEfforts(
            probed: ["low", "medium", "high", "max"],
            existingContract: relayContract,
            wireStyle: .deepseek,
            model: "deepseek-v4.1-flash"
        )
        XCTAssertEqual(resolvedEfforts, ["low", "high", "max"])
    }

    func testSSHToolsAlwaysRegisteredAndSecretEnvRequiresForcedApproval() {
        let sshTools = Hills.shared.sshTools()
        let names = Set(sshTools.map(\.spec.name))
        XCTAssertTrue(names.contains("ssh_run"), "ssh_run must stay registered even before hosts exist so same-turn ssh_add_host works immediately")
        XCTAssertTrue(names.contains("ssh_job_start"))
        XCTAssertTrue(names.contains("ssh_job_check"))
        XCTAssertTrue(names.contains("ssh_job_stop"))

        let sshRun = sshTools.first { $0.spec.name == "ssh_run" }
        XCTAssertNotNil(sshRun)
        // Normal ssh_run without secret_env delegates to Grant policy (nil tool-level forced ask).
        XCTAssertNil(sshRun?.approval(for: .object(["host": .string("极空间NAS"), "command": .string("hostname")])))

        // ssh_run with secret_env MUST emit a forced approval card displaying command and target.
        let secretAsk = sshRun?.approval(for: .object([
            "host": .string("极空间NAS"),
            "command": .string("echo ok"),
            "secret_env": .object(["NAS_PASS": .string("2049974d")]),
        ]))
        XCTAssertEqual(secretAsk?.forced, true)
        XCTAssertEqual(secretAsk?.code, "echo ok")

        // Vault disabled refuses resolution cleanly.
        let denied = Secrets.resolveCommandSecretEnv(.object(["NAS_PASS": .string("2049974d")]), vaultAllowed: { false })
        if case .success = denied {
            XCTFail("Expected vault-disabled refusal")
        }
    }
}
