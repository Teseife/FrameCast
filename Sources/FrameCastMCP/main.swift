import AppKit
import Foundation

// The command Claude Code and Codex start. It passes MCP messages between its stdin and stdout
// and the running FrameCast app. The app does the work, so macOS checks permissions against
// FrameCast and not against whichever terminal started this.

let socketPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/FrameCast/agent.sock").path

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("framecast-mcp: \(message)\n".utf8))
    exit(1)
}

func connectOnce() -> Int32? {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard socketPath.utf8.count < capacity else { fail("socket path is too long") }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        _ = socketPath.withCString { strlcpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), $0, capacity) }
    }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    if result == 0 { return descriptor }
    close(descriptor)
    return nil
}

func launchFrameCast() {
    // This tool sits at FrameCast.app/Contents/MacOS/framecast-mcp.
    let app = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let target = app.pathExtension == "app" ? app : URL(fileURLWithPath: "/Applications/FrameCast.app")
    NSWorkspace.shared.openApplication(at: target, configuration: NSWorkspace.OpenConfiguration())
}

func connectToApp() -> Int32 {
    if let descriptor = connectOnce() { return descriptor }
    launchFrameCast()
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
        if let descriptor = connectOnce() { return descriptor }
        Thread.sleep(forTimeInterval: 0.2)
    }
    fail("could not reach FrameCast. Open the app and turn on \"Let coding agents use iPhone\".")
}

/// Copies bytes until `source` closes, then ends the process: either side going away ends the session.
func pump(from source: Int32, to destination: Int32) {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    while true {
        let count = read(source, &buffer, buffer.count)
        guard count > 0 else { exit(0) }
        var written = 0
        while written < count {
            let result = buffer.withUnsafeBytes { write(destination, $0.baseAddress! + written, count - written) }
            guard result > 0 else { exit(0) }
            written += result
        }
    }
}

#if AGENT_CONTROL
signal(SIGPIPE, SIG_IGN)
let app = connectToApp()
let toApp = Thread { pump(from: STDIN_FILENO, to: app) }
toApp.stackSize = 1 << 20
toApp.start()
pump(from: app, to: STDOUT_FILENO)
#else
// Release builds leave agent control out until it ships, so the app has nothing to connect to.
fail("agent control isn't available in this version of FrameCast yet.")
#endif
