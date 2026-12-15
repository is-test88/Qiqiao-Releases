#if !QIQIAO_STORE
  import Foundation
  import UniformTypeIdentifiers

  enum CloudProvider: String, CaseIterable, Sendable {
    case apple = "iCloud"
    case dropbox = "Dropbox"
    case google = "Google Drive"
    case microsoft = "OneDrive"
    case s3 = "Amazon S3"
    case imgur = "Imgur"
    case next = "Nextcloud"
  }

  struct CloudRequest: Sendable {
    var service = CloudProvider.apple
    var token = "", account = "", server = "", readURL = "", deleteURL = ""
    var title = "", recipient = "", password = ""
    var days = 0
    var download = false

    enum Failure: LocalizedError {
      case input, changed, response
      case rejected(Int)
      case expired, large
      var errorDescription: String? {
        switch self {
        case .input: "请检查服务地址、权限、链接及凭据"
        case .changed: "文件有变化或未下载，请重新选择"
        case .response: "服务未确认结果，请在服务端核对"
        case .rejected(let n): "服务返回 HTTP \(n)，请在服务端核对"
        case .expired: "预签名已过期或缺少有效期"
        case .large: "仅支持 32 MiB 以内的普通文件"
        }
      }
    }

    static func https(_ raw: String) throws -> URL {
      guard let url = URL(string: raw), url.scheme == "https", url.host?.isEmpty == false,
        url.user == nil, url.password == nil, url.fragment == nil
      else { throw Failure.input }
      return url
    }

    static func signedURL(_ raw: String, sameAs other: URL? = nil, now: Date = .now) throws -> (
      URL, Date
    ) {
      let url = try https(raw)
      guard let host = url.host, host.hasSuffix(".amazonaws.com"),
        host.hasPrefix("s3.") || host.contains(".s3."), url.port == nil,
        !url.path.isEmpty, url.path != "/",
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
        let query = components.queryItems
      else { throw Failure.input }
      if let other,
        other.host != url.host || other.path(percentEncoded: true) != components.percentEncodedPath
      {
        throw Failure.input
      }
      func field(_ name: String) throws -> String {
        let items = query.filter { $0.name == name }
        guard items.count == 1, let value = items.first?.value, !value.isEmpty else {
          throw Failure.input
        }
        return value
      }
      let format = DateFormatter()
      format.locale = Locale(identifier: "en_US_POSIX")
      format.timeZone = TimeZone(secondsFromGMT: 0)
      format.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
      guard try field("X-Amz-Algorithm") == "AWS4-HMAC-SHA256",
        try field("X-Amz-Signature").count == 64,
        let date = try format.date(from: field("X-Amz-Date")),
        let seconds = try Int(field("X-Amz-Expires")), (1...604800).contains(seconds),
        date.addingTimeInterval(Double(seconds)) > now
      else { throw Failure.expired }
      return (url, date.addingTimeInterval(Double(seconds)))
    }

    var access: String {
      switch service {
      case .apple: "已有 iCloud 文件 · 持链接者可下载，期限由系统决定"
      case .s3: "写到指定对象，持 GET 链接者可下载。仅使用新的对象键"
      case .imgur: "匿名图片 · 持链接者可访问，无自动到期"
      case .next:
        (recipient.isEmpty ? "持链接者可读" : "只分享给 " + recipient)
          + (days == 0 ? " · 未指定期限" : " · \(days) 天")
      default: "新建副本 · 持链接者可读，未设置到期时间"
      }
    }
  }

  struct CloudReceipt: Sendable {
    var link: URL?
    var detail: String
    var undo: (@Sendable () async throws -> Void)?
  }

  private final class CloudTransport: NSObject, URLSessionTaskDelegate, Sendable {
    let progress: @Sendable (Double) -> Void
    init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
    func urlSession(
      _ session: URLSession, task: URLSessionTask, didSendBodyData bytes: Int64,
      totalBytesSent sent: Int64, totalBytesExpectedToSend total: Int64
    ) {
      if total > 0 { progress(Double(sent) / Double(total)) }
    }
  }

  extension CloudRequest {
    private typealias JSON = [String: Any]
    private static func send(
      _ url: URL, _ method: String, auth: String = "", data: Data? = nil,
      type: String = "application/json", headers: [String: String] = [:],
      progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> JSON {
      try Task.checkCancellation()
      let config = URLSessionConfiguration.ephemeral
      config.httpCookieStorage = nil
      config.urlCredentialStorage = nil
      config.urlCache = nil
      config.timeoutIntervalForResource = 180
      let session = URLSession(
        configuration: config, delegate: CloudTransport(progress), delegateQueue: nil)
      defer { session.invalidateAndCancel() }
      var req = URLRequest(url: url)
      req.httpMethod = method
      if !auth.isEmpty { req.setValue(auth, forHTTPHeaderField: "Authorization") }
      if data != nil { req.setValue(type, forHTTPHeaderField: "Content-Type") }
      for (key, value) in headers { req.setValue(value, forHTTPHeaderField: key) }
      let (body, response): (Data, URLResponse)
      if let data {
        (body, response) = try await session.upload(for: req, from: data)
      } else {
        (body, response) = try await session.data(for: req)
      }
      guard let http = response as? HTTPURLResponse else { throw Failure.response }
      guard (200...299).contains(http.statusCode) else { throw Failure.rejected(http.statusCode) }
      if let etag = http.value(forHTTPHeaderField: "ETag"), body.isEmpty { return ["etag": etag] }
      return (try? JSONSerialization.jsonObject(with: body) as? JSON) ?? [:]
    }

    private static func json(_ object: JSON) throws -> Data {
      try JSONSerialization.data(withJSONObject: object)
    }
    private static func string(_ object: JSON, _ key: String) throws -> String {
      guard let s = object[key] as? String, !s.isEmpty else { throw Failure.response }
      return s
    }

    @concurrent func publish(
      _ batch: ShelfDestination, progress: @escaping @Sendable (Double) -> Void,
      staged: @escaping @Sendable (CloudReceipt) async -> Void
    ) async throws -> CloudReceipt {
      guard batch.files.count == 1, let file = batch.files.first, batch.readable() else {
        throw Failure.changed
      }
      let attrs = try file.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
        .contentModificationDateKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey,
        .contentTypeKey,
      ])
      guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
        attrs.ubiquitousItemDownloadingStatus != .notDownloaded
      else { throw Failure.changed }
      try Task.checkCancellation()
      if service == .apple {
        guard attrs.isUbiquitousItem == true else { throw Failure.input }
        var expiry: NSDate?
        let link = try FileManager.default.url(
          forPublishingUbiquitousItemAt: file, expiration: &expiry)
        return CloudReceipt(
          link: link, detail: "iCloud 到期时间 " + ((expiry as Date?)?.formatted() ?? "由系统决定"))
      }
      guard let size = attrs.fileSize, size <= 32 << 20 else { throw Failure.large }
      guard service == .s3 || (!token.isEmpty && !token.contains(where: { $0.isNewline })) else {
        throw Failure.input
      }
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let bytes = try handle.read(upToCount: size + 1) ?? Data()
      guard bytes.count == size, batch.readable(),
        try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
          == attrs.contentModificationDate
      else { throw Failure.changed }
      let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard label.count <= 100,
        !label.contains(where: { "/\\:*?\"<>|#%".contains($0) || $0.isNewline })
      else { throw Failure.input }
      let name =
        UUID().uuidString + "-"
        + (label.isEmpty
          ? file.lastPathComponent
          : label + (file.pathExtension.isEmpty ? "" : "." + file.pathExtension))
      let auth = "Bearer " + token
      let binary = "application/octet-stream"
      switch service {
      case .apple: throw Failure.input
      case .s3:
        let (put, _) = try Self.signedURL(server)
        let (get, expiry) = try Self.signedURL(readURL, sameAs: put)
        let deletion = try deleteURL.isEmpty ? nil : Self.signedURL(deleteURL, sameAs: put).0
        let upload = try await Self.send(
          put, "PUT", data: bytes, type: binary, headers: ["If-None-Match": "*"], progress: progress
        )
        var result = CloudReceipt(
          link: get, detail: "上传完成 · GET 签名截至 " + expiry.formatted() + "，链接未试读")
        if let deletion, let etag = upload["etag"] as? String {
          result.undo = { _ = try await Self.send(deletion, "DELETE", headers: ["If-Match": etag]) }
        }
        return result
      case .imgur:
        guard attrs.contentType?.conforms(to: .image) == true else { throw Failure.input }
        let client = "Client-ID " + token
        let boundary = UUID().uuidString
        var body = Data(
          "--\(boundary)\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\n\(label)\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"image\"\r\nContent-Type: application/octet-stream\r\n\r\n"
            .utf8)
        body.append(bytes)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let base = URL(string: "https://api.imgur.com/3/image")!
        let reply = try await Self.send(
          base, "POST", auth: client, data: body,
          type: "multipart/form-data; boundary=" + boundary, progress: progress)
        guard let data = reply["data"] as? JSON else { throw Failure.response }
        let target = try base.appending(component: Self.string(data, "deletehash"))
        return try CloudReceipt(link: Self.https(Self.string(data, "link")), detail: "Imgur 匿名图片") {
          let reply = try await Self.send(target, "DELETE", auth: client)
          guard reply["success"] as? Bool == true else { throw Failure.response }
        }
      case .dropbox:
        let path = "/" + name
        let arg = try Self.json([
          "path": path, "mode": "add", "autorename": false, "strict_conflict": true,
        ])
        let header = String(decoding: arg, as: UTF8.self).utf16.map {
          $0 < 128 ? String(UnicodeScalar($0)!) : String(format: "\\u%04x", $0)
        }.joined()
        let item = try await Self.send(
          URL(string: "https://content.dropboxapi.com/2/files/upload")!,
          "POST", auth: auth, data: bytes, type: binary, headers: ["Dropbox-API-Arg": header],
          progress: progress)
        let id = try Self.string(item, "id")
        await staged(CloudReceipt(detail: "Dropbox 副本已上传 · " + name))
        let base = URL(string: "https://api.dropboxapi.com/2/sharing/")!
        let reply = try await Self.send(
          base.appending(component: "create_shared_link_with_settings"), "POST",
          auth: auth, data: Self.json(["path": id, "settings": ["requested_visibility": "public"]]))
        let original = try Self.https(Self.string(reply, "url"))
        var parts = URLComponents(url: original, resolvingAgainstBaseURL: false)!
        parts.queryItems =
          (parts.queryItems ?? []).filter { $0.name != "dl" } + [
            URLQueryItem(name: "dl", value: download ? "1" : "0")
          ]
        return CloudReceipt(link: parts.url, detail: "Dropbox · 撤销只关闭链接") {
          _ = try await Self.send(
            base.appending(component: "revoke_shared_link"), "POST", auth: auth,
            data: Self.json(["url": original.absoluteString]))
        }
      case .google, .microsoft:
        let google = service == .google
        let base = URL(
          string: google
            ? "https://www.googleapis.com/drive/v3/files"
            : "https://graph.microsoft.com/v1.0/me/drive/items")!
        let item: JSON
        if google {
          let boundary = UUID().uuidString
          var data = Data(
            "--\(boundary)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
          data.append(try Self.json(["name": name]))
          data.append(
            Data("\r\n--\(boundary)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
          data.append(bytes)
          data.append(Data("\r\n--\(boundary)--\r\n".utf8))
          item = try await Self.send(
            URL(
              string:
                "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id,webViewLink"
            )!,
            "POST", auth: auth, data: data, type: "multipart/related; boundary=" + boundary,
            progress: progress)
        } else {
          let url = URL(string: "https://graph.microsoft.com/v1.0/me/drive/root:/")!.appending(
            component: name + ":"
          ).appending(component: "content")
          item = try await Self.send(
            url, "PUT", auth: auth, data: bytes, type: binary, progress: progress)
        }
        let fileURL = try base.appending(component: Self.string(item, "id"))
        await staged(CloudReceipt(detail: "副本已上传 · " + name))
        let permissions = fileURL.appending(component: "permissions")
        let permission = try await Self.send(
          google ? permissions : fileURL.appending(component: "createLink"),
          "POST", auth: auth,
          data: Self.json(
            google ? ["type": "anyone", "role": "reader"] : ["type": "view", "scope": "anonymous"]))
        let revoke = try permissions.appending(component: Self.string(permission, "id"))
        let link = try Self.string(
          google ? item : (permission["link"] as? JSON ?? [:]), google ? "webViewLink" : "webUrl")
        return try CloudReceipt(link: Self.https(link), detail: "撤销移除本次公开权限，保留云端副本") {
          _ = try await Self.send(revoke, "DELETE", auth: auth)
        }
      case .next:
        let base = try Self.https(server)
        guard base.query == nil, !account.isEmpty, !account.contains(":"), !account.contains("/")
        else { throw Failure.input }
        let basic = "Basic " + Data((account + ":" + token).utf8).base64EncodedString()
        let dav = base.appending(path: "remote.php/dav/files").appending(component: account)
          .appending(component: name)
        _ = try await Self.send(
          dav, "PUT", auth: basic, data: bytes, type: binary, headers: ["If-None-Match": "*"],
          progress: progress)
        await staged(CloudReceipt(detail: "Nextcloud 副本已上传 · " + name))
        let api = base.appending(path: "ocs/v2.php/apps/files_sharing/api/v1/shares")
        let format = URLQueryItem(name: "format", value: "json")
        let headers = ["OCS-APIRequest": "true"]
        var form = [
          "path": "/" + name, "permissions": "1", "shareType": recipient.isEmpty ? "3" : "0",
        ]
        if !label.isEmpty { form["label"] = label }
        if !recipient.isEmpty {
          form["shareWith"] = recipient
        } else if !password.isEmpty {
          form["password"] = password
        }
        if days > 0 {
          let formatter = DateFormatter()
          formatter.locale = Locale(identifier: "en_US_POSIX")
          formatter.dateFormat = "yyyy-MM-dd"
          form["expireDate"] = formatter.string(
            from: Calendar.current.date(byAdding: .day, value: days, to: .now)!)
        }
        var parts = URLComponents()
        parts.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        let body = Data(
          (parts.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let reply = try await Self.send(
          api.appending(queryItems: [format]), "POST", auth: basic, data: body,
          type: "application/x-www-form-urlencoded", headers: headers)
        let result = try Self.ocs(reply)
        guard let data = result["data"] as? JSON else { throw Failure.response }
        let id = (data["id"] as? NSNumber)?.stringValue ?? (data["id"] as? String ?? "")
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { throw Failure.response }
        let revoke = api.appending(component: id).appending(queryItems: [format])
        let link = try recipient.isEmpty ? Self.https(Self.string(data, "url")) : nil
        return CloudReceipt(link: link, detail: "已创建分享 · " + access) {
          _ = try Self.ocs(await Self.send(revoke, "DELETE", auth: basic, headers: headers))
        }
      }
    }

    private static func ocs(_ object: JSON) throws -> JSON {
      guard let ocs = object["ocs"] as? JSON, let meta = ocs["meta"] as? JSON,
        let code = meta["statuscode"] as? Int, [100, 200].contains(code)
      else { throw Failure.response }
      return ocs
    }
  }
#endif
