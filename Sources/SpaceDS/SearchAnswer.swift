import Foundation

struct SearchAnswer: Decodable {
    struct Evidence: Decodable {
        let source: Int
        let quote: String
    }

    let answer: String
    let evidence: [Evidence]

    static func checked(_ raw: String, pages: [DeepSeek.SearchResult], question: String) -> (String, [Citation]) {
        let missing = question.range(of: #"[А-Яа-яЁё]"#, options: .regularExpression) == nil
            ? "I couldn't find sources that confirm this. Try a more specific query."
            : "Не удалось найти источники, подтверждающие ответ. Попробуйте уточнить запрос."
        let invalid = question.range(of: #"[А-Яа-яЁё]"#, options: .regularExpression) == nil
            ? "I couldn't verify the search answer against its sources. Try again."
            : "Не удалось сверить ответ с источниками. Попробуйте ещё раз."
        if pages.isEmpty { return (missing, []) }
        var payload = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if payload.hasPrefix("```"), payload.hasSuffix("```") {
            payload = payload.split(separator: "\n").dropFirst().dropLast().joined(separator: "\n")
        }
        guard let result = try? JSONDecoder().decode(Self.self, from: Data(payload.utf8)) else {
            return (invalid, [])
        }
        if result.evidence.isEmpty { return (missing, []) }
        guard result.evidence.count <= pages.count else { return (invalid, []) }
        let text = result.answer.trimmingCharacters(in: .whitespacesAndNewlines)
        // The only links in Search come from the API, never from generated prose.
        guard !text.isEmpty, text.range(of: #"(?i)https?://|www\."#, options: .regularExpression) == nil else {
            return (invalid, [])
        }
        func normalized(_ value: String) -> String {
            value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var citations: [Citation] = []
        for item in result.evidence {
            guard item.source > 0, item.source <= pages.count else { return (invalid, []) }
            let page = pages[item.source - 1]
            let quote = normalized(item.quote)
            guard quote.count >= 12, page.passages.contains(where: { normalized($0).contains(quote) }) else {
                return (invalid, [])
            }
            if !citations.contains(page.citation) { citations.append(page.citation) }
        }
        return (text, citations)
    }
}
