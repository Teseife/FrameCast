import Foundation

/// Which agent tools may run for the kind FrameCast is showing. Tools never switch sources:
/// while an iPad is showing, agents get an explanation instead of taking over iPhone Mirroring.
public enum AgentRouting {
    private static let anyTime: Set<String> = ["phone_status", "review_video", "set_scene", "stop_recording"]

    public static func problem(tool: String, kind: DeviceKind) -> String? {
        if anyTime.contains(tool) { return nil }
        switch kind {
        case .iPhone:
            return nil
        case .iPad:
            return "FrameCast is showing an iPad, which agents can't control. Ask the user to switch FrameCast to iPhone."
        }
    }
}
