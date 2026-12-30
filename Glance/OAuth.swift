import AppKit
import CryptoKit
import Network

extension Data {
  var url64: String {
    base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
      of: "/", with: "_"
    ).replacingOccurrences(of: "=", with: "")
  }
  init?(url64: String) {
    let s = url64.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    self.init(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4))
  }
}
struct OAuth {
  static let resource = "https://api.openai.com/v1"
  static let scope = "chatgpt.tokens.use.direct"
  static let invalid = Failure("授权校验失败，请重新登录")
  static func random() -> String { Data((0..<32).map { _ in UInt8.random(in: 0...255) }).url64 }
  let state = random(), nonce = random(), verifier = random()
  let host: String, client: String?
  struct Grant: Sendable { let code, client, redirect: String }
  func authorization(_ redirect: String) throws -> URL {
    var fields = [
      "client_id": client ?? "dynamic_agent_client", "ext_agent_host_id": host,
      "response_type": "code", "redirect_uri": redirect,
      "scope": "openid profile email offline_access resource.invoke \(Self.scope)",
      "resource": Self.resource, "state": state, "nonce": nonce, "code_challenge_method": "S256",
      "code_challenge": Data(SHA256.hash(data: Data(verifier.utf8))).url64,
    ]
    if client == nil { fields["agent_name_hint"] = "Glance" }
    var c = URLComponents(string: "https://auth.openai.com/api/accounts/authorize")
    c?.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
    guard let url = c?.url else { throw Self.invalid }
    return url
  }
  func parse(_ request: String, port: UInt16) throws -> Grant? {
    let lines = request.components(separatedBy: "\r\n")
    let parts = lines[0].split(separator: " ")
    guard parts.count == 3, parts[0] == "GET", parts[1].hasPrefix("/auth/callback?"),
      lines.filter({ $0.lowercased().hasPrefix("host:") }).map({ $0.lowercased() }) == [
        "host: 127.0.0.1:\(port)"
      ], let items = URLComponents(string: String(parts[1]))?.queryItems
    else { return nil }
    func field(_ key: String) -> String? {
      let matches = items.filter { $0.name == key }
      return matches.count == 1 ? matches.first?.value : nil
    }
    guard field("state") == state else { return nil }
    if items.contains(where: { $0.name == "error" }) {
      throw Failure("未获授权，请确认已允许 Glance 使用 ChatGPT 订阅额度")
    }
    guard items.filter({ $0.name == "client_id" }).count <= 1,
      let code = field("code"), !code.isEmpty, let id = field("client_id") ?? client,
      !id.isEmpty, id != "dynamic_agent_client", client == nil || id == client
    else { throw Self.invalid }
    return Grant(code: code, client: id, redirect: "http://127.0.0.1:\(port)/auth/callback")
  }
  func login(open: @MainActor @Sendable (URL) async -> Bool = { NSWorkspace.shared.open($0) })
    async throws -> Grant
  {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let queue = DispatchQueue(label: "Glance.OAuth")
    let (events, sink) = AsyncThrowingStream<UInt16, Error>.makeStream()
    let (grants, result) = AsyncThrowingStream<Grant, Error>.makeStream()
    let timeout = Task {
      try await Task.sleep(for: .seconds(300))
      let error = Failure("登录超时，请重试")
      sink.finish(throwing: error)
      result.finish(throwing: error)
    }
    defer {
      timeout.cancel()
      listener.cancel()
      sink.finish()
      result.finish()
    }
    listener.stateUpdateHandler = { [weak listener] status in
      switch status {
      case .ready: if let port = listener?.port { sink.yield(port.rawValue) }
      case .failed, .waiting:
        let error = Failure("无法启动本机登录回调")
        sink.finish(throwing: error)
        result.finish(throwing: error)
      default: break
      }
    }
    listener.newConnectionHandler = { [weak listener] connection in
      guard let port = listener?.port else {
        connection.cancel()
        return
      }
      connection.start(queue: queue)
      queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
      read(connection, Data(), port.rawValue, result)
    }
    listener.start(queue: queue)
    for try await port in events {
      try Task.checkCancellation()
      let url = try authorization("http://127.0.0.1:\(port)/auth/callback")
      guard await open(url) else {
        throw Failure("无法打开系统浏览器")
      }
      break
    }
    for try await grant in grants {
      try Task.checkCancellation()
      return grant
    }
    throw CancellationError()
  }
  private func read(
    _ connection: NWConnection, _ buffer: Data, _ port: UInt16,
    _ sink: AsyncThrowingStream<Grant, Error>.Continuation
  ) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { chunk, _, done, error in
      guard let chunk, error == nil, buffer.count + chunk.count <= 16384 else {
        connection.cancel()
        return
      }
      let data = buffer + chunk
      guard let end = data.range(of: Data("\r\n\r\n".utf8)) else {
        if done { connection.cancel() } else { read(connection, data, port, sink) }
        return
      }
      let outcome = Result {
        try parse(String(decoding: data[..<end.lowerBound], as: UTF8.self), port: port)
      }
      let valid = (try? outcome.get()) != nil
      let response =
        "HTTP/1.1 \(valid ? "200 OK":"400 Bad Request")\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Type: text/plain; charset=utf-8\r\nConnection: close\r\n\r\n请返回 Glance 查看授权结果。"
      connection.send(
        content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
      switch outcome {
      case .success(let grant?): sink.yield(grant)
      case .failure(let e): sink.finish(throwing: e)
      default: break
      }
    }
  }
}
