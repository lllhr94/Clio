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
}
