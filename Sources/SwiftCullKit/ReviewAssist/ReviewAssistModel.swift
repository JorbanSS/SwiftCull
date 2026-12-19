import AppKit
import CoreGraphics
import Foundation

enum ReviewAssistKeys {
    static let clippingWarning = "reviewAssistClippingWarning"
    static let focusPeaking = "reviewAssistFocusPeaking"
    static let sensitivity = "reviewAssistPeakingSensitivity"
    static let peakColor = "reviewAssistPeakingColor"
}

enum PeakingSensitivity: String, CaseIterable, Sendable {
    case low, medium, high

    var title: String {
        switch self {
        case .low: "低"
        case .medium: "中"
        case .high: "高"
        }
    }

    /// Normalized Sobel magnitude threshold (0...1 scale after /4 normalization).
    var threshold: Float {
        switch self {
        case .low: 0.32
        case .medium: 0.20
        case .high: 0.11
        }
    }
}

enum PeakingColor: String, CaseIterable, Sendable {
    case cyan, green, yellow

    var title: String {
        switch self {
        case .cyan: "青色"
        case .green: "亮绿"
        case .yellow: "黄色"
        }
    }

    var rgb: SIMD3<Float> {
        switch self {
        case .cyan: SIMD3(0.0, 1.0, 1.0)
        case .green: SIMD3(0.25, 1.0, 0.35)
        case .yellow: SIMD3(1.0, 0.92, 0.12)
        }
    }
}

enum ReviewAssistCommand: Equatable, Sendable {
    case clippingWarning
    case focusPeaking
}

struct ReviewAssistState: Equatable, Sendable {
    var clippingWarning = false
    var focusPeaking = false
    var sensitivity = PeakingSensitivity.medium
    var peakColor = PeakingColor.cyan

    var isActive: Bool { clippingWarning || focusPeaking }

    init(clippingWarning: Bool = false, focusPeaking: Bool = false,
         sensitivity: PeakingSensitivity = .medium, peakColor: PeakingColor = .cyan) {
        self.clippingWarning = clippingWarning
        self.focusPeaking = focusPeaking
        self.sensitivity = sensitivity
        self.peakColor = peakColor
    }

    init(defaults: UserDefaults) {
        clippingWarning = defaults.bool(forKey: ReviewAssistKeys.clippingWarning)
        focusPeaking = defaults.bool(forKey: ReviewAssistKeys.focusPeaking)
        sensitivity = PeakingSensitivity(rawValue: defaults.string(forKey: ReviewAssistKeys.sensitivity) ?? "")
            ?? .medium
        peakColor = PeakingColor(rawValue: defaults.string(forKey: ReviewAssistKeys.peakColor) ?? "")
            ?? .cyan
    }

    func save(to defaults: UserDefaults) {
        defaults.set(clippingWarning, forKey: ReviewAssistKeys.clippingWarning)
        defaults.set(focusPeaking, forKey: ReviewAssistKeys.focusPeaking)
        defaults.set(sensitivity.rawValue, forKey: ReviewAssistKeys.sensitivity)
        defaults.set(peakColor.rawValue, forKey: ReviewAssistKeys.peakColor)
    }

    mutating func toggle(_ command: ReviewAssistCommand) {
        switch command {
        case .clippingWarning: clippingWarning.toggle()
        case .focusPeaking: focusPeaking.toggle()
        }
    }

    static func toggle(_ command: ReviewAssistCommand, defaults: UserDefaults = .standard) {
        var state = ReviewAssistState(defaults: defaults)
        state.toggle(command)
        state.save(to: defaults)
    }
}

struct ReviewAssistConfiguration: Equatable, Sendable {
    let clippingWarning: Bool
    let focusPeaking: Bool
    let sensitivity: PeakingSensitivity
    let peakColor: PeakingColor
    let orientation: CGImagePropertyOrientation

    var isActive: Bool { clippingWarning || focusPeaking }
}

/// Single source of truth for clipping thresholds and the CPU reference math used by tests.
enum ReviewAssistClassifier {
    /// Same scale as the preview histogram: 8-bit sRGB values divided by 255.
    static let highlightThreshold: Float = 0.995
    static let shadowThreshold: Float = 0.005
    static let clippingAlpha: Float = 0.68
    static let peakingAlpha: Float = 0.92

    enum Clipping: Equatable, Sendable {
        case highlight, shadow
    }

    static func isHighlight(red: Float, green: Float, blue: Float) -> Bool {
        max(red, max(green, blue)) >= highlightThreshold
    }

    /// Require all three channels to be crushed so a saturated single channel is never treated as dead black.
    static func isShadow(red: Float, green: Float, blue: Float) -> Bool {
        red <= shadowThreshold && green <= shadowThreshold && blue <= shadowThreshold
    }

    static func clipping(red: Float, green: Float, blue: Float) -> Clipping? {
        if isHighlight(red: red, green: green, blue: blue) { return .highlight }
        if isShadow(red: red, green: green, blue: blue) { return .shadow }
        return nil
    }

    static func luminance(red: Float, green: Float, blue: Float) -> Float {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    /// Normalized Sobel magnitude from horizontal/vertical derivatives (matches the Metal shader's /4 scale).
    static func normalizedMagnitude(gx: Float, gy: Float) -> Float {
        sqrt(gx * gx + gy * gy) * 0.25
    }

    static func detectsPeaking(magnitude: Float, sensitivity: PeakingSensitivity) -> Bool {
        magnitude >= sensitivity.threshold
    }
}

/// Pure key mapping used by the AppKit monitor and unit tests.
enum ReviewAssistShortcut {
    enum Modifiers: Equatable, Sendable {
        case none
        case command, control, option, shift, other
    }

    struct Key: Equatable, Sendable {
        var characters: String?
        var command = false
        var control = false
        var option = false
        var shift = false
        var isRepeat = false
    }

    static func command(for key: Key, isTextInput: Bool, isModal: Bool) -> ReviewAssistCommand? {
        guard !isTextInput, !isModal, !key.isRepeat,
              !key.command, !key.control, !key.option, !key.shift,
              let value = key.characters?.lowercased(), value.count == 1 else { return nil }
        switch value {
        case "j": return .clippingWarning
        case "k": return .focusPeaking
        default: return nil
        }
    }
}

/// Synchronous text-focus flag shared by the menu validation and key monitor.
@MainActor @Observable
final class TextInputFocus {
    static let shared = TextInputFocus()

    private(set) var isActive = false

    func refresh() {
        isActive = Self.isEditing(NSApp.keyWindow?.firstResponder)
    }

    static func isEditing(_ responder: NSResponder?) -> Bool {
        if let textView = responder as? NSTextView { return textView.isEditable }
        if let textField = responder as? NSTextField { return textField.isEditable }
        return false
    }
}
