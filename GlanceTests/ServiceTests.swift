import Foundation
import Testing

@testable import Glance

@Test func urls() throws {
  #expect(
    try Service("https://example.com/v1/", "m").url.absoluteString
      == "https://example.com/v1/chat/completions")
  #expect(throws: Failure.self) { try Service("http://example.com", "m") }
  #expect(try Service("http://localhost:8080/custom", "m").url.path == "/custom/chat/completions")
}
@Test func statuses() {
  for code in [401, 429, 500, 302] { #expect(throws: Failure.self) { try Service.validate(code) } }
}
actor Output {
  var value = ""
  func append(_ part: String) { value += part }
}
@Test func sse() async throws {
  let output = Output()
  let stream = AsyncStream<UInt8> { c in
    for byte in "data: {\"choices\":[{\"delta\":{\"content\":\"你好🌊\"}}]}\r\n\r\ndata: [DONE]\n".utf8
    { c.yield(byte) }
    c.finish()
  }
  try await Service.parse(stream.lines) { await output.append($0) }
  #expect(await output.value == "你好🌊")
}
