import Foundation
import Testing

@testable import Glance

@Test func persistence() async throws {
  let h = History(memory: true)
  let id = UUID()
  for text in ["a", "b"] {
    let r = Record(
      id: id, action: .translate, created: Date(), updated: Date(), model: "m",
      turns: [
        Turn(role: "user", content: "hi"),
        Turn(role: "assistant", content: text, status: "streaming"),
      ])
    try await h.save(r)
  }
  let list = try await h.list()
  #expect(list.count == 1)
  #expect(list.first?.turns.last?.content == "b")
  #expect(await list.first?.restore().turns.last?.status == "stopped")
  #expect(try await h.messageCount() == 2)
  try await h.delete(id)
  #expect(try await h.messageCount() == 0)
}
