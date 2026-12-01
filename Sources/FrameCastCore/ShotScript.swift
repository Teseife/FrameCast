import CoreGraphics
import Foundation

/// Where on the phone a step acts: on-screen text, or a point in 0...1 screen coordinates, y down.
public enum ShotTarget: Equatable, Sendable {
    case text(String, occurrence: Int)
    case point(CGPoint)
}

public enum SwipeDirection: String, Equatable, Sendable {
    case up, down, left, right

    /// Finger travel in 0...1 screen coordinates, centred on the screen.
    public func path(distance: Double) -> (from: CGPoint, to: CGPoint) {
        let half = distance / 2
        switch self {
        case .up: return (CGPoint(x: 0.5, y: 0.5 + half), CGPoint(x: 0.5, y: 0.5 - half))
        case .down: return (CGPoint(x: 0.5, y: 0.5 - half), CGPoint(x: 0.5, y: 0.5 + half))
        case .left: return (CGPoint(x: 0.5 + half, y: 0.5), CGPoint(x: 0.5 - half, y: 0.5))
        case .right: return (CGPoint(x: 0.5 - half, y: 0.5), CGPoint(x: 0.5 + half, y: 0.5))
        }
    }
}

public enum ShotStep: Equatable, Sendable {
    case tap(ShotTarget)
    case longPress(ShotTarget, seconds: Double)
    case swipe(SwipeDirection, distance: Double, seconds: Double)
    case type(String)
    case key(String)
    case open(String)
    case home
    case appSwitcher
    case hold(seconds: Double)
    case waitFor(text: String, gone: Bool, timeout: Double)
    case camera(ShotCameraState, seconds: Double)
}

public struct ShotScriptError: LocalizedError, Equatable {
    public var message: String
    public var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

/// A take the agent wrote while exploring. FrameCast plays it at a human pace while recording,
/// so the time a model spends thinking never reaches the video.
public struct ShotScript: Equatable, Sendable {
    public var steps: [ShotStep]
    /// How far the camera pushes in on each tap. Nil leaves the camera alone.
    public var autoZoom: Double?

    public init(steps: [ShotStep], autoZoom: Double? = nil) {
        self.steps = steps
        self.autoZoom = autoZoom
    }

    public init(json: JSONValue) throws {
        guard let steps = json["steps"]?.array, !steps.isEmpty else {
            throw ShotScriptError("A shot script needs a non-empty \"steps\" list.")
        }
        if let zoom = json["autoZoom"] {
            guard let value = zoom.number, ShotCameraState.zoomRange.contains(value) else {
                throw ShotScriptError("\"autoZoom\" must be a number from 1 to 4.")
            }
            autoZoom = value
        }
        self.steps = try steps.enumerated().map { index, step in
            do {
                return try Self.parse(step)
            } catch let error as ShotScriptError {
                throw ShotScriptError("Step \(index + 1): \(error.message)")
            }
        }
    }

    private static func parse(_ json: JSONValue) throws -> ShotStep {
        guard let object = json.object, object.count == 1, let (action, value) = object.first else {
            throw ShotScriptError("each step is an object with one action, such as {\"tap\": \"Done\"}.")
        }
        switch action {
        case "tap":
            return .tap(try target(value))
        case "longPress":
            return .longPress(try target(value), seconds: value["seconds"]?.number ?? 1)
        case "swipe":
            let direction = value.string ?? value["direction"]?.string ?? ""
            guard let parsed = SwipeDirection(rawValue: direction) else {
                throw ShotScriptError("swipe needs a direction: up, down, left or right.")
            }
            let distance = value["distance"]?.number ?? 0.5
            guard (0.05...0.95).contains(distance) else {
                throw ShotScriptError("swipe distance is a fraction of the screen, from 0.05 to 0.95.")
            }
            return .swipe(parsed, distance: distance, seconds: value["seconds"]?.number ?? 0.5)
        case "type":
            guard let text = value.string, !text.isEmpty else { throw ShotScriptError("type needs text.") }
            return .type(text)
        case "key":
            guard let name = value.string, KeyMap.named[name] != nil else {
                throw ShotScriptError("unknown key. Use one of: \(KeyMap.named.keys.sorted().joined(separator: ", ")).")
            }
            return .key(name)
        case "open":
            guard let name = value.string, !name.isEmpty else { throw ShotScriptError("open needs an app name.") }
            return .open(name)
        case "home":
            return .home
        case "appSwitcher":
            return .appSwitcher
        case "hold":
            guard let seconds = value.number ?? value["seconds"]?.number, (0...30).contains(seconds) else {
                throw ShotScriptError("hold needs a number of seconds, up to 30.")
            }
            return .hold(seconds: seconds)
        case "waitFor":
            guard let text = value.string ?? value["text"]?.string, !text.isEmpty else {
                throw ShotScriptError("waitFor needs text to look for.")
            }
            return .waitFor(text: text, gone: value["gone"]?.bool ?? false, timeout: value["timeout"]?.number ?? 10)
        case "camera":
            return try camera(value)
        default:
            throw ShotScriptError("unknown action \"\(action)\".")
        }
    }

    private static func target(_ json: JSONValue) throws -> ShotTarget {
        if let text = json.string ?? json["text"]?.string, !text.isEmpty {
            return .text(text, occurrence: Int(json["occurrence"]?.number ?? 1))
        }
        if let x = json["x"]?.number, let y = json["y"]?.number, (0...1).contains(x), (0...1).contains(y) {
            return .point(CGPoint(x: x, y: y))
        }
        throw ShotScriptError("a target is text, or x and y from 0 to 1.")
    }

    private static func camera(_ json: JSONValue) throws -> ShotStep {
        if json.string == "fit" { return .camera(.fit, seconds: 0.6) }
        guard let zoom = json["zoom"]?.number, ShotCameraState.zoomRange.contains(zoom) else {
            throw ShotScriptError("camera is \"fit\", or a zoom from 1 to 4 with optional x and y.")
        }
        let x = json["x"]?.number ?? 0.5, y = json["y"]?.number ?? 0.5
        guard (0...1).contains(x), (0...1).contains(y) else {
            throw ShotScriptError("camera x and y run from 0 to 1.")
        }
        return .camera(ShotCameraState(zoom: zoom, focus: CGPoint(x: x, y: y)), seconds: json["seconds"]?.number ?? 0.6)
    }
}
