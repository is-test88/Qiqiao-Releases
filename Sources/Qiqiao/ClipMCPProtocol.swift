import Foundation

struct ClipMCPProtocol: Sendable {
  private enum Phase: Sendable { case fresh, negotiating, ready }
  private var phase = Phase.fresh
  private typealias Object = [String: Any]
  private static let latest = "2025-11-25"
  private static let versions = [latest, "2025-06-18", "2025-03-26", "2024-11-05"]
  private static let tool = "qiqiao_search"

  mutating func handle(_ line: Data, query: @Sendable (String, Int) -> [String]?) -> Data? {
    guard line.count <= 64 * 1024 else { return Self.error(-32600, "请求过长") }
    guard !line.contains(10), !line.contains(13), !line.contains(0),
      String(data: line, encoding: .utf8) != nil,
      let value = try? JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed)
    else { return Self.error(-32700, "JSON 格式错误") }
    guard let request = value as? Object, request["jsonrpc"] as? String == "2.0",
      let method = request["method"] as? String, !method.isEmpty,
      request.keys.allSatisfy({ ["jsonrpc", "method", "params", "id"].contains($0) })
    else { return Self.error(-32600, "无效请求") }

    let params = request["params"] as? Object ?? [:]
    let validParams = (request["params"] == nil || request["params"] is Object)
      && (params["_meta"] == nil || params["_meta"] is Object)
    guard let id = request["id"] else {
      // Notifications never return data or invoke the search callback.
      if method == "notifications/initialized", phase == .negotiating, validParams,
        params.keys.allSatisfy({ $0 == "_meta" })
      {
        phase = .ready
      }
      return nil
    }
    guard id is String || Self.integer(id) != nil else { return Self.error(-32600, "无效请求") }
    func invalid() -> Data? { Self.error(-32602, "参数无效", id: id) }
    func result(_ body: Object) -> Data? {
      Self.encode(["jsonrpc": "2.0", "id": id, "result": body])
    }
    guard validParams else { return invalid() }
    switch method {
    case "ping":
      guard params.keys.allSatisfy({ $0 == "_meta" }) else { return invalid() }
      return result([:])
    case "initialize":
      guard phase == .fresh else { return Self.error(-32600, "已开始初始化", id: id) }
      guard params.keys.allSatisfy({ ["protocolVersion", "capabilities", "clientInfo", "_meta"].contains($0) }),
        let requested = params["protocolVersion"] as? String, !requested.isEmpty,
        params["capabilities"] is Object, let info = params["clientInfo"] as? Object,
        let name = info["name"] as? String, !name.isEmpty,
        let version = info["version"] as? String, !version.isEmpty
      else { return invalid() }
      phase = .negotiating
      return result([
        "protocolVersion": Self.versions.contains(requested) ? requested : Self.latest,
        "serverInfo": ["name": "qiqiao", "version": "1.0"],
        "capabilities": ["tools": Object()],
      ])
    case "tools/list", "tools/call":
      guard phase == .ready else { return Self.error(-32002, "尚未完成初始化", id: id) }
      if method == "tools/list" {
        guard params.keys.allSatisfy({ $0 == "_meta" }) else { return invalid() }
        return result(["tools": [Self.description()]])
      }
      guard params.keys.allSatisfy({ ["name", "arguments", "_meta"].contains($0) }),
        params["name"] as? String == Self.tool, let args = params["arguments"] as? Object,
        args.keys.allSatisfy({ $0 == "query" || $0 == "limit" }),
        let text = args["query"] as? String, text.utf8.count <= 1024, text.count <= 128,
        text.contains(where: { !$0.isWhitespace }),
        let limit = Self.integer(args["limit"] ?? 5), (1...10).contains(limit)
      else { return invalid() }
      guard let rows = query(text, limit) else {
        return result(["isError": true, "content": [["type": "text", "text": "未获授权"]]])
      }
      guard let data = Self.encode(Array(rows.prefix(limit))) else {
        return Self.error(-32603, "无法生成结果", id: id)
      }
      return result(["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]])
    default:
      return Self.error(-32601, "不支持的方法", id: id)
    }
  }

  // NSNumber also bridges booleans and floating-point numbers to Int.
  private static func integer(_ value: Any) -> Int? {
    guard let number = value as? NSNumber, ["i", "q", "s", "l", "Q"].contains(String(cString: number.objCType))
    else { return nil }
    return Int(exactly: number)
  }

  private static func description() -> Object {
    let properties: Object = [
      "query": ["type": "string", "minLength": 1, "maxLength": 128] as Object,
      "limit": ["type": "integer", "minimum": 1, "maximum": 10, "default": 5] as Object,
    ]
    let schema: Object = [
      "type": "object", "properties": properties, "required": ["query"], "additionalProperties": false,
    ]
    return ["name": tool, "description": "搜索已获授权的剪贴板纯文本", "inputSchema": schema]
  }

  private static func encode(_ value: Any) -> Data? {
    try? JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
  }

  private static func error(_ code: Int, _ message: String, id: Any = NSNull()) -> Data? {
    encode(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message] as Object] as Object)
  }
}
