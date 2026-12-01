/// Features that are built but not shipped yet. Each one is off unless its compilation condition
/// is set, and Release builds, which are what users download, never set them.
/// `FRAMECAST_AGENT_CONTROL=1 tools/build-mac.sh` makes a Debug build with agent control.
enum FeatureFlags {
    /// Coding agents driving iPhone Mirroring through the MCP server. Held back from 1.0.
    static let agentControl: Bool = {
        #if AGENT_CONTROL
        return true
        #else
        return false
        #endif
    }()
}
