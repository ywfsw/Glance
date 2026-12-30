import Foundation
import Testing

@testable import Glance

@Test func thinkingMigration() throws {
  let name = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: name))
  defer { defaults.removePersistentDomain(forName: name) }
  #expect(Thinking.saved("test", defaults: defaults) == .off)
  defaults.set(true, forKey: "test")
  #expect(Thinking.saved("test", defaults: defaults) == .medium)
  #expect(defaults.string(forKey: "test") == "medium")
  #expect(Thinking.rejection(Data(#"{"error":{"param":"reasoning_effort"}}"#.utf8)) != nil)
}

@Test func thinkingIsOptInAndProviderSpecific() throws {
  let service = try Service("https://example.com", "test")
  let messages = [["role": "user", "content": "test"]]
  #expect(Set([nil, "a", "b"].map(AIBackend.thinkingKey)).count == 3)
  for enabled in Thinking.allCases {
    let custom = try service.body(messages, thinking: enabled)
    let chat = try ChatGPTAuth.body(messages, model: "test", search: true, thinking: enabled)
    let api = try #require(JSONSerialization.jsonObject(with: custom) as? [String: Any])
    let response = try #require(JSONSerialization.jsonObject(with: chat) as? [String: Any])
    #expect(api["reasoning_effort"] as? String == (enabled == .off ? nil : enabled.rawValue))
    #expect(
      (response["reasoning"] as? [String: String])?["effort"]
        == (enabled == .off ? nil : enabled.rawValue))
    #expect(response["tools"] != nil)
  }
}
