import Foundation

/// A Model Context Protocol server over stdio: newline-delimited JSON-RPC 2.0, one message per
/// line. It offers Photon's operations as tools and nothing else (no resources or prompts).
public final class MCPServer {
    public static let version = "0.1.0"
    public static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    public static let instructions = """
    Photon is a non-destructive Mac photo editor. These tools edit a photo's sidecar \
    (<photo>.photon.json beside it), so the original file is never changed and the Photon app shows the \
    same edits. Start with list_photos or photo_info; call render_preview to look at the result after edits. \
    Coordinates are fractions (0–1) with the origin at the top left: for remove_object and \
    auto_white_balance they refer to the edited view (render_preview, view edited); for straighten they \
    refer to the guides view (render_preview, view guides); layer masks use the photo before crop. \
    The photon_doc_* tools edit Photoshop-mode documents (.photon packages: a canvas with a layer stack); \
    start with photon_doc_info and look with photon_doc_render. Their layers are named by id, exact name \
    or #n (top = #1), and their positions are canvas pixels.
    """

    public init() {}

    /// Handles one line from the client. Returns the reply line, or nil when none is due
    /// (notifications and stray responses).
    public func handle(_ line: String) async -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let msg = try? JSON.parse(trimmed) else {
            return Self.error(id: .null, code: -32700, "Parse error").serialized()
        }
        if let batch = msg.array {
            var replies: [JSON] = []
            for m in batch { if let r = await reply(m) { replies.append(r) } }
            return replies.isEmpty ? nil : JSON.array(replies).serialized()
        }
        return await reply(msg)?.serialized()
    }

    func reply(_ msg: JSON) async -> JSON? {
        guard let o = msg.object else { return Self.error(id: .null, code: -32600, "Invalid request") }
        guard let method = o["method"]?.string else { return nil }      // a response or junk: nothing to say
        let id = o["id"]
        let params = o["params"] ?? .object([:])
        do {
            let result = try await dispatch(method, params)
            guard let id else { return nil }                              // notification
            return ["jsonrpc": "2.0", "id": id, "result": result]
        } catch let e as RPCError {
            guard let id else { return nil }
            return Self.error(id: id, code: e.code, e.message)
        } catch {
            guard let id else { return nil }
            return Self.error(id: id, code: -32603, error.localizedDescription)
        }
    }

    struct RPCError: Error { let code: Int; let message: String }

    func dispatch(_ method: String, _ params: JSON) async throws -> JSON {
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? Self.protocolVersions[0]
            return [
                "protocolVersion": .string(Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[0]),
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "photon", "title": "Photon", "version": .string(Self.version)],
                "instructions": .string(Self.instructions),
            ]
        case "ping":
            return .object([:])
        case "notifications/initialized", "notifications/cancelled":
            return .null
        case "tools/list":
            return ["tools": .array(Tools.all.map { t in
                ["name": .string(t.name), "description": .string(t.summary), "inputSchema": t.inputSchema]
            })]
        case "tools/call":
            guard let name = params["name"]?.string else { throw RPCError(code: -32602, message: "tools/call needs a tool name.") }
            guard let tool = Tools.named(name) else { throw RPCError(code: -32602, message: "Unknown tool: \(name)") }
            do {
                let out = try await tool.call(params["arguments"] ?? .object([:]))
                var content: [JSON] = []
                if let data = out.image, let mime = out.mimeType {
                    content.append(["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mime)])
                }
                content.append(["type": "text", "text": .string(out.json.serialized(pretty: true))])
                return ["content": .array(content), "isError": false]
            } catch {
                // a failed edit is a tool result the model can read and act on, not a protocol error
                return ["content": [["type": "text", "text": .string(error.localizedDescription)]], "isError": true]
            }
        default:
            throw RPCError(code: -32601, message: "Method not found: \(method)")
        }
    }

    static func error(id: JSON, code: Int, _ message: String) -> JSON {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }

    /// Serves stdin/stdout until the client closes stdin. Anything else that writes to stdout
    /// (a library's stray print) is sent to stderr, so the protocol stream stays clean.
    public static func serveStdio() async {
        let protocolOut = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
        dup2(STDERR_FILENO, STDOUT_FILENO)
        let server = MCPServer()
        while let line = readLine(strippingNewline: true) {
            if let reply = await server.handle(line) {
                protocolOut.write(Data((reply + "\n").utf8))
            }
        }
    }
}
