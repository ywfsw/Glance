import SwiftUI

struct Citation: Codable, Sendable, Equatable {
  let title: String
  let url: URL
  let end: Int

  init?(_ item: [String: Any], offset: Int = 0) {
    guard item["type"] as? String == "url_citation", let raw = item["url"] as? String,
      let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased()),
      let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
    else { return nil }
    self.url = url
    title = item["title"] as? String ?? host
    let index = item["end_index"] as? Int ?? -1
    end = index >= 0 && index <= Int.max - offset ? offset + index : -1
  }
}

enum SearchEvent: Sendable {
  case searching, organizing, offline
  case finished(Bool, [Citation])
}

struct SearchInfo: Codable, Sendable {
  var searched = false
  var citations: [Citation] = []
  var sources: [Citation] {
    var seen = Set<URL>()
    return citations.filter { seen.insert($0.url).inserted }
  }
  // Keep display markup out of copied text and subsequent model input.
  func marked(_ text: String) -> String {
    let numbers = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($1.url, $0 + 1) })
    guard !citations.isEmpty else { return text }
    var result = ""
    let scalars = text.unicodeScalars
    var cursor = scalars.startIndex
    var position = 0
    for citation in citations.sorted(by: {
      ($0.end < 0 ? Int.max : $0.end) < ($1.end < 0 ? Int.max : $1.end)
    }) {
      guard let number = numbers[citation.url] else { continue }
      let target =
        citation.end < 0
        ? scalars.endIndex
        : scalars.index(
          cursor, offsetBy: max(0, citation.end - position), limitedBy: scalars.endIndex)
          ?? scalars.endIndex
      result += String(scalars[cursor..<target])
      result += " [\\[\(number)\\]](<\(citation.url.absoluteString)>)"
      cursor = target
      position = max(position, citation.end)
    }
    return result + String(scalars[cursor...])
  }
}

struct SourceList: View {
  let sources: [Citation]
  var body: some View {
    DisclosureGroup("来源（\(sources.count)）") {
      ForEach(sources.indices, id: \.self) { index in
        let source = sources[index]
        Link(destination: source.url) {
          Text(verbatim: "[\(index + 1)] \(source.title) · \(source.url.host ?? "")")
            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        }.help(source.url.absoluteString)
      }
    }.font(.caption)
  }
}
