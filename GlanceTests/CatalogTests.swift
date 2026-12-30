import Foundation
import Testing

@testable import Glance

@Test func catalogSurvivesFailedRefreshAndIsBoundToAccount() throws {
  let suite = UUID().uuidString
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set("A", forKey: "chatGPTBinding")
  defaults.set(true, forKey: "chatGPTConnected")
  typealias Catalog = ChatGPTAuth.Catalog
  let data = Data(
    #"{"models":[{"slug":"one","display_name":"One","visibility":"list","supported_reasoning_levels":[{"effort":"high"},{"effort":"xhigh"},{"effort":"ultra"},{"effort":"persistent"}]},{"slug":"two","display_name":"Two","visibility":"list"}]}"#
      .utf8)
  _ = try JSONDecoder().decode(Catalog.self, from: data).commit(defaults: defaults)
  #expect(throws: Failure.self) { try Catalog(models: []).commit(defaults: defaults) }
  let cache = defaults.data(forKey: Catalog.key)
  let list = Catalog.read(cache, defaults: defaults)
  #expect(list.first?.levels == [.off, .high, .xhigh, .ultra, .persistent])
  #expect(list.last?.levels == Thinking.standard)
  #expect(Thinking.low.allowed(in: list.first?.levels ?? []) == .off)
  defaults.set("B", forKey: "chatGPTBinding")
  #expect(Catalog.read(cache, defaults: defaults).isEmpty)
}
