import Foundation
import Testing
@testable import PhotonAgent
@testable import PhotonCore

@Suite struct MCPServerTests {
    init() { _ = Sandbox.ready }

    func send(_ s: MCPServer, _ msg: JSON) async throws -> JSON? {
        guard let line = await s.handle(msg.serialized()) else { return nil }
        #expect(!line.contains("\n"))                                      // one message per line
        return try JSON.parse(line)
    }

    @Test func handshakeAndToolList() async throws {
        let s = MCPServer()
        let r = try #require(try await send(s, ["jsonrpc": "2.0", "id": 1, "method": "initialize",
                                                "params": ["protocolVersion": "2025-03-26", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]]]))
        #expect(r["id"] == 1)
        #expect(r["result"]?["protocolVersion"] == "2025-03-26")
        #expect(r["result"]?["capabilities"]?["tools"] != nil)
        #expect(r["result"]?["serverInfo"]?["name"] == "photon")
        // an unknown version gets the newest we speak
        let v = try #require(try await send(s, ["jsonrpc": "2.0", "id": 2, "method": "initialize", "params": ["protocolVersion": "1999-01-01"]]))
        #expect(v["result"]?["protocolVersion"] == .string(MCPServer.protocolVersions[0]))
        #expect(try await send(s, ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)

        let list = try #require(try await send(s, ["jsonrpc": "2.0", "id": "a", "method": "tools/list"]))
        let tools = try #require(list["result"]?["tools"]?.array)
        #expect(tools.count == Tools.all.count)
        let render = try #require(tools.first { $0["name"] == "render_preview" })
        #expect(render["inputSchema"]?["type"] == "object")
        #expect(render["inputSchema"]?["required"] == ["photo"])
        #expect(try await send(s, ["jsonrpc": "2.0", "id": 3, "method": "ping"])?["result"] == [:])
    }

    @Test func toolCallsReturnContent() async throws {
        let d = Sandbox.dir(), p = Sandbox.photo(d)
        let s = MCPServer()
        let r = try #require(try await send(s, ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                                                "params": ["name": "render_preview", "arguments": ["photo": .string(p.path), "long_edge": 32]]]))
        let content = try #require(r["result"]?["content"]?.array)
        #expect(content.first?["type"] == "image" && content.first?["mimeType"] == "image/jpeg")
        let data = try #require(Data(base64Encoded: content.first?["data"]?.string ?? ""))
        #expect(data.starts(with: [0xFF, 0xD8]))                          // a JPEG
        #expect(content.last?["type"] == "text")
        #expect(r["result"]?["isError"] == false)

        let set = try #require(try await send(s, ["jsonrpc": "2.0", "id": 8, "method": "tools/call",
                                                  "params": ["name": "set_settings", "arguments": ["photo": .string(p.path), "set": ["exposure": 0.7]]]]))
        #expect(set["result"]?["isError"] == false)
        #expect(try Sidecar.load(for: p)?.light.exposure == 0.7)
    }

    @Test func errorsAreReportedTheMCPWay() async throws {
        let s = MCPServer()
        // a failing tool: a result with isError, so the model can read it
        let bad = try #require(try await send(s, ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                                  "params": ["name": "photo_info", "arguments": ["photo": "/no/such.jpg"]]]))
        #expect(bad["result"]?["isError"] == true)
        #expect(bad["result"]?["content"]?.array?.first?["text"]?.string?.contains("No file") == true)
        let extra = try #require(try await send(s, ["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                                    "params": ["name": "list_engines", "arguments": ["verbose": true]]]))
        #expect(extra["result"]?["isError"] == true)
        // protocol errors
        #expect(try await send(s, ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "nope"]])?["error"]?["code"] == -32602)
        #expect(try await send(s, ["jsonrpc": "2.0", "id": 4, "method": "resources/list"])?["error"]?["code"] == -32601)
        let parse = try JSON.parse(try #require(await s.handle("{oops")))
        #expect(parse["error"]?["code"] == -32700 && parse["id"] == .null)
        #expect(await s.handle("   ") == nil)
    }
}
