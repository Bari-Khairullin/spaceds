import Foundation

struct ExchangeQuote: Codable, Equatable {
    let rublesPerDollar: Decimal
    let date: String
}

struct Usage: Codable, Equatable {
    let input: Int
    let cached: Int?
    let output: Int
    let reasoning: Int?
    let usdLow: Decimal
    let usdHigh: Decimal
    var quote: ExchangeQuote?
    var paidSearch: Bool?

    init?(_ payload: [String: Any]?, model: String = DeepSeek.defaultModel, now: Date = .now, paidSearch: Bool = false) {
        guard let payload, let input = payload["input_tokens"] as? Int,
              let output = payload["output_tokens"] as? Int, input >= 0, output >= 0 else { return nil }
        self.paidSearch = paidSearch
        self.input = input
        self.output = output
        let hit = (payload["input_tokens_details"] as? [String: Int])?["cached_tokens"]
        cached = hit.map { min(max(0, $0), input) }
        reasoning = (payload["output_tokens_details"] as? [String: Int])?["reasoning_tokens"]
        let rates: (cached: Decimal, input: Decimal, output: Decimal)
        switch model {
        case "deepseek-v4-pro":
            rates = (Decimal(string: "0.022")!, Decimal(string: "0.66")!, Decimal(string: "1.98")!)
        default:
            rates = (Decimal(string: "0.003")!, Decimal(string: "0.15")!, Decimal(string: "0.60")!)
        }
        func price(hit: Int) -> Decimal {
            (Decimal(hit) * rates.cached
                + Decimal(input - hit) * rates.input
                + Decimal(output) * rates.output) / 1_000_000
        }
        usdLow = price(hit: cached ?? input)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let hour = calendar.component(.hour, from: now)
        let weekday = calendar.component(.weekday, from: now)
        let possiblyPeak = (2...6).contains(weekday) && ((1..<4).contains(hour) || (6..<10).contains(hour))
        usdHigh = price(hit: cached ?? 0) * (possiblyPeak ? 2 : 1)
    }

    private init(combining first: Usage, with second: Usage) {
        input = first.input + second.input
        output = first.output + second.output
        cached = first.cached.flatMap { count in second.cached.map { count + $0 } }
        reasoning = first.reasoning == nil && second.reasoning == nil ? nil : (first.reasoning ?? 0) + (second.reasoning ?? 0)
        usdLow = first.usdLow + second.usdLow
        usdHigh = first.usdHigh + second.usdHigh
        paidSearch = first.paidSearch == true || second.paidSearch == true
    }

    func adding(_ other: Usage) -> Usage {
        Usage(combining: self, with: other)
    }

    func withQuote(_ quote: ExchangeQuote) -> Usage {
        var usage = self
        usage.quote = quote
        return usage
    }

    var estimatedCost: String {
        let factor = quote?.rublesPerDollar ?? 1
        let currency = quote == nil ? "USD" : "RUB"
        func format(_ amount: Decimal) -> String {
            amount.formatted(.currency(code: currency).precision(.fractionLength(2...8)))
        }
        let fee = paidSearch == true ? Decimal(string: "0.00075")! : 0
        let low = format((usdLow + fee) * factor)
        let high = format((usdHigh + fee) * factor)
        return low == high ? "≈ \(low)" : "≈ \(low) – \(high)"
    }
}

actor ExchangeRate {
    static let shared = ExchangeRate()
    private var cached: (Date, ExchangeQuote)?

    func quote() async -> ExchangeQuote? {
        if let cached, Date().timeIntervalSince(cached.0) < 3600 { return cached.1 }
        var request = URLRequest(url: URL(string: "https://www.cbr.ru/scripts/XML_daily.asp")!)
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let parser = XMLParser(data: data)
        let reader = RateReader()
        parser.delegate = reader
        guard parser.parse(), let quote = reader.quote else { return nil }
        cached = (.now, quote)
        return quote
    }
}

private final class RateReader: NSObject, XMLParserDelegate {
    private var date = ""
    private var fields: [String: String] = [:]
    private var text = ""
    var quote: ExchangeQuote?
    var paidSearch: Bool?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        text = ""
        if name == "ValCurs" { date = attributes["Date"] ?? "" }
        if name == "Valute" { fields = [:] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if ["CharCode", "Nominal", "Value"].contains(name) { fields[name] = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard name == "Valute", fields["CharCode"] == "USD",
              let nominal = Decimal(string: fields["Nominal"] ?? ""), nominal > 0,
              let value = Decimal(string: (fields["Value"] ?? "").replacingOccurrences(of: ",", with: ".")), value > 0 else { return }
        quote = ExchangeQuote(rublesPerDollar: value / nominal, date: date)
    }
}
