import AppKit
import AVFoundation
import Foundation

/// The MCP tools. Each one is a thin layer over `PhoneAgent`, so the same actions serve single
/// tool calls while exploring and shot scripts while filming.
enum PhoneAgentTools {
    static let instructions = """
    FrameCast drives the user's real iPhone through macOS iPhone Mirroring and records it in a device frame.
    Work in two passes. Explore first: phone_open_app, read_screen, phone_tap and friends, learning the flow. \
    Then film: write the flow as a shot script and pass it to film_shot, which plays it at a human pace while \
    recording, so your thinking time never reaches the video. Check the take with review_video and film again \
    if it needs fixing.
    Positions are x and y from 0 to 1 across the phone screen, with y down. Prefer tapping by visible text.
    While you work, the Mac's cursor moves and iPhone Mirroring stays in front, so tell the user before you start. \
    Never type passwords or passcodes, and stay out of banking, payment and private messaging apps unless the user \
    named them. If iPhone Mirroring says it is locked, stop and ask the user to unlock it.
    """

    private static func string(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func number(_ description: String) -> JSONValue {
        .object(["type": .string("number"), "description": .string(description)])
    }

    private static func choice(_ description: String, _ values: [String]) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description),
                 "enum": .array(values.map(JSONValue.string))])
    }

    private static let target: [String: JSONValue] = [
        "text": string("Visible text to act on."),
        "occurrence": number("Which match, when the text appears more than once. 1 is the first."),
        "x": number("0 to 1 across the screen, instead of text."),
        "y": number("0 to 1 down the screen, instead of text."),
    ]

    private static let formats = RecordingFormat.allCases.map(\.rawValue)

    static let all: [MCPTool] = [
        MCPTool("phone_status", "Reports whether the phone is connected and live, and what FrameCast is doing."),
        MCPTool("phone_screenshot", "Shows the phone screen. Pass framed_path to also save it in the device frame as a PNG.",
                properties: ["framed_path": string("Optional absolute path for a framed PNG.")]),
        MCPTool("read_screen", "Lists the text on the phone screen with tap positions."),
        MCPTool("phone_tap", "Taps visible text or a position.", properties: target),
        MCPTool("phone_long_press", "Presses and holds visible text or a position.",
                properties: target.merging(["seconds": number("How long to hold. Default 1.")]) { $1 }),
        MCPTool("phone_swipe", "Swipes the screen to scroll or change pages. The finger moves in this direction, so up scrolls down the page.",
                properties: ["direction": choice("Finger direction.", ["up", "down", "left", "right"]),
                             "distance": number("Fraction of the screen, 0.05 to 0.95. Default 0.5."),
                             "seconds": number("Duration. Short swipes keep coasting. Default 0.5.")],
                required: ["direction"]),
        MCPTool("phone_drag", "Drags one finger between two positions, for sliders, moving items and dismissing cards.",
                properties: ["from_x": number("Start, 0 to 1."), "from_y": number("Start, 0 to 1."),
                             "to_x": number("End, 0 to 1."), "to_y": number("End, 0 to 1."),
                             "seconds": number("Duration. Default 0.6.")],
                required: ["from_x", "from_y", "to_x", "to_y"]),
        MCPTool("phone_type", "Types text into the focused field. iOS hides its on-screen keyboard during Mirroring. No emoji or accents.",
                properties: ["text": string("Text to type.")], required: ["text"]),
        MCPTool("phone_key", "Presses a key.",
                properties: ["key": choice("Key name.", KeyMap.named.keys.sorted())], required: ["key"]),
        MCPTool("phone_home", "Goes to the Home Screen."),
        MCPTool("phone_app_switcher", "Opens the app switcher."),
        MCPTool("phone_open_app", "Opens an app by name through Spotlight.",
                properties: ["name": string("App name as shown on the phone.")], required: ["name"]),
        MCPTool("wait_for", "Waits until text appears on screen, or disappears with gone true.",
                properties: ["text": string("Text to watch."),
                             "gone": .object(["type": .string("boolean"), "description": .string("Wait for it to disappear.")]),
                             "timeout": number("Seconds. Default 10.")],
                required: ["text"]),
        MCPTool("set_scene", "Sets how the video looks. Only what you pass changes.",
                properties: ["backdrop": choice("Background.", Backdrop.allCases.map(\.rawValue)),
                             "color": string("Solid background colour as #RRGGBB."),
                             "padding": number("Space around the device, 0 to 300."),
                             "output_size": choice("Video shape.", OutputSize.allCases.map(\.rawValue)),
                             "shadow": choice("Device shadow.", ShadowStrength.allCases.map(\.rawValue)),
                             "style": choice("Device frame.", FrameStyle.allCases.map(\.rawValue)),
                             "audio": .object(["type": .string("boolean"), "description": .string("Record the phone's sound.")])]),
        MCPTool("start_recording", "Starts recording while you work. For finished videos prefer film_shot.",
                properties: ["path": string("Absolute output path. Default is ~/Movies/FrameCast."),
                             "format": choice("Video format.", formats)]),
        MCPTool("stop_recording", "Stops the recording and returns its path."),
        MCPTool("film_shot", """
        Plays a shot script while recording it and returns the video's path. Each step is an object with one action: \
        {"open":"Notes"}, {"tap":"Done"}, {"tap":{"text":"Next","occurrence":2}}, {"tap":{"x":0.5,"y":0.3}}, \
        {"longPress":"Photo"}, {"swipe":"up"}, {"swipe":{"direction":"left","distance":0.7,"seconds":0.3}}, \
        {"type":"hello"}, {"key":"return"}, {"home":true}, {"appSwitcher":true}, {"hold":1.5}, \
        {"waitFor":"Saved"}, {"waitFor":{"text":"Loading","gone":true,"timeout":5}}, \
        {"camera":{"zoom":2,"x":0.5,"y":0.8,"seconds":0.6}}, {"camera":"fit"}. \
        Set autoZoom (1 to 4) to push in on each tap automatically. Esc stops the take and discards it.
        """,
                properties: ["steps": .object(["type": .string("array"), "items": .object(["type": .string("object")]),
                                               "description": .string("The script.")]),
                             "autoZoom": number("How far to push in on taps. Optional, 1 to 4."),
                             "path": string("Absolute output path. Default is ~/Movies/FrameCast."),
                             "format": choice("Video format.", formats)],
                required: ["steps"]),
        MCPTool("review_video", "Shows evenly spaced frames from a video as one contact sheet, so you can check a take.",
                properties: ["path": string("Absolute path of the video."), "frames": number("How many frames, 2 to 16. Default 8.")],
                required: ["path"]),
    ]

    static func perform(_ name: String, _ arguments: JSONValue, on agent: PhoneAgent) throws -> MCPResult {
        switch name {
        case "phone_status":
            return .text(encode(.object(agent.status)))
        case "phone_screenshot":
            _ = try agent.ready()
            var content = [MCPContent.image(try jpeg(agent.latestFrame(), longSide: 1400), mimeType: "image/jpeg")]
            if let path = arguments["framed_path"]?.string {
                let url = try outputURL(path, format: nil, fallbackExtension: "png")
                try agent.framedPNG().write(to: url)
                content.append(.text("Framed picture saved to \(url.path)"))
            }
            return MCPResult(content)
        case "read_screen":
            _ = try agent.ready()
            return .text(describe(try agent.readScreen()))
        case "phone_tap":
            return try act(.tap(try target(arguments)), on: agent)
        case "phone_long_press":
            return try act(.longPress(try target(arguments), seconds: try seconds(arguments, default: 1)), on: agent)
        case "phone_swipe":
            guard let direction = SwipeDirection(rawValue: arguments["direction"]?.string ?? "") else {
                throw AgentError.message("direction must be up, down, left or right.")
            }
            let distance = min(0.95, max(0.05, arguments["distance"]?.number ?? 0.5))
            return try act(.swipe(direction, distance: distance, seconds: try seconds(arguments, default: 0.5)), on: agent)
        case "phone_drag":
            let window = try agent.ready()
            // Positions outside 0...1 would land outside the phone, in another Mac app.
            guard let fromX = arguments["from_x"]?.number, let fromY = arguments["from_y"]?.number,
                  let toX = arguments["to_x"]?.number, let toY = arguments["to_y"]?.number,
                  [fromX, fromY, toX, toY].allSatisfy({ (0...1).contains($0) }) else {
                throw AgentError.message("from_x, from_y, to_x and to_y are required, each from 0 to 1.")
            }
            try MirroringInput.drag(from: MirroringGeometry.displayPoint(CGPoint(x: fromX, y: fromY), window: window),
                                    to: MirroringGeometry.displayPoint(CGPoint(x: toX, y: toY), window: window),
                                    seconds: try seconds(arguments, default: 0.6), window: window)
            return try afterAction(agent)
        case "phone_type":
            return try act(.type(arguments["text"]?.string ?? ""), on: agent)
        case "phone_key":
            return try act(.key(arguments["key"]?.string ?? ""), on: agent)
        case "phone_home":
            return try act(.home, on: agent)
        case "phone_app_switcher":
            return try act(.appSwitcher, on: agent)
        case "phone_open_app":
            return try act(.open(arguments["name"]?.string ?? ""), on: agent)
        case "wait_for":
            return try act(.waitFor(text: arguments["text"]?.string ?? "", gone: arguments["gone"]?.bool ?? false,
                                    timeout: arguments["timeout"]?.number ?? 10), on: agent)
        case "set_scene":
            agent.applyScene(try scene(arguments))
            return .text("Scene updated.")
        case "start_recording":
            let format = try recordingFormat(arguments)
            _ = try agent.ready()
            let url = try outputURL(arguments["path"]?.string, format: format)
            try agent.startRecording(format: format, to: url)
            return .text("Recording to \(url.path)")
        case "stop_recording":
            return .text("Saved \(try agent.stopRecording().path)")
        case "film_shot":
            let script = try ShotScript(json: arguments)
            let format = try recordingFormat(arguments)
            let url = try outputURL(arguments["path"]?.string, format: format)
            let take = try agent.film(script, format: format, to: url)
            return .text("Saved \(take.url.path) (\(String(format: "%.1f", take.seconds))s). Check it with review_video.")
        case "review_video":
            return try review(arguments)
        default:
            throw AgentError.message("Unknown tool \(name).")
        }
    }

    private static func act(_ step: ShotStep, on agent: PhoneAgent) throws -> MCPResult {
        try agent.perform(step, in: try agent.ready())
        return try afterAction(agent)
    }

    /// Reporting the new screen saves a round trip for the next decision.
    private static func afterAction(_ agent: PhoneAgent) throws -> MCPResult {
        Thread.sleep(forTimeInterval: 0.3)
        return .text("Done. Screen now shows:\n" + describe(try agent.readScreen()))
    }

    private static func target(_ arguments: JSONValue) throws -> ShotTarget {
        if let text = arguments["text"]?.string, !text.isEmpty {
            let occurrence = arguments["occurrence"]?.number ?? 1
            // Int(_:) traps on a value it can't hold, such as 1e30.
            guard occurrence.rounded() == occurrence, (1...100).contains(occurrence) else {
                throw AgentError.message("occurrence must be a whole number from 1 to 100.")
            }
            return .text(text, occurrence: Int(occurrence))
        }
        if let x = arguments["x"]?.number, let y = arguments["y"]?.number, (0...1).contains(x), (0...1).contains(y) {
            return .point(CGPoint(x: x, y: y))
        }
        throw AgentError.message("Give text, or x and y from 0 to 1.")
    }

    /// A gesture's duration. Huge or non-finite values would trap when turned into a step count,
    /// or hold the agent queue for hours.
    private static func seconds(_ arguments: JSONValue, default value: Double) throws -> Double {
        guard let seconds = arguments["seconds"]?.number else { return value }
        guard (0.05...10).contains(seconds) else { throw AgentError.message("seconds must be from 0.05 to 10.") }
        return seconds
    }

    private static func describe(_ items: [ScreenText]) -> String {
        guard !items.isEmpty else { return "(no text found)" }
        return items.map { String(format: "%@ @ %.2f,%.2f", $0.text, $0.centre.x, $0.centre.y) }.joined(separator: "\n")
    }

    private static func encode(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    private static func recordingFormat(_ arguments: JSONValue) throws -> RecordingFormat {
        guard let name = arguments["format"]?.string else {
            let path = arguments["path"]?.string?.lowercased() ?? ""
            return RecordingFormat.allCases.first { path.hasSuffix(".\($0.fileExtension)") } ?? .mp4
        }
        guard let format = RecordingFormat.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw AgentError.message("format must be one of \(formats.joined(separator: ", ")).")
        }
        return format
    }

    /// Refuses a file that already exists: an agent should not overwrite the user's work.
    private static func outputURL(_ path: String?, format: RecordingFormat?, fallbackExtension: String = "mp4") throws -> URL {
        let url: URL
        if let path {
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { throw AgentError.message("path must be absolute.") }
            url = URL(fileURLWithPath: expanded)
        } else {
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/FrameCast")
            url = folder.appendingPathComponent("FrameCast-\(CaptureCoordinator.fileStamp()).\(format?.fileExtension ?? fallbackExtension)")
        }
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw AgentError.message("\(url.path) already exists. Pick another path.")
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url
    }

    private static func scene(_ arguments: JSONValue) throws -> [String: Any] {
        var changes: [String: Any] = [:]
        func raw<T: RawRepresentable>(_ key: String, _ storage: String, _ type: T.Type) throws where T.RawValue == String {
            guard let value = arguments[key]?.string else { return }
            guard T(rawValue: value) != nil else { throw AgentError.message("\(value) isn't a valid \(key).") }
            changes[storage] = value
        }
        try raw("backdrop", "backdrop", Backdrop.self)
        try raw("output_size", "outputSize", OutputSize.self)
        try raw("shadow", "shadow", ShadowStrength.self)
        try raw("style", "style", FrameStyle.self)
        if let padding = arguments["padding"]?.number { changes["padding"] = min(300, max(0, padding)) }
        if let audio = arguments["audio"]?.bool { changes["recordAudio"] = audio }
        if let color = arguments["color"]?.string {
            let digits = color.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard digits.count == 6, let value = Int(digits, radix: 16) else {
                throw AgentError.message("color must look like #1E2A44.")
            }
            changes["backgroundColor"] = RGBColor(red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
                                                  blue: Double(value & 255) / 255).rawValue
            changes["backdrop"] = Backdrop.color.rawValue
        }
        return changes
    }

    private static func jpeg(_ buffer: CVPixelBuffer, longSide: CGFloat) throws -> Data {
        let image = CIImage(cvPixelBuffer: buffer)
        let scale = min(1, longSide / max(image.extent.width, image.extent.height))
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        guard let data = FrameCompositor.context.jpegRepresentation(of: scaled, colorSpace: FrameCompositor.colorSpace,
                                                                    options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8]) else {
            throw AgentError.message("Could not encode the picture.")
        }
        return data
    }

    private static func review(_ arguments: JSONValue) throws -> MCPResult {
        guard let path = arguments["path"]?.string, FileManager.default.fileExists(atPath: path) else {
            throw AgentError.message("That video doesn't exist.")
        }
        let count = Int(min(16, max(2, arguments["frames"]?.number ?? 8)))
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: 480, height: 480)
        let seconds = asset.duration.seconds
        guard seconds > 0 else { throw AgentError.message("That file has no video.") }
        let images = (0..<count).compactMap { index -> CGImage? in
            let time = seconds * (Double(index) + 0.5) / Double(count)
            return try? generator.copyCGImage(at: CMTime(seconds: time, preferredTimescale: 600), actualTime: nil)
        }
        guard let first = images.first else { throw AgentError.message("Could not read frames from that video.") }
        let columns = min(4, images.count), rows = Int(ceil(Double(images.count) / Double(columns)))
        let gap = 8, width = columns * first.width + (columns + 1) * gap, height = rows * first.height + (rows + 1) * gap
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw AgentError.message("Could not lay out the frames.")
        }
        context.setFillColor(gray: 0.16, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (index, image) in images.enumerated() {
            let column = index % columns, row = rows - 1 - index / columns
            context.draw(image, in: CGRect(x: gap + column * (first.width + gap), y: gap + row * (first.height + gap),
                                           width: first.width, height: first.height))
        }
        guard let sheet = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: sheet).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw AgentError.message("Could not encode the contact sheet.")
        }
        return MCPResult([.text(String(format: "%.1fs. %d frames, left to right, top to bottom.", seconds, images.count)),
                          .image(data, mimeType: "image/jpeg")])
    }
}
