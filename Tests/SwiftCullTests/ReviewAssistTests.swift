import CoreGraphics
import Foundation
import Testing
@testable import SwiftCullKit

@Test func reviewAssistClippingThresholds() {
    #expect(ReviewAssistClassifier.clipping(red: 0.995, green: 0.0, blue: 0.0) == .highlight)
    #expect(ReviewAssistClassifier.clipping(red: 0.0, green: 0.995, blue: 0.0) == .highlight)
    #expect(ReviewAssistClassifier.clipping(red: 0.0, green: 0.0, blue: 0.995) == .highlight)
    #expect(ReviewAssistClassifier.clipping(red: 0.994, green: 0.2, blue: 0.2) == nil)

    // Crushed black requires every channel to be at or below the shadow threshold.
    #expect(ReviewAssistClassifier.clipping(red: 0.0, green: 0.0, blue: 0.0) == .shadow)
    #expect(ReviewAssistClassifier.clipping(red: 0.005, green: 0.005, blue: 0.005) == .shadow)
    #expect(ReviewAssistClassifier.clipping(red: 0.0, green: 0.006, blue: 0.0) == nil)
    // Saturated blue is never dead black even though red and green are zero.
    #expect(ReviewAssistClassifier.clipping(red: 0.0, green: 0.0, blue: 0.5) == nil)
    #expect(ReviewAssistClassifier.clipping(red: 0.0, green: 0.0, blue: 1.0) == .highlight)
}

@Test func reviewAssistPeakingThresholdsAreMonotonic() {
    #expect(PeakingSensitivity.low.threshold > PeakingSensitivity.medium.threshold)
    #expect(PeakingSensitivity.medium.threshold > PeakingSensitivity.high.threshold)
    #expect(PeakingSensitivity(rawValue: "medium")?.threshold == PeakingSensitivity.medium.threshold)
    #expect(PeakingColor.cyan.rgb == SIMD3<Float>(0, 1, 1))
    #expect(ReviewAssistClassifier.normalizedMagnitude(gx: 4, gy: 0) == 1)
    #expect(ReviewAssistClassifier.luminance(red: 1, green: 1, blue: 1) == 1)

    let sharpEdge: Float = 1.0
    #expect(ReviewAssistClassifier.detectsPeaking(magnitude: sharpEdge, sensitivity: .low))
    #expect(ReviewAssistClassifier.detectsPeaking(magnitude: sharpEdge, sensitivity: .medium))
    #expect(ReviewAssistClassifier.detectsPeaking(magnitude: sharpEdge, sensitivity: .high))

    let mildNoise: Float = 0.16
    #expect(!ReviewAssistClassifier.detectsPeaking(magnitude: mildNoise, sensitivity: .low))
    #expect(!ReviewAssistClassifier.detectsPeaking(magnitude: mildNoise, sensitivity: .medium))
    #expect(ReviewAssistClassifier.detectsPeaking(magnitude: mildNoise, sensitivity: .high))
}

@Test func reviewAssistStateTogglesAndPersists() {
    let name = "SwiftCullReviewAssist-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }

    var state = ReviewAssistState(defaults: defaults)
    #expect(state == ReviewAssistState())
    #expect(!state.isActive)
    #expect(state.sensitivity == .medium)
    #expect(state.peakColor == .cyan)

    state.toggle(.clippingWarning)
    #expect(state.clippingWarning && !state.focusPeaking)
    #expect(state.isActive)
    state.toggle(.focusPeaking)
    #expect(state.clippingWarning && state.focusPeaking)
    state.toggle(.clippingWarning)
    #expect(!state.clippingWarning && state.focusPeaking)

    state.sensitivity = .high
    state.peakColor = .green
    state.save(to: defaults)
    let restored = ReviewAssistState(defaults: defaults)
    #expect(restored == state)

    ReviewAssistState.toggle(.clippingWarning, defaults: defaults)
    #expect(ReviewAssistState(defaults: defaults).clippingWarning)
    ReviewAssistState.toggle(.clippingWarning, defaults: defaults)
    #expect(!ReviewAssistState(defaults: defaults).clippingWarning)

    defaults.set("invalid", forKey: ReviewAssistKeys.sensitivity)
    defaults.set("invalid", forKey: ReviewAssistKeys.peakColor)
    let fallback = ReviewAssistState(defaults: defaults)
    #expect(fallback.sensitivity == .medium)
    #expect(fallback.peakColor == .cyan)
}

@Test func reviewAssistShortcutsRespectTextInputAndModifiers() {
    var key = ReviewAssistShortcut.Key(characters: "j")
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == .clippingWarning)
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: true, isModal: false) == nil)
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: true) == nil)

    key.command = true
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)
    key.command = false
    key.option = true
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)
    key.option = false
    key.shift = true
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)
    key.shift = false
    key.isRepeat = true
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)

    key = ReviewAssistShortcut.Key(characters: "k")
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == .focusPeaking)
    key.isRepeat = true
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)
    key = ReviewAssistShortcut.Key(characters: "p")
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)
    key = ReviewAssistShortcut.Key(characters: "jk")
    #expect(ReviewAssistShortcut.command(for: key, isTextInput: false, isModal: false) == nil)
}

@Test func reviewAssistTransformOrientationsMatchDisplayMapping() {
    var transform = PhotoTransform()
    #expect(transform.orientation == .up)
    transform.apply(.rotate)
    #expect(transform.orientation == .right)
    transform.apply(.rotate)
    #expect(transform.orientation == .down)
    transform.apply(.rotate)
    #expect(transform.orientation == .left)
    transform.apply(.rotate)
    #expect(transform.orientation == .up)

    var mirrored = PhotoTransform()
    mirrored.apply(.horizontal)
    #expect(mirrored.orientation == .upMirrored)
    mirrored.apply(.rotate)
    #expect(mirrored.orientation == .rightMirrored)
    mirrored.apply(.rotate)
    #expect(mirrored.orientation == .downMirrored)
    mirrored.apply(.rotate)
    #expect(mirrored.orientation == .leftMirrored)
}
