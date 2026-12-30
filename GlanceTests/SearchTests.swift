import Foundation
import Testing

@testable import Glance

@Test func webToolIsOptIn() throws {
  for enabled in [false, true] {
    let data = try ChatGPTAuth.body(
      [["role": "user", "content": "天气"]], model: "test", search: enabled)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(
      (body["tools"] as? [[String: String]])?.first?["type"] == (enabled ? "web_search" : nil))
    #expect(body["tool_choice"] as? String == (enabled ? "auto" : nil))
  }
}
@Test func fallbackOnlyOnToolRejection() {
  let data = Data(#"{"error":{"message":"web_search not supported"}}"#.utf8)
  #expect(ChatGPTAuth.rejectsSearch(400, data))
  #expect(!ChatGPTAuth.rejectsSearch(429, data))
  #expect(!ChatGPTAuth.rejectsSearch(403, Data(#"{"error":{"message":"account disabled"}}"#.utf8)))
}
private actor Events {
  var events: [SearchEvent] = []
  func push(_ event: SearchEvent) { events.append(event) }
}
@Test func webEventsAndLinks() async throws {
  let events = Events()
  let lines = AsyncStream<String> { s in
    s.yield(#"data: {"type":"response.web_search_call.searching"}"#)
    s.yield(#"data: {"type":"response.web_search_call.completed"}"#)
    s.yield(#"data: {"type":"response.output_text.delta","delta":"中🌍文"}"#)
    s.yield(
      #"data: {"type":"response.completed","response":{"output":[{"content":[{"text":"中🌍文","annotations":[{"type":"url_citation","url":"https://example.org","end_index":2},{"type":"url_citation","url":"file:///tmp/foo"}]}]}]}}"#
    )
    s.finish()
  }
  try await ChatGPTAuth.parse(lines, update: { await events.push($0) }) { _ in }
  let values = await events.events
  guard values.count == 3, case .searching = values[0], case .organizing = values[1],
    case .finished(true, let citations) = values[2]
  else {
    Issue.record("Missing search events")
    return
  }
  #expect(citations.count == 1)
  let info = SearchInfo(searched: true, citations: citations)
  let text = try AttributedString(markdown: info.marked("中🌍文"))
  #expect(String(text.characters) == "中🌍 [1]文")
  #expect(text.runs.contains { $0.link?.host == "example.org" })
}
