import Foundation

struct SubtitleCue {
    let start: TimeInterval
    let end: TimeInterval
    let text: String

    static func parse(_ source: String) -> [Self] {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return normalized.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.components(separatedBy: "\n")
            guard let line = lines.firstIndex(where: { $0.contains("-->") }) else { return nil }
            let timing = lines[line].components(separatedBy: "-->")
            guard timing.count == 2, let start = seconds(timing[0]),
                  let end = seconds(timing[1]), end > start else { return nil }
            let text = lines.dropFirst(line + 1).joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&nbsp;", with: " ")
                .replacingOccurrences(of: "&amp;", with: "&")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Self(start: start, end: end, text: text)
        }.sorted { $0.start < $1.start }
    }

    private static func seconds(_ field: String) -> TimeInterval? {
        guard let stamp = field.split(whereSeparator: \.isWhitespace).first else { return nil }
        let parts = stamp.split(separator: ":")
        let numbers = parts.compactMap { Double($0) }
        guard (2...3).contains(parts.count), numbers.count == parts.count,
              numbers.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        return numbers.reduce(0) { $0 * 60 + $1 }
    }
}
