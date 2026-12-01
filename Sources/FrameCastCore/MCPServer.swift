import Foundation

/// Any JSON value, as carried by MCP's JSON-RPC messages.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // A request's numeric id must come back as 1, not 1.0.
            if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let object) = self { return object[key] }
        return nil
    }

    public var string: String? { if case .string(let value) = self { return value }; return nil }
    public var number: Double? { if case .number(let value) = self { return value }; return nil }
    public var bool: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var array: [JSONValue]? { if case .array(let value) = self { return value }; return nil }
    public var object: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }
}

public struct MCPTool: Sendable {
    public var name: String
    public var description: String
    public var properties: [String: JSONValue]
    public var required: [String]

    public init(_ name: String, _ description: String, properties: [String: JSONValue] = [:], required: [String] = []) {
        self.name = name
        self.description = description
        self.properties = properties
        self.required = required
    }

    var definition: JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object(properties),
                "required": .array(required.map(JSONValue.string)),
            ]),
        ])
    }
}

public enum MCPContent: Equatable, Sendable {
    case text(String)
    case image(Data, mimeType: String)

    var json: JSONValue {
        switch self {
        case .text(let text):
            return .object(["type": .string("text"), "text": .string(text)])
        case .image(let data, let mimeType):
            return .object(["type": .string("image"), "data": .string(data.base64EncodedString()),
                            "mimeType": .string(mimeType)])
        }
    }
}

public struct MCPResult: Equatable, Sendable {
    public var content: [MCPContent]
    public var isError: Bool

    public init(_ content: [MCPContent], isError: Bool = false) {
        self.content = content
        self.isError = isError
    }

    public static func text(_ text: String) -> MCPResult { MCPResult([.text(text)]) }
    public static func failure(_ text: String) -> MCPResult { MCPResult([.text(text)], isError: true) }
}

/// The Model Context Protocol over newline-delimited JSON-RPC: one request per line in, one
/// response per line out. Transport lives elsewhere, so this runs in tests without a socket.
public struct MCPServer: Sendable {
    public static let protocolVersion = "2025-06-18"

    public var name: String
    public var version: String
    public var instructions: String
    public var tools: [MCPTool]
    public var call: @Sendable (String, JSONValue) async -> MCPResult

    public init(name: String, version: String, instructions: String = "", tools: [MCPTool],
                call: @escaping @Sendable (String, JSONValue) async -> MCPResult) {
        self.name = name
        self.version = version
        self.instructions = instructions
        self.tools = tools
        self.call = call
    }

    /// The response line to send back, or nil for a notification.
    public func respond(to line: Data) async -> Data? {
        guard let request = try? JSONDecoder().decode(JSONValue.self, from: line), request.object != nil else {
            return Self.encode(id: .null, error: (-32700, "Parse error"))
        }
        guard let method = request["method"]?.string else {
            return Self.encode(id: request["id"] ?? .null, error: (-32600, "Invalid request"))
        }
        guard let id = request["id"] else { return nil }
        let params = request["params"] ?? .object([:])
        switch method {
        case "initialize":
            return Self.encode(id: id, result: .object([
                "protocolVersion": params["protocolVersion"] ?? .string(Self.protocolVersion),
                "capabilities": .object(["tools": .object([:])]),
                "serverInfo": .object(["name": .string(name), "version": .string(version)]),
                "instructions": .string(instructions),
            ]))
        case "ping":
            return Self.encode(id: id, result: .object([:]))
        case "tools/list":
            return Self.encode(id: id, result: .object(["tools": .array(tools.map(\.definition))]))
        case "tools/call":
            guard let tool = params["name"]?.string, tools.contains(where: { $0.name == tool }) else {
                return Self.encode(id: id, error: (-32602, "Unknown tool"))
            }
            let result = await call(tool, params["arguments"] ?? .object([:]))
            return Self.encode(id: id, result: .object([
                "content": .array(result.content.map(\.json)),
                "isError": .bool(result.isError),
            ]))
        default:
            return Self.encode(id: id, error: (-32601, "Method not found"))
        }
    }

    private static func encode(id: JSONValue, result: JSONValue) -> Data? {
        try? JSONEncoder().encode(JSONValue.object(["jsonrpc": .string("2.0"), "id": id, "result": result]))
    }

    private static func encode(id: JSONValue, error: (code: Int, message: String)) -> Data? {
        try? JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "id": id,
            "error": .object(["code": .number(Double(error.code)), "message": .string(error.message)]),
        ]))
    }
}
