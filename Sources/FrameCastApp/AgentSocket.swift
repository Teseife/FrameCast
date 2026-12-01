import Foundation

/// Accepts the MCP helper on a Unix socket only this user can open, and gives each message line
/// to `handle`. Replies go back in order, one connection at a time per line.
final class AgentSocket {
    static var path: String {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/FrameCast/agent.sock").path
    }

    private let handle: (Data) async -> Data?
    private var listener: Int32 = -1

    init(handle: @escaping (Data) async -> Data?) {
        self.handle = handle
    }

    func start() {
        let path = Self.path
        let folder = (path as NSString).deletingLastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            NSLog("FrameCast: could not prepare the agent socket: %@", error.localizedDescription)
            return
        }
        unlink(path)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            _ = path.withCString { strlcpy(buffer.baseAddress!.assumingMemoryBound(to: CChar.self), $0, capacity) }
        }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(listener, 4) == 0 else {
            NSLog("FrameCast: could not open the agent socket: %d", errno)
            close(listener)
            return
        }
        let thread = Thread { [weak self] in self?.acceptLoop() }
        thread.name = "FrameCast agent socket"
        thread.start()
    }

    private func acceptLoop() {
        while true {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let thread = Thread { [weak self] in self?.serve(client) }
            thread.name = "FrameCast agent client"
            thread.start()
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            pending.append(contentsOf: buffer[0..<count])
            while let end = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex..<end]
                pending = Data(pending[pending.index(after: end)...])
                guard !line.isEmpty else { continue }
                guard reply(to: Data(line), on: client) else { return }
            }
        }
    }

    private func reply(to line: Data, on client: Int32) -> Bool {
        let done = DispatchSemaphore(value: 0)
        var response: Data?
        Task { [handle] in
            response = await handle(line)
            done.signal()
        }
        done.wait()
        guard var response else { return true }
        response.append(0x0A)
        return response.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let result = write(client, bytes.baseAddress! + written, bytes.count - written)
                guard result > 0 else { return false }
                written += result
            }
            return true
        }
    }
}
