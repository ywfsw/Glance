import CryptoKit
import Foundation
import Security

struct Identity: Decodable {
  let iss, sub, nonce: String
  let exp: Double
  let email: String?
  struct Audience: Decodable {
    let values: [String]
    init(from decoder: Decoder) throws {
      let box = try decoder.singleValueContainer()
      if let single = try? box.decode(String.self) {
        values = [single]
      } else {
        values = try box.decode([String].self)
      }
    }
  }
  let aud: Audience
  let azp: String?
  struct Header: Decodable { let alg, kid: String }
  struct Keys: Decodable { let keys: [Key] }
  struct Key: Decodable {
    let kid, kty, n, e: String
    let alg, use: String?
    func publicKey() throws -> SecKey {
      // SecKey expects PKCS#1 DER for an RSA public key.
      func element(_ tag: UInt8, _ data: Data) -> Data {
        let count = data.count
        let prefix: [UInt8] =
          count < 128
          ? [UInt8(count)]
          : count < 256 ? [129, UInt8(count)] : [130, UInt8(count >> 8), UInt8(count & 255)]
        return Data([tag] + prefix) + data
      }
      func integer(_ text: String) throws -> Data {
        guard let data = Data(url64: text), let first = data.first, data.count <= 1024 else {
          throw OAuth.invalid
        }
        return element(2, first >= 128 ? Data([0]) + data : data)
      }
      let der = try element(48, integer(n) + integer(e))
      guard kty == "RSA", alg == nil || alg == "RS256", use == nil || use == "sig",
        let key = SecKeyCreateWithData(
          der as CFData,
          [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
            as CFDictionary, nil), SecKeyGetBlockSize(key) >= 256
      else { throw OAuth.invalid }
      return key
    }
  }
  static func verify(_ jwt: String, keys: Keys, client: String, nonce: String) throws -> Identity {
    let parts = jwt.components(separatedBy: ".")
    guard parts.count == 3, let h = Data(url64: parts[0]), let body = Data(url64: parts[1]),
      let signature = Data(url64: parts[2]),
      let header = try? JSONDecoder().decode(Header.self, from: h), header.alg == "RS256",
      let key = keys.keys.first(where: { $0.kid == header.kid })
    else { throw Failure("无法识别登录签名密钥") }
    guard
      SecKeyVerifySignature(
        try key.publicKey(), .rsaSignatureMessagePKCS1v15SHA256,
        Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil)
    else { throw Failure("登录签名验证失败") }
    guard let value = try? JSONDecoder().decode(Identity.self, from: body), !value.sub.isEmpty
    else { throw Failure("登录身份字段不完整") }
    guard value.iss == "https://auth.openai.com" else { throw Failure("登录签发方不匹配") }
    guard value.aud.values == [client], value.azp == nil || value.azp == client else {
      throw Failure("登录客户端不匹配")
    }
    guard value.exp > Date.now.timeIntervalSince1970 else { throw Failure("登录凭据已过期，请检查系统时间") }
    guard value.nonce == nonce else { throw Failure("登录会话不匹配，请重新登录") }
    return value
  }
}

actor ChatGPTAuth {
  static let shared = ChatGPTAuth()
  enum Operation { case login, logout, status }
  struct Session: Codable, Sendable {
    let client, subject: String
    let email: String?
    var access, refresh, id, scope: String
    var expiry: Date
  }
  struct Tokens: Decodable {
    let access_token: String
    let expires_in: Double
    let refresh_token, id_token, scope: String?
  }
  private var renewal: Task<Session, Error>?
  private(set) var generation = UUID()
  private(set) var signingOut = false
  var requests: [UUID: URLSession] = [:]
  static func network() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.timeoutIntervalForRequest = 45
    return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
  }
  private var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "com.tox.Glance.ChatGPT", kSecAttrAccount as String: "current",
    ]
  }
  private func load() throws -> Session? {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &item)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = item as? Data else { throw Failure("无法读取钥匙串") }
    return try JSONDecoder().decode(Session.self, from: data)
  }
  private func save(_ session: Session?) throws {
    if let session {
      let values = [kSecValueData as String: try JSONEncoder().encode(session)]
      var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
      if status == errSecItemNotFound {
        var q = query
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        status = SecItemAdd(q.merging(values) { _, v in v } as CFDictionary, nil)
      }
      guard status == errSecSuccess else { throw Failure("无法保存至钥匙串") }
    } else {
      let status = SecItemDelete(query as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw Failure("无法清除钥匙串登录信息")
      }
    }
    if session == nil {
      UserDefaults.standard.removeObject(forKey: Catalog.key)
      UserDefaults.standard.removeObject(forKey: "chatGPTModel")
    }
    UserDefaults.standard.set(session != nil, forKey: "chatGPTConnected")
  }
  static func form(_ fields: [String: String]) -> Data {
    let safe = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return Data(
      fields.map { key, value in
        key + "=" + (value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
      }.joined(separator: "&").utf8)
  }
  static func request(_ path: String, fields: [String: String]? = nil) async throws -> Data {
    guard let url = URL(string: "https://auth.openai.com" + path) else { throw OAuth.invalid }
    var r = URLRequest(url: url)
    if let fields {
      r.httpMethod = "POST"
      r.httpBody = form(fields)
      r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    }
    let http = network()
    defer { http.invalidateAndCancel() }
    let (data, response) = try await http.data(for: r)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        json["error"] as? String == "invalid_grant"
      {
        throw AuthError.expired
      }
      throw Failure("ChatGPT 授权服务请求失败，请检查连接或重新登录")
    }
    return data
  }
  enum AuthError: LocalizedError {
    case expired
    var errorDescription: String? { "登录已失效，请重新登录 ChatGPT" }
  }
  static func tokens(_ fields: [String: String]) async throws -> Tokens {
    let data = try await request(
      "/api/accounts/oauth/token",
      fields: fields.merging(["resource": OAuth.resource]) { _, v in v })
    let token = try JSONDecoder().decode(Tokens.self, from: data)
    guard !token.access_token.isEmpty, token.expires_in > 0 else { throw OAuth.invalid }
    return token
  }
  static func validateScope(_ scope: String) throws {
    guard scope.split(separator: " ").contains(Substring(OAuth.scope)) else {
      throw Failure("请允许 Glance 使用 ChatGPT 订阅额度")
    }
  }
  func account(_ operation: Operation) async throws -> String? {
    guard !signingOut else { throw CancellationError() }
    switch operation {
    case .status:
      guard try load() != nil else {
        UserDefaults.standard.removeObject(forKey: Catalog.key)
        UserDefaults.standard.set(false, forKey: "chatGPTConnected")
        return nil
      }
      let current = try await session()
      UserDefaults.standard.set(true, forKey: "chatGPTConnected")
      return current.email ?? "ChatGPT"
    case .logout:
      signingOut = true
      defer { signingOut = false }
      generation = UUID()
      for http in requests.values { http.invalidateAndCancel() }
      renewal?.cancel()
      renewal = nil
      let previous = try load()
      if let previous {
        do {
          _ = try await Self.request(
            "/api/accounts/oauth/revoke",
            fields: [
              "token": previous.refresh, "token_type_hint": "refresh_token",
              "client_id": previous.client,
            ])
        } catch {
          try save(nil)
          throw Failure("已在本机退出，远程撤销未确认，请检查 ChatGPT 授权设置")
        }
      }
      try save(nil)
      return nil
    case .login:
      let stamp = generation
      let defaults = UserDefaults.standard
      let host =
        defaults.string(forKey: "chatGPTHost") ?? "urn:uuid:" + UUID().uuidString.lowercased()
      defaults.set(host, forKey: "chatGPTHost")
      let auth = OAuth(host: host, client: defaults.string(forKey: "chatGPTClient"))
      let grant = try await auth.login()
      let token = try await Self.tokens([
        "grant_type": "authorization_code", "code": grant.code, "client_id": grant.client,
        "redirect_uri": grant.redirect, "code_verifier": auth.verifier,
      ])
      guard let id = token.id_token, let refresh = token.refresh_token, !refresh.isEmpty else {
        throw Failure("未返回完整登录凭据，请重新授权")
      }
      let keys = try await Self.request("/.well-known/jwks.json")
      let identity = try Identity.verify(
        id, keys: JSONDecoder().decode(Identity.Keys.self, from: keys), client: grant.client,
        nonce: auth.nonce)
      let scope = token.scope ?? ""
      try Self.validateScope(scope)
      try Task.checkCancellation()
      guard stamp == generation else { throw CancellationError() }
      let binding = Data(SHA256.hash(data: Data((grant.client + ":" + identity.sub).utf8))).url64
      if let saved = defaults.string(forKey: "chatGPTBinding"), saved != binding {
        throw OAuth.invalid
      }
      if let prior = try load(), prior.subject != identity.sub { throw OAuth.invalid }
      try save(
        Session(
          client: grant.client, subject: identity.sub, email: identity.email,
          access: token.access_token, refresh: refresh, id: id, scope: scope,
          expiry: Date.now.addingTimeInterval(token.expires_in)))
      defaults.set(grant.client, forKey: "chatGPTClient")
      defaults.set(binding, forKey: "chatGPTBinding")
      generation = UUID()
      return identity.email ?? "ChatGPT"
    }
  }
  func session(rejected: String? = nil) async throws -> Session {
    guard !signingOut else { throw CancellationError() }
    if let renewal { return try await renewal.value }
    guard let current = try load() else {
      UserDefaults.standard.removeObject(forKey: Catalog.key)
      UserDefaults.standard.set(false, forKey: "chatGPTConnected")
      throw AuthError.expired
    }
    if current.expiry.timeIntervalSinceNow > 90 && current.access != rejected { return current }
    let stamp = generation
    let task = Task { try await renew(current, stamp) }
    renewal = task
    defer { if stamp == generation { renewal = nil } }
    return try await task.value
  }
  private func renew(_ old: Session, _ stamp: UUID) async throws -> Session {
    do {
      let token = try await Self.tokens([
        "grant_type": "refresh_token", "client_id": old.client, "refresh_token": old.refresh,
      ])
      guard stamp == generation else { throw CancellationError() }
      var updated = old
      updated.access = token.access_token
      updated.refresh = token.refresh_token ?? old.refresh
      updated.expiry = Date.now.addingTimeInterval(token.expires_in)
      updated.scope = token.scope ?? old.scope
      try Self.validateScope(updated.scope)
      guard !updated.refresh.isEmpty else { throw OAuth.invalid }
      try save(updated)
      return updated
    } catch AuthError.expired {
      if stamp == generation { try save(nil) }
      throw AuthError.expired
    }
  }
}
