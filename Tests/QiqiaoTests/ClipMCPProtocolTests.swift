import Foundation
import Testing

@testable import Qiqiao

private typealias RPCObject = [String: Any]
private typealias Search = @Sendable (String, Int) -> [String]?

private func unexpectedSearch(_: String, _: Int) -> [String]? {
  Issue.record("此请求不应触发搜索")
  return nil
}

private func rpc(_ method: String, _ params: RPCObject = [:], id: Any? = 1) throws -> Data {
  var message: RPCObject = ["jsonrpc": "2.0", "method": method, "params": params]
  message["id"] = id
  return try JSONSerialization.data(withJSONObject: message)
}

private func initialize(_ date: String = "2025-11-25") throws -> Data {
  try rpc("initialize", [
    "protocolVersion": date, "capabilities": RPCObject(),
    "clientInfo": ["name": "fixture", "version": "1"],
  ])
}

private func call(_ args: RPCObject, id: Any? = "a") throws -> Data {
  try rpc("tools/call", ["name": "qiqiao_search", "arguments": args], id: id)
}

private func reply(
  _ machine: inout ClipMCPProtocol, _ input: Data, _ query: Search = unexpectedSearch
) throws -> RPCObject {
  let response = machine.handle(input, query: query)
  let data = try #require(response)
  #expect(!data.contains(10) && !data.contains(13))
  let value = try #require(JSONSerialization.jsonObject(with: data) as? RPCObject)
  #expect(value["jsonrpc"] as? String == "2.0" && value.count == 3)
  return value
}

private func code(_ message: RPCObject) -> Int? {
  (message["error"] as? RPCObject)?["code"] as? Int
}

private func ready() throws -> ClipMCPProtocol {
  var machine = ClipMCPProtocol()
  _ = try reply(&machine, initialize())
  let note = try rpc("notifications/initialized", id: nil)
  let response = machine.handle(note, query: unexpectedSearch)
  #expect(response == nil)
  return machine
}

@Test func clipMCPLifecycleRequiresOneInitializeAndNotification() throws {
  let note = try rpc("notifications/initialized", id: nil)
  for version in ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05", "2099-01-01"] {
    var machine = ClipMCPProtocol()
    let early = machine.handle(note, query: unexpectedSearch)
    #expect(early == nil)
    let ping = try reply(&machine, rpc("ping", id: 0))
    #expect((ping["result"] as? RPCObject)?.isEmpty == true && ping["id"] as? Int == 0)
    let before = try reply(&machine, rpc("tools/list"))
    #expect(code(before) == -32002)
    let invalid = try reply(&machine, rpc("initialize", ["protocolVersion": version]))
    #expect(code(invalid) == -32602)
    let initialized = try reply(&machine, initialize(version))
    let info = try #require(initialized["result"] as? RPCObject)
    let expected = version == "2099-01-01" ? "2025-11-25" : version
    #expect(info["protocolVersion"] as? String == expected)
    let caps = try #require(info["capabilities"] as? RPCObject)
    #expect(caps.count == 1 && caps["tools"] is RPCObject)
    let malformed = try rpc("notifications/initialized", ["unknown": 1], id: nil)
    let ignored = machine.handle(malformed, query: unexpectedSearch)
    #expect(ignored == nil)
    let pending = try reply(&machine, call(["query": "fixture"]))
    #expect(code(pending) == -32002)
    let ack = machine.handle(note, query: unexpectedSearch)
    #expect(ack == nil)
    let duplicate = try reply(&machine, initialize())
    #expect(code(duplicate) == -32600)
    let listed = try reply(&machine, rpc("tools/list", ["_meta": ["progressToken": 2]]))
    let result = try #require(listed["result"] as? RPCObject)
    let tools = try #require(result["tools"] as? [RPCObject])
    try #require(tools.count == 1)
    #expect(tools[0]["name"] as? String == "qiqiao_search")
    let schema = try #require(tools[0]["inputSchema"] as? RPCObject)
    #expect(schema["required"] as? [String] == ["query"])
    #expect(schema["additionalProperties"] as? Bool == false)
  }
}

@Test func clipMCPOnlyExposesAuthorizedStringsAndRechecksConsent() throws {
  var machine = try ready()
  let silent = try call(["query": "fixture"], id: nil)
  let ignored = machine.handle(silent, query: unexpectedSearch)
  #expect(ignored == nil)
  let rows = ["合成\n下一行", "\"引号\"", "反斜杠\\与表情🍊"]
  let request = try call(["query": "示例"])
  let response = try reply(&machine, request) { query, limit in
    #expect(query == "示例" && limit == 5)
    return rows
  }
  #expect(response["id"] as? String == "a")
  let body = try #require(response["result"] as? RPCObject)
  let content = try #require(body["content"] as? [[String: String]])
  try #require(body.count == 1 && content.count == 1)
  #expect(content[0].count == 2 && content[0]["type"] == "text")
  let text = try #require(content[0]["text"])
  #expect(try JSONDecoder().decode([String].self, from: Data(text.utf8)) == rows)
  let denied = try reply(&machine, request) { _, _ in nil }
  let error = try #require(denied["result"] as? RPCObject)
  #expect(error.count == 2 && error["isError"] as? Bool == true)
  #expect(error["content"] as? [[String: String]] == [["type": "text", "text": "未获授权"]])
  for limit in [1, 10] {
    let query = String(repeating: "🍊", count: 128)
    let input = try call(["query": query, "limit": limit])
    let value = try reply(&machine, input) { term, count in
      #expect(term == query && count == limit)
      return limit == 1 ? ["ok", "extra"] : []
    }
    let output = try #require(value["result"] as? RPCObject)
    let expected = limit == 1 ? #"["ok"]"# : "[]"
    #expect(output["content"] as? [[String: String]] == [["type": "text", "text": expected]])
  }
}

@Test func clipMCPInvalidArgumentsNeverInvokeSearchOrEchoInput() throws {
  var machine = try ready()
  let marker = "PRIVATE_INPUT"
  var inputs = [
    try call([:]), try call(["query": ""]), try call(["query": "  \n\t"]),
    try call(["query": true]), try call(["query": String(repeating: "字", count: 129)]),
    try call(["query": "a" + String(repeating: "\u{301}", count: 512)]),
    try call(["query": marker, "source": marker]),
    try rpc("tools/call", ["name": marker, "arguments": ["query": marker]]),
    try rpc("tools/call", ["name": "qiqiao_search", "arguments": [marker]]),
    try rpc("tools/list", ["cursor": marker]),
    Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":[]}"#.utf8),
    Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"qiqiao_search","arguments":{"query":"PRIVATE_INPUT","limit":1.0}}}"#.utf8),
  ]
  let limits: [Any] = [0, -1, 11, true, false, NSNull(), "2", 1.5, [1], RPCObject()]
  for limit in limits { inputs.append(try call(["query": marker, "limit": limit])) }
  for input in inputs {
    let result = try reply(&machine, input)
    #expect(code(result) == -32602)
    let bytes = try JSONSerialization.data(withJSONObject: result)
    #expect(bytes.range(of: Data(marker.utf8)) == nil)
  }
  let unknown = try reply(&machine, rpc(marker))
  #expect(code(unknown) == -32601)
  #expect(try JSONSerialization.data(withJSONObject: unknown).range(of: Data(marker.utf8)) == nil)
}

@Test func clipMCPRejectsBatchAndFrameErrorsAndRecovers() throws {
  var machine = try ready()
  let invalid = [
    Data("[]".utf8), Data("null".utf8), Data("{}".utf8),
    Data(#"[{"jsonrpc":"2.0","id":1,"method":"ping"}]"#.utf8),
    try rpc("ping", id: NSNull()), try rpc("ping", id: true), try rpc("ping", id: 1.25),
    try rpc("ping", id: [1]),
  ]
  for line in invalid {
    let response = try reply(&machine, line)
    #expect(code(response) == -32600 && response["id"] is NSNull)
  }
  for line in [Data(), Data([255]), Data("{".utf8), Data("1\n2".utf8)] {
    let response = try reply(&machine, line)
    #expect(code(response) == -32700)
  }
  var frame = try rpc("ping")
  frame.append(Data(repeating: 32, count: 65_536 - frame.count))
  let accepted = try reply(&machine, frame)
  #expect(accepted["result"] is RPCObject)
  frame.append(32)
  let oversized = try reply(&machine, frame)
  #expect(code(oversized) == -32600)
  let recovered = try reply(&machine, rpc("tools/list"))
  #expect(recovered["result"] is RPCObject)
}
