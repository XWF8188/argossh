import XCTest
@testable import ArgoSSH

final class AIMCPTests: XCTestCase {

    private func server(_ name: String) -> AIMCPServerConfig {
        AIMCPServerConfig(name: name, url: "https://example.com/mcp")
    }
    private func tool(_ name: String, schema: String = #"{"type":"object","properties":{"q":{"type":"string"}},"required":["q"]}"#) -> AIMCPTool {
        AIMCPTool(name: name, description: "desc \(name)", inputSchemaJSON: schema)
    }

    // MARK: - JSON-RPC 编码

    func testInitializeRequestEncoding() throws {
        let data = try AIMCPJSONRPC.requestData(
            id: 1, method: "initialize",
            params: AIMCPJSONRPC.initializeParams(clientVersion: "1.0.4"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["jsonrpc"] as? String, "2.0")
        XCTAssertEqual(obj["id"] as? Int, 1)
        XCTAssertEqual(obj["method"] as? String, "initialize")
        let params = try XCTUnwrap(obj["params"] as? [String: Any])
        XCTAssertEqual(params["protocolVersion"] as? String, AIMCPJSONRPC.protocolVersion)
        let clientInfo = try XCTUnwrap(params["clientInfo"] as? [String: Any])
        XCTAssertEqual(clientInfo["name"] as? String, "ArgoSSH")
        XCTAssertEqual(clientInfo["version"] as? String, "1.0.4")
        XCTAssertNotNil(params["capabilities"])
    }

    func testToolsCallAndNotificationEncoding() throws {
        let data = try AIMCPJSONRPC.requestData(
            id: 7, method: "tools/call",
            params: ["name": "search", "arguments": ["q": "hi"]])
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let params = try XCTUnwrap(obj["params"] as? [String: Any])
        XCTAssertEqual(params["name"] as? String, "search")
        XCTAssertEqual((params["arguments"] as? [String: Any])?["q"] as? String, "hi")

        let note = try AIMCPJSONRPC.notificationData(method: "notifications/initialized")
        let noteObj = try XCTUnwrap(JSONSerialization.jsonObject(with: note) as? [String: Any])
        XCTAssertEqual(noteObj["method"] as? String, "notifications/initialized")
        XCTAssertNil(noteObj["id"], "通知不带 id")
    }

    // MARK: - JSON-RPC 解码（JSON / SSE / error）

    func testParseJSONResult() throws {
        let body = #"{"jsonrpc":"2.0","id":2,"result":{"tools":[]}}"#
        let result = try AIMCPJSONRPC.parseResult(
            data: Data(body.utf8), contentType: "application/json", expectedID: 2)
        XCTAssertNotNil(result["tools"])
    }

    func testParseErrorThrowsWithCode() {
        let body = #"{"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"bad params"}}"#
        XCTAssertThrowsError(try AIMCPJSONRPC.parseResult(
            data: Data(body.utf8), contentType: "application/json", expectedID: 3)) { error in
            XCTAssertTrue(error.localizedDescription.contains("-32602"))
            XCTAssertTrue(error.localizedDescription.contains("bad params"))
        }
    }

    func testParseSSEResultSkipsNotificationsAndOtherIDs() throws {
        let sse = """
        event: message
        data: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}

        : keep-alive comment
        data: {"jsonrpc":"2.0","id":99,"result":{"other":true}}

        data: {"jsonrpc":"2.0","id":4,
        data: "result":{"tools":[{"name":"search"}]}}

        """
        let result = try AIMCPJSONRPC.parseResult(
            data: Data(sse.utf8), contentType: "text/event-stream", expectedID: 4)
        let page = AIMCPJSONRPC.parseToolsPage(result: result)
        XCTAssertEqual(page.tools.map(\.name), ["search"])
        XCTAssertNil(page.nextCursor)
    }

    func testParseSSEWithoutContentTypeFallback() throws {
        let sse = "data: {\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"ok\":true}}\n\n"
        let result = try AIMCPJSONRPC.parseResult(
            data: Data(sse.utf8), contentType: nil, expectedID: 1)
        XCTAssertEqual(result["ok"] as? Bool, true)
    }

    func testParseGarbageThrows() {
        XCTAssertThrowsError(try AIMCPJSONRPC.parseResult(
            data: Data("<html>nope</html>".utf8),
            contentType: "text/html", expectedID: 1))
    }

    // MARK: - tools/list 分页解析 / tools/call 结果

    func testToolsPageCursorAndSchemaPassthrough() {
        let result: [String: Any] = [
            "tools": [
                ["name": "search", "description": "搜",
                 "inputSchema": ["type": "object",
                                 "properties": ["q": ["type": "string"]]]],
                ["description": "没名字，跳过"],
            ],
            "nextCursor": "page2",
        ]
        let page = AIMCPJSONRPC.parseToolsPage(result: result)
        XCTAssertEqual(page.tools.count, 1)
        XCTAssertEqual(page.nextCursor, "page2")
        XCTAssertTrue(page.tools[0].inputSchemaJSON.contains("\"q\""))
    }

    func testCallResultTextAndIsError() {
        let ok: [String: Any] = ["content": [
            ["type": "text", "text": "结果一"],
            ["type": "image", "data": "xxx", "mimeType": "image/png"],
        ]]
        let text = AIMCPJSONRPC.callResultText(result: ok)
        XCTAssertTrue(text.contains("结果一"))
        XCTAssertTrue(text.contains("不显示图片"))
        XCTAssertFalse(AIToolCardLogic.isFailureResult(text))

        let bad: [String: Any] = ["isError": true,
                                  "content": [["type": "text", "text": "炸了"]]]
        let badText = AIMCPJSONRPC.callResultText(result: bad)
        XCTAssertTrue(badText.hasPrefix("[失败]"))
        XCTAssertTrue(AIToolCardLogic.isFailureResult(badText))
    }

    func testParseArguments() throws {
        XCTAssertTrue(try AIMCPJSONRPC.parseArguments("").isEmpty)
        XCTAssertEqual(try AIMCPJSONRPC.parseArguments(#"{"q":"x"}"#)["q"] as? String, "x")
        XCTAssertThrowsError(try AIMCPJSONRPC.parseArguments("[1,2]"))
        XCTAssertThrowsError(try AIMCPJSONRPC.parseArguments("not json"))
        XCTAssertEqual(AIMCPJSONRPC.prettyArguments(""), "{}")
        XCTAssertTrue(AIMCPJSONRPC.prettyArguments(#"{"b":1,"a":2}"#).contains("\"a\""))
    }

    // MARK: - 工具名映射

    func testExposedNameSanitizeAndPrefix() {
        XCTAssertEqual(AIMCPToolNaming.exposedName(serverName: "My Server", toolName: "web.search"),
                       "mcp_My_Server_web_search")
        XCTAssertEqual(AIMCPToolNaming.exposedName(serverName: "工具箱", toolName: "搜索"),
                       "mcp_server_tool", "非 ASCII 全清洗掉时用兜底名")
        XCTAssertEqual(AIMCPToolNaming.exposedName(serverName: "a--b", toolName: "x_y-z"),
                       "mcp_a--b_x_y-z")
    }

    func testExposedNameTruncatesTo64WithHash() {
        let long = AIMCPToolNaming.exposedName(
            serverName: String(repeating: "s", count: 40),
            toolName: String(repeating: "t", count: 40))
        XCTAssertLessThanOrEqual(long.count, 64)
        XCTAssertTrue(long.range(of: #"^[a-zA-Z0-9_-]{1,64}$"#,
                                 options: .regularExpression) != nil)
        // 同输入同输出（确定性），不同长名哈希不同
        XCTAssertEqual(long, AIMCPToolNaming.exposedName(
            serverName: String(repeating: "s", count: 40),
            toolName: String(repeating: "t", count: 40)))
        XCTAssertNotEqual(long, AIMCPToolNaming.exposedName(
            serverName: String(repeating: "s", count: 40),
            toolName: String(repeating: "u", count: 40)))
    }

    func testResolveDedupesCollisions() {
        let a = server("box")
        let b = server("box!")   // 清洗后同名
        let resolved = AIMCPToolNaming.resolve([
            (server: a, tool: tool("search")),
            (server: b, tool: tool("search")),
            (server: a, tool: tool("search")),
        ])
        XCTAssertEqual(resolved.map(\.exposedName),
                       ["mcp_box_search", "mcp_box_search_2", "mcp_box_search_3"])
        XCTAssertEqual(Set(resolved.map(\.exposedName)).count, 3)
        XCTAssertEqual(resolved[0].sourceLabel, "MCP · box / search")
    }

    // MARK: - 三协议工具定义

    func testToolDefinitionsAllProtocols() {
        let resolved = AIMCPToolNaming.resolve([(server: server("box"), tool: tool("search"))])

        let openAI = AIMCPToolDefinitions.openAI(resolved)
        let fn = openAI[0]["function"] as? [String: Any]
        XCTAssertEqual(fn?["name"] as? String, "mcp_box_search")
        XCTAssertTrue((fn?["description"] as? String ?? "").contains("[MCP · box]"))
        let params = fn?["parameters"] as? [String: Any]
        XCTAssertEqual(params?["type"] as? String, "object")
        XCTAssertNotNil((params?["properties"] as? [String: Any])?["q"], "inputSchema 透传")

        let anthropic = AIMCPToolDefinitions.anthropic(resolved)
        XCTAssertEqual(anthropic[0]["name"] as? String, "mcp_box_search")
        XCTAssertEqual((anthropic[0]["input_schema"] as? [String: Any])?["type"] as? String,
                       "object")

        let responses = AIMCPToolDefinitions.responses(resolved)
        XCTAssertEqual(responses[0]["type"] as? String, "function")
        XCTAssertEqual(responses[0]["name"] as? String, "mcp_box_search")
        XCTAssertNotNil(responses[0]["parameters"])
    }

    func testSchemaFallbackWhenMissingOrInvalid() {
        let noSchema = AIMCPTool(name: "x", description: "", inputSchemaJSON: "not json")
        let schema = AIMCPToolDefinitions.schemaObject(noSchema)
        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertNotNil(schema["properties"])
        let noType = AIMCPTool(name: "x", description: "",
                               inputSchemaJSON: #"{"properties":{"a":{"type":"string"}}}"#)
        XCTAssertEqual(AIMCPToolDefinitions.schemaObject(noType)["type"] as? String, "object")
    }

    func testToolNamesIncludeMCPWithoutDuplicates() {
        let resolved = AIMCPToolNaming.resolve([
            (server: server("box"), tool: tool("search")),
            (server: server("box"), tool: tool("fetch")),
        ])
        for kind in AIProtocolKind.allCases {
            let names = AIClient.toolNames(
                protocolKind: kind, toolsEnabled: true, browserEnabled: true,
                memoryEnabled: true, skillCreatorEnabled: true, mcpTools: resolved)
            XCTAssertTrue(names.contains("mcp_box_search"), "\(kind)")
            XCTAssertTrue(names.contains("mcp_box_fetch"), "\(kind)")
            XCTAssertEqual(names.count, Set(names).count, "\(kind) 工具名不重复")
        }
    }

    // MARK: - Plan 模式不含 MCP 工具

    func testPlanModeExcludesMCPTools() {
        let resolved = AIMCPToolNaming.resolve([(server: server("box"), tool: tool("search"))])
        XCTAssertTrue(AIMCPLogic.toolsForTurn(planMode: true, resolved: resolved).isEmpty)
        XCTAssertEqual(AIMCPLogic.toolsForTurn(planMode: false, resolved: resolved).count, 1)
        // Plan 模式发给模型的工具名里没有 mcp_ 开头的
        for kind in AIProtocolKind.allCases {
            let names = AIClient.toolNames(
                protocolKind: kind, toolsEnabled: false, browserEnabled: false,
                memoryEnabled: false, skillCreatorEnabled: false,
                mcpTools: AIMCPLogic.toolsForTurn(planMode: true, resolved: resolved))
            XCTAssertFalse(names.contains { $0.hasPrefix("mcp_") }, "\(kind)")
        }
        // 系统提示词 Plan 模式不提 MCP，非 Plan 只带服务器名不带地址/令牌
        let planPrompt = AISystemPromptBuilder.build(
            userPrompt: "", replyLanguage: "自动", planMode: true,
            browserEnabled: false, serverName: nil, skills: [],
            mcpServerNames: ["box"], extra: nil)
        XCTAssertFalse(planPrompt.contains("MCP 工具已启用"))
        let prompt = AISystemPromptBuilder.build(
            userPrompt: "", replyLanguage: "自动", planMode: false,
            browserEnabled: false, serverName: nil, skills: [],
            mcpServerNames: ["box"], extra: nil)
        XCTAssertTrue(prompt.contains("box"))
        XCTAssertFalse(prompt.contains("example.com"))
    }

    // MARK: - 配置校验 / 令牌不进 JSON

    func testServerValidation() {
        XCTAssertNotNil(AIMCPValidation.error(name: " ", url: "https://x.example/mcp",
                                              existing: []))
        XCTAssertNotNil(AIMCPValidation.error(name: "a", url: "ftp://x.example/mcp",
                                              existing: []))
        XCTAssertNotNil(AIMCPValidation.error(name: "a", url: "https://",
                                              existing: []))
        XCTAssertNil(AIMCPValidation.error(name: "a", url: "http://192.168.1.10:8080/mcp",
                                           existing: []))
        let existing = [server("Box")]
        XCTAssertNotNil(AIMCPValidation.error(name: "box", url: "https://y.example/mcp",
                                              existing: existing), "同名不分大小写拒绝")
        XCTAssertNil(AIMCPValidation.error(name: "box", url: "https://y.example/mcp",
                                           existing: existing,
                                           excludingID: existing[0].id), "编辑自身不算重名")
    }

    func testServerConfigJSONHasNoToken() throws {
        let data = try JSONEncoder().encode([server("box")])
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.lowercased().contains("token"))
        let decoded = try JSONDecoder().decode([AIMCPServerConfig].self, from: data)
        XCTAssertEqual(decoded.first?.name, "box")
        XCTAssertEqual(decoded.first?.isEnabled, true)
    }

    func testToolMessageSourceRoundTrip() throws {
        var message = AIMessage(role: .tool, content: "ok", toolName: "mcp_box_search",
                                toolCommand: "{}", toolSucceeded: true,
                                toolSource: "MCP · box / search")
        let data = try JSONEncoder().encode(message)
        message = try JSONDecoder().decode(AIMessage.self, from: data)
        XCTAssertEqual(message.toolSource, "MCP · box / search")
        // 旧 JSON 无 toolSource 仍能解
        let old = #"{"role":"tool","content":"ok","toolName":"execute_script"}"#
        let decoded = try JSONDecoder().decode(AIMessage.self, from: Data(old.utf8))
        XCTAssertNil(decoded.toolSource)
    }

    func testMCPConfirmPolicySameAsNormalCommand() {
        // MCP 按普通命令档：非只读、非破坏性
        XCTAssertEqual(AIConfirmPolicy.decide(mode: .everyTime, isReadOnly: false,
                                              isDestructive: false,
                                              alreadyConfirmedThisTurn: true),
                       .confirm)
        XCTAssertEqual(AIConfirmPolicy.decide(mode: .oncePerTurn, isReadOnly: false,
                                              isDestructive: false,
                                              alreadyConfirmedThisTurn: false),
                       .confirm)
        XCTAssertEqual(AIConfirmPolicy.decide(mode: .oncePerTurn, isReadOnly: false,
                                              isDestructive: false,
                                              alreadyConfirmedThisTurn: true),
                       .execute)
        XCTAssertEqual(AIConfirmPolicy.decide(mode: .destructiveOnly, isReadOnly: false,
                                              isDestructive: false,
                                              alreadyConfirmedThisTurn: false),
                       .execute)
    }
}
