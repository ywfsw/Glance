import CryptoKit
import Foundation
import Testing

@testable import Glance

@Test func audienceFormats() throws {
  let decoder = JSONDecoder()
  for json in [#""client""#, #"["client"]"#] {
    let audience = try decoder.decode(Identity.Audience.self, from: Data(json.utf8))
    #expect(audience.values == ["client"])
  }
  #expect(throws: DecodingError.self) {
    try decoder.decode(Identity.Audience.self, from: Data("42".utf8))
  }
}

@Test func signedIdentity() throws {
  let attributes =
    [kSecAttrKeyType as String: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits as String: 2048]
    as [String: Any]
  let key = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
  let publicKey = try #require(SecKeyCopyPublicKey(key))
  let der = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
  // Security exports a 2048-bit PKCS#1 public key with exponent 65537.
  let modulus = Data(der.dropLast(5).suffix(256))
  let keys = Identity.Keys(keys: [
    .init(kid: "test", kty: "RSA", n: modulus.url64, e: "AQAB", alg: "RS256", use: "sig")
  ])
  let header = Data(#"{"alg":"RS256","kid":"test"}"#.utf8).url64
  let body = Data(
    #"{"iss":"https://auth.openai.com","sub":"person","aud":"client","nonce":"sample","exp":4102444800}"#
      .utf8
  ).url64
  let message = header + "." + body
  let signature = try #require(
    SecKeyCreateSignature(
      key, .rsaSignatureMessagePKCS1v15SHA256, Data(message.utf8) as CFData, nil) as Data?)
  let token = message + "." + signature.url64
  #expect(try Identity.verify(token, keys: keys, client: "client", nonce: "sample").sub == "person")
  #expect(throws: Failure.self) {
    try Identity.verify(token, keys: keys, client: "client", nonce: "wrong")
  }
  #expect(throws: Failure.self) {
    try Identity.verify(token, keys: keys, client: "wrong", nonce: "sample")
  }
}

@Test func loopbackRoundTrip() async throws {
  let auth = OAuth(host: "test", client: nil)
  let grant = try await auth.login { url in
    guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
      let redirect = items.first(where: { $0.name == "redirect_uri" })?.value,
      let callback = URL(
        string: redirect + "?state=\(auth.state)&code=sample&client_id=oaiapp_test"),
      callback.host == "127.0.0.1"
    else { return false }
    let session = ChatGPTAuth.network()
    defer { session.invalidateAndCancel() }
    let response = try? await session.data(for: URLRequest(url: callback, timeoutInterval: 3)).1
    return (response as? HTTPURLResponse)?.statusCode == 200
  }
  #expect(grant.code == "sample")
}

@Test func dynamicRegistration() throws {
  let oauth = OAuth(host: "urn:uuid:test", client: nil)
  let url = try oauth.authorization("http://127.0.0.1:12345/auth/callback")
  let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
  let params = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
  #expect(url.host == "auth.openai.com")
  #expect(params["agent_name_hint"] == "Glance")
  #expect(params["client_id"] == "dynamic_agent_client")
  #expect(params["code_challenge"] == Data(SHA256.hash(data: Data(oauth.verifier.utf8))).url64)
  #expect(!url.absoluteString.contains(oauth.verifier))
  #expect(oauth.verifier.count == 43)
  #expect(String(decoding: ChatGPTAuth.form(["test": "1+&="]), as: UTF8.self) == "test=1%2B%26%3D")
}
@Test func callbackChecks() throws {
  let auth = OAuth(host: "test", client: nil)
  func parse(_ query: String, _ host: String = "127.0.0.1:9000") throws -> OAuth.Grant? {
    try auth.parse("GET /auth/callback?\(query) HTTP/1.1\r\nHost: \(host)\r\n\r\n", port: 9000)
  }
  let query = "state=\(auth.state)&code=abc&client_id=oaiapp_test"
  #expect(try parse(query)?.client == "oaiapp_test")
  #expect(try parse(query, "invalid.test") == nil)
  #expect(try parse(query + "&state=bad") == nil)
  #expect(try parse("state=bad&code=abc") == nil)
  #expect(throws: Failure.self) { try parse("state=\(auth.state)&error=access_denied") }
  #expect(throws: Failure.self) { try parse("state=\(auth.state)&code=abc") }
  #expect(throws: Failure.self) { try ChatGPTAuth.validateScope("openid email") }
  #expect(throws: Failure.self) {
    try Identity.verify("e30.e30.", keys: .init(keys: []), client: "id", nonce: "nonce")
  }
}
@Test func nativeRequest() throws {
  let messages = [
    ["role": "system", "content": "translate"], ["role": "user", "content": "original"],
    ["role": "assistant", "content": "translated"], ["role": "user", "content": "why"],
  ]
  let body = try ChatGPTAuth.body(messages, model: "test")
  let obj = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  #expect(obj["store"] as? Bool == false)
  #expect(obj["stream"] as? Bool == true)
  #expect(obj["instructions"] as? String == "translate")
  #expect(obj["input"] as? [[String: String]] == Array(messages.dropFirst()))
}
@Test func nativeStreaming() async throws {
  let output = Output()
  func parse(_ end: String) async throws {
    let lines = AsyncStream<String> { s in
      s.yield(#"data: {"type":"response.output_text.delta","delta":"你好"}"#)
      if !end.isEmpty { s.yield(end) }
      s.finish()
    }
    try await ChatGPTAuth.parse(lines) { await output.append($0) }
  }
  try await parse(#"data: {"type":"response.completed"}"#)
  #expect(await output.value == "你好")
  await #expect(throws: Failure.self) { try await parse("") }
  await #expect(throws: Failure.self) {
    try await parse(
      #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#
    )
  }
}
