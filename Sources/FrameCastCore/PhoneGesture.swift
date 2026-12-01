import Foundation

/// One event of a synthesized trackpad scroll. iPhone Mirroring ignores bare scroll-wheel events
/// and only accepts continuous scrolls that carry gesture phases.
public struct ScrollEvent: Equatable, Sendable {
    public var vertical: Int32
    public var scrollPhase: Int64
    public var momentumPhase: Int64
}

public enum ScrollPlan {
    static let phaseBegan: Int64 = 1
    static let phaseChanged: Int64 = 2
    static let phaseEnded: Int64 = 4
    public static let phaseMayBegin: Int64 = 128
    static let momentumBegin: Int64 = 1
    static let momentumContinue: Int64 = 2
    static let momentumEnd: Int64 = 3

    /// Wheel units per display point of travel, measured against the live window.
    static let unitsPerPoint = 3.0
    public static let frameSeconds = 0.016
    /// Mean speed in points per second above which the finger is still moving when it lifts.
    static let flickSpeed = 500.0

    /// The whole gesture, built before anything is posted: a sequence cut short leaves iOS
    /// tracking a finger that never lifted, and then it drops all further input.
    public static func events(deltaY: Double, seconds: Double) -> [ScrollEvent] {
        let frames = max(5, Int((seconds / frameSeconds).rounded()))
        let flick = seconds > 0 && abs(deltaY) / seconds >= flickSpeed
        // A flick is still moving at the lift, so it accelerates; a drag eases to a stop.
        let position: (Double) -> Double = flick ? { $0 * $0 } : { $0 * $0 * (3 - 2 * $0) }
        let contact = flick ? 0.6 : 1.0
        var result = [ScrollEvent(vertical: 0, scrollPhase: phaseMayBegin, momentumPhase: 0)]
        var last = 0
        func step(_ fraction: Double) -> Int32 {
            let target = Int((deltaY * unitsPerPoint * fraction).rounded())
            defer { last = target }
            return Int32(target - last)
        }
        for frame in 1...frames {
            result.append(ScrollEvent(vertical: step(position(Double(frame) / Double(frames)) * contact),
                                      scrollPhase: frame == 1 ? phaseBegan : phaseChanged, momentumPhase: 0))
        }
        result.append(ScrollEvent(vertical: 0, scrollPhase: phaseEnded, momentumPhase: 0))
        guard flick else { return result }
        let coast = 30
        for frame in 1...coast {
            let progress = Double(frame) / Double(coast)
            result.append(ScrollEvent(vertical: step(contact + (1 - contact) * (1 - pow(1 - progress, 3))), scrollPhase: 0,
                                      momentumPhase: frame == 1 ? momentumBegin : momentumContinue))
        }
        result.append(ScrollEvent(vertical: 0, scrollPhase: 0, momentumPhase: momentumEnd))
        return result
    }
}

/// US keyboard codes. iOS turns physical keys into characters with its own keyboard layout, and
/// iPhone Mirroring only accepts key events, not text.
public enum KeyMap {
    public struct Press: Equatable, Sendable {
        public var code: UInt16
        public var shift: Bool
    }

    public static let named: [String: UInt16] = [
        "return": 36, "tab": 48, "space": 49, "delete": 51,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    private static let plain: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
        "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
        "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
        ".": 47, "`": 50, " ": 49, "\n": 36, "\t": 48,
    ]

    private static let shifted: [Character: Character] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".",
        "?": "/", "~": "`",
    ]

    public static func press(for character: Character) -> Press? {
        if let code = plain[character] { return Press(code: code, shift: false) }
        if let base = shifted[character], let code = plain[base] { return Press(code: code, shift: true) }
        if character.isUppercase, let lower = character.lowercased().first, let code = plain[lower] {
            return Press(code: code, shift: true)
        }
        return nil
    }
}
