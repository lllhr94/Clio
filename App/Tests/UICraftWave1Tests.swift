@testable import Clio
import Foundation
import UIKit
import XCTest

@MainActor
final class UICraftWave1Tests: XCTestCase {
    func testClipboardFeedbackPasteboardOptionsForPrivacyAndExpiry() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        let plain = ClipboardFeedback.pasteboardOptions(localOnly: false, expireAfter: nil, now: now)
        XCTAssertTrue(plain.isEmpty)

        let localOnly = ClipboardFeedback.pasteboardOptions(localOnly: true, expireAfter: nil, now: now)
        XCTAssertEqual(localOnly[.localOnly] as? Bool, true)
        XCTAssertNil(localOnly[.expirationDate])

        let expiring = ClipboardFeedback.pasteboardOptions(localOnly: true, expireAfter: 90, now: now)
        XCTAssertEqual(expiring[.localOnly] as? Bool, true)
        XCTAssertEqual((expiring[.expirationDate] as? Date)?.timeIntervalSince1970 ?? 0, 1_700_000_090, accuracy: 0.001)

        let nonPositive = ClipboardFeedback.pasteboardOptions(localOnly: false, expireAfter: 0, now: now)
        XCTAssertTrue(nonPositive.isEmpty)
    }

    func testToastSwipePolicyEnforcesDownwardDismissAndUpwardRubberBand() {
        // Downward drag tracks 1:1 and dismisses on distance or flick velocity.
        XCTAssertEqual(ToastSwipePolicy.visualOffset(forTranslationY: 24), 24, accuracy: 0.001)
        XCTAssertTrue(ToastSwipePolicy.shouldDismiss(translationY: 20, predictedEndTranslationY: 22))
        XCTAssertTrue(ToastSwipePolicy.shouldDismiss(translationY: 8, predictedEndTranslationY: 52))
        XCTAssertFalse(ToastSwipePolicy.shouldDismiss(translationY: 10, predictedEndTranslationY: 18))

        // Upward drag applies progressive rubber-band damping and NEVER dismisses.
        let upSmall = ToastSwipePolicy.visualOffset(forTranslationY: -20)
        let upLarge = ToastSwipePolicy.visualOffset(forTranslationY: -200)
        XCTAssertLessThan(upSmall, 0)
        XCTAssertGreaterThan(upSmall, -20)
        XCTAssertLessThan(upLarge, upSmall)
        XCTAssertGreaterThan(upLarge, -48) // bounded asymptotically by dimension=48

        XCTAssertFalse(ToastSwipePolicy.shouldDismiss(translationY: -25, predictedEndTranslationY: -120))
        XCTAssertFalse(ToastSwipePolicy.shouldDismiss(translationY: -80, predictedEndTranslationY: -300))
    }

    func testToastTimerPolicyPreservesBriefBackgroundAndExpiresStaleToasts() {
        // Brief app switch (< 15s) keeps undo window with at least resumeGraceDuration.
        let brief = ToastTimerPolicy.remainingAfterBackground(
            remainingBeforePause: 0.5,
            backgroundElapsed: 4.0,
            isLoading: false
        )
        XCTAssertEqual(brief, ToastTimerPolicy.resumeGraceDuration, accuracy: 0.001)

        let briefLonger = ToastTimerPolicy.remainingAfterBackground(
            remainingBeforePause: 4.2,
            backgroundElapsed: 6.0,
            isLoading: false
        )
        XCTAssertEqual(briefLonger, 4.2, accuracy: 0.001)

        // Long background (>= 15s) expires stale regular/undo toast immediately on return.
        let stale = ToastTimerPolicy.remainingAfterBackground(
            remainingBeforePause: 4.5,
            backgroundElapsed: 16.0,
            isLoading: false
        )
        XCTAssertEqual(stale, 0, accuracy: 0.001)

        // Active loading toast counts down against its bounded safety timeout.
        let stillLoading = ToastTimerPolicy.remainingAfterBackground(
            remainingBeforePause: 60.0,
            backgroundElapsed: 20.0,
            isLoading: true
        )
        XCTAssertEqual(stillLoading, 40.0, accuracy: 0.001)

        let expiredLoading = ToastTimerPolicy.remainingAfterBackground(
            remainingBeforePause: 10.0,
            backgroundElapsed: 20.0,
            isLoading: true
        )
        XCTAssertEqual(expiredLoading, 0, accuracy: 0.001)
    }

    func testToastCenterPromiseMorphPreservesIdentityAndExpiresStaleOnForegroundReturn() {
        let center = ToastCenter.shared
        let key = "test-wave1-morph-\(UUID().uuidString)"
        defer { center.dismiss(dedupeKey: key) }

        center.showProgress("正在处理…", dedupeKey: key, maxDuration: 30)
        guard let initial = center.items.first(where: { $0.dedupeKey == key }) else {
            return XCTFail("Expected progress toast to be visible")
        }
        XCTAssertTrue(initial.isLoading)

        center.resolveProgress(dedupeKey: key, message: "处理完成", symbol: "checkmark.circle.fill", tint: Ink.ok, duration: 5.0)
        guard let morphed = center.items.first(where: { $0.dedupeKey == key }) else {
            return XCTFail("Expected morphed toast to remain visible")
        }
        XCTAssertEqual(morphed.id, initial.id, "Promise morph should keep the same ToastItem id in place")
        XCTAssertFalse(morphed.isLoading)
        XCTAssertEqual(morphed.message, "处理完成")

        let t0 = Date(timeIntervalSince1970: 1_700_001_000)
        center.handleAppWillResignActive(now: t0)
        center.handleAppDidBecomeActive(now: t0.addingTimeInterval(20))
        XCTAssertNil(center.items.first(where: { $0.dedupeKey == key }), "Stale non-loading toast should clear after 20s background")
    }

    func testToastCenterTriggerActionKeepsMorphedPillAndDismissesPlainUndo() {
        let center = ToastCenter.shared
        let morphKey = "test-wave1-action-morph-\(UUID().uuidString)"
        let undoKey = "test-wave1-action-undo-\(UUID().uuidString)"
        defer {
            center.dismiss(dedupeKey: morphKey)
            center.dismiss(dedupeKey: undoKey)
        }

        // 1. An action that morphs the pill in place must NOT be immediately dismissed.
        center.show("失败", symbol: "exclamationmark.circle", tint: Ink.warn, actionTitle: "重试", dedupeKey: morphKey, duration: 5) {
            ToastCenter.shared.showProgress("重试中…", dedupeKey: morphKey)
        }
        guard let failPill = center.items.first(where: { $0.dedupeKey == morphKey }) else {
            return XCTFail("Expected failure pill")
        }
        center.triggerAction(for: failPill.id)
        guard let liveProgress = center.items.first(where: { $0.dedupeKey == morphKey }) else {
            return XCTFail("In-place morphed progress pill must remain visible after action")
        }
        XCTAssertEqual(liveProgress.id, failPill.id)
        XCTAssertTrue(liveProgress.isLoading)

        // 2. A plain undo action that does not morph the pill dismisses it immediately.
        var restored = false
        center.show("已删除", symbol: "trash", actionTitle: "撤销", dedupeKey: undoKey, duration: 5) {
            restored = true
        }
        guard let undoPill = center.items.first(where: { $0.dedupeKey == undoKey }) else {
            return XCTFail("Expected undo pill")
        }
        center.triggerAction(for: undoPill.id)
        XCTAssertTrue(restored)
        XCTAssertNil(center.items.first(where: { $0.dedupeKey == undoKey }))
    }

    func testInkEasedFadeOpacitiesAreMonotonicAndSmoothAtEnds() {
        let asc = Ink.easedFadeOpacities(from: 0, to: 1, sampleCount: 6)
        XCTAssertEqual(asc.count, 6)
        XCTAssertEqual(asc.first?.location ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(asc.first?.opacity ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(asc.last?.location ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(asc.last?.opacity ?? -1, 1, accuracy: 0.001)
        // Smoothstep eases out of 0 slower than linear (at t=0.2, 3*0.04 - 2*0.008 = 0.104 < 0.2).
        XCTAssertLessThan(asc[1].opacity, 0.2)
        for i in 1..<asc.count {
            XCTAssertGreaterThan(asc[i].opacity, asc[i - 1].opacity)
        }

        let desc = Ink.easedFadeOpacities(from: 1, to: 0, sampleCount: 6)
        XCTAssertEqual(desc.first?.opacity ?? -1, 1, accuracy: 0.001)
        XCTAssertEqual(desc.last?.opacity ?? -1, 0, accuracy: 0.001)
        for i in 1..<desc.count {
            XCTAssertLessThan(desc[i].opacity, desc[i - 1].opacity)
        }
    }

    func testPromptLibraryDeleteAndRestoreUndoIsExactAndIdempotent() {
        let library = PromptLibrary.shared
        guard let created = library.add(title: "Wave1 临时提示词", body: "请检查这份改动。") else {
            return XCTFail("Expected prompt creation to succeed")
        }
        defer { _ = library.delete(id: created.id) }

        let indexBefore = library.prompts.firstIndex(where: { $0.id == created.id })
        XCTAssertEqual(indexBefore, 0)

        guard let snapshot = library.delete(id: created.id) else {
            return XCTFail("Expected delete to return undo snapshot")
        }
        XCTAssertEqual(snapshot.item, created)
        XCTAssertEqual(snapshot.index, 0)
        XCTAssertFalse(library.prompts.contains(where: { $0.id == created.id }))

        XCTAssertTrue(library.restore(snapshot))
        XCTAssertEqual(library.prompts.first?.id, created.id)
        // Restoring twice must be idempotent and never duplicate.
        XCTAssertFalse(library.restore(snapshot))
        XCTAssertEqual(library.prompts.filter { $0.id == created.id }.count, 1)
    }
}
