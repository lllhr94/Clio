@testable import Clio
import CoreGraphics
import XCTest

final class UICraftWave2Tests: XCTestCase {
    // MARK: - PetDragPhysics

    func testPetRubberBandIsIdentityInsideBoundsAndDampedOutside() {
        XCTAssertEqual(PetDragPhysics.rubberBanded(120, min: 40, max: 320), 120, accuracy: 0.001)
        XCTAssertEqual(PetDragPhysics.rubberBanded(40, min: 40, max: 320), 40, accuracy: 0.001)
        XCTAssertEqual(PetDragPhysics.rubberBanded(320, min: 40, max: 320), 320, accuracy: 0.001)

        let leftSmall = PetDragPhysics.rubberBanded(20, min: 40, max: 320, dimension: 44)
        let leftLarge = PetDragPhysics.rubberBanded(-200, min: 40, max: 320, dimension: 44)
        XCTAssertLessThan(leftSmall, 40)
        XCTAssertGreaterThan(leftSmall, 20)
        XCTAssertLessThan(leftLarge, leftSmall)
        XCTAssertGreaterThan(leftLarge, 40 - 44, "Overshoot must asymptotically stay within dimension")

        let rightSmall = PetDragPhysics.rubberBanded(340, min: 40, max: 320, dimension: 44)
        let rightLarge = PetDragPhysics.rubberBanded(700, min: 40, max: 320, dimension: 44)
        XCTAssertGreaterThan(rightSmall, 320)
        XCTAssertLessThan(rightSmall, 340)
        XCTAssertGreaterThan(rightLarge, rightSmall)
        XCTAssertLessThan(rightLarge, 320 + 44)
    }

    func testPetLiftHeightNeverExceedsMaxLiftAndRespectsBaseFloor() {
        XCTAssertEqual(PetDragPhysics.liftHeight(forTranslationY: 0), PetDragPhysics.baseLift, accuracy: 0.001)
        XCTAssertEqual(PetDragPhysics.liftHeight(forTranslationY: 40), PetDragPhysics.baseLift, accuracy: 0.001)

        let gentleUp = PetDragPhysics.liftHeight(forTranslationY: -20)
        let hardUp = PetDragPhysics.liftHeight(forTranslationY: -600)
        XCTAssertGreaterThan(gentleUp, PetDragPhysics.baseLift)
        XCTAssertGreaterThan(hardUp, gentleUp)
        XCTAssertLessThanOrEqual(hardUp, PetDragPhysics.maxLift)
    }

    func testPetReleaseSettlesWithinBoundsAndTriggersTouchdownExactlyOnce() {
        var state = PetDragPhysics.makeReleaseState(
            currentX: 20, // released in left rubber-band overshoot (minX = 40)
            velocityX: -600,
            currentLift: 18,
            velocityY: -100,
            minX: 40,
            maxX: 300
        )
        XCTAssertGreaterThanOrEqual(state.targetX, 40)
        XCTAssertLessThanOrEqual(state.targetX, 300)
        XCTAssertFalse(state.hasLanded)

        var touchdowns = 0
        var finished = false
        for _ in 0..<180 { // up to 1.5s at 120Hz
            let outcome = PetDragPhysics.step(state, dt: 1.0 / 120.0)
            state = outcome.state
            if outcome.didTouchdown { touchdowns += 1 }
            XCTAssertLessThanOrEqual(state.liftY, PetDragPhysics.maxLift + 0.001)
            XCTAssertGreaterThanOrEqual(state.liftY, 0)
            if outcome.isFinished {
                finished = true
                break
            }
        }

        XCTAssertTrue(finished, "Pet release physics should settle cleanly within 1.5s")
        XCTAssertEqual(touchdowns, 1, "Touchdown must fire exactly once on composer impact")
        XCTAssertEqual(state.x, state.targetX, accuracy: 0.001)
        XCTAssertEqual(state.liftY, 0, accuracy: 0.001)
        XCTAssertTrue(state.hasLanded)
    }

    func testPetVelocityProjectionClampsExtremeFling() {
        let rightTarget = PetDragPhysics.projectTargetX(currentX: 250, velocityX: 9000, minX: 40, maxX: 300)
        XCTAssertEqual(rightTarget, 300, accuracy: 0.001)

        let midTarget = PetDragPhysics.projectTargetX(currentX: 150, velocityX: 600, minX: 40, maxX: 300)
        XCTAssertGreaterThan(midTarget, 150)
        XCTAssertLessThan(midTarget, 220)
    }

    // MARK: - FallbackReorderMath

    func testFallbackReorderHysteresisPreventsOscillation() {
        let pitch: CGFloat = 64
        // Starting at slot 0, moving down 35pt (< 0.62 * 64 = 39.68pt) stays at 0.
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 0, totalDeltaY: 35, itemCount: 4, rowPitch: pitch),
            0
        )
        // Crossing threshold (42pt >= 39.68pt) advances to slot 1.
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 0, totalDeltaY: 42, itemCount: 4, rowPitch: pitch),
            1
        )
        // After advancing to slot 1, holding the finger at 42pt (or jittering slightly back to 30pt) MUST stay at slot 1.
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 1, totalDeltaY: 42, itemCount: 4, rowPitch: pitch),
            1
        )
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 1, totalDeltaY: 30, itemCount: 4, rowPitch: pitch),
            1
        )
        // Moving back up past 64 - 39.68 = 24.32pt returns cleanly to slot 0.
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 1, totalDeltaY: 20, itemCount: 4, rowPitch: pitch),
            0
        )
    }

    func testFallbackReorderFastMultiRowDragAndBounds() {
        let pitch: CGFloat = 64
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 0, totalDeltaY: 160, itemCount: 4, rowPitch: pitch),
            2
        )
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 0, currentIndex: 0, totalDeltaY: 900, itemCount: 4, rowPitch: pitch),
            3
        )
        XCTAssertEqual(
            FallbackReorderMath.targetIndex(initialIndex: 3, currentIndex: 3, totalDeltaY: -900, itemCount: 4, rowPitch: pitch),
            0
        )

        // Visual offset stays rubber-banded near top/bottom boundaries.
        let topOffset = FallbackReorderMath.visualOffsetY(
            initialIndex: 0,
            currentIndex: 0,
            totalDeltaY: -300,
            itemCount: 3,
            rowPitch: pitch,
            overshootLimit: 12
        )
        XCTAssertLessThan(topOffset, 0)
        XCTAssertGreaterThan(topOffset, -12)

        XCTAssertEqual(FallbackReorderMath.reordered(["A", "B", "C", "D"], from: 0, to: 2), ["B", "C", "A", "D"])
        XCTAssertEqual(FallbackReorderMath.reordered(["A", "B", "C", "D"], from: 3, to: 1), ["A", "D", "B", "C"])
    }

    // MARK: - DelayedLoadingPolicy

    func testDelayedLoadingSuppressesBriefSpikesAndShowsLongerWork() {
        XCTAssertFalse(DelayedLoadingPolicy.shouldShowIndicator(isActive: false, elapsed: 1.0))
        XCTAssertFalse(DelayedLoadingPolicy.shouldShowIndicator(isActive: true, elapsed: 0.0))
        XCTAssertFalse(DelayedLoadingPolicy.shouldShowIndicator(isActive: true, elapsed: 0.18))
        XCTAssertTrue(DelayedLoadingPolicy.shouldShowIndicator(isActive: true, elapsed: 0.22))
        XCTAssertTrue(DelayedLoadingPolicy.shouldShowIndicator(isActive: true, elapsed: 0.80))
    }
}
