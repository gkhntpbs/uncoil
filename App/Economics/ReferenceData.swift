import Foundation

/// Where the user works: decides the currency figures are shown in, which
/// exchange rates are official, and which inflation applies.
struct EconomicsCountry: Equatable, Identifiable, Hashable {
    /// ISO 3166-1 alpha-2.
    var code: String
    var currency: String
    var id: String { code }

    var name: String {
        Locale.current.localizedString(forRegionCode: code) ?? code
    }

    /// Countries whose currency the ECB publishes a reference rate for (or
    /// the euro itself), so every one of them can be converted for free.
    static let all: [EconomicsCountry] = [
        ("TR", "TRY"), ("US", "USD"), ("GB", "GBP"), ("DE", "EUR"), ("FR", "EUR"), ("NL", "EUR"),
        ("ES", "EUR"), ("IT", "EUR"), ("IE", "EUR"), ("AT", "EUR"), ("BE", "EUR"), ("PT", "EUR"),
        ("FI", "EUR"), ("GR", "EUR"), ("CH", "CHF"), ("SE", "SEK"), ("NO", "NOK"), ("DK", "DKK"),
        ("PL", "PLN"), ("CZ", "CZK"), ("HU", "HUF"), ("RO", "RON"), ("IS", "ISK"), ("JP", "JPY"),
        ("KR", "KRW"), ("CN", "CNY"), ("HK", "HKD"), ("SG", "SGD"), ("IN", "INR"), ("ID", "IDR"),
        ("MY", "MYR"), ("PH", "PHP"), ("TH", "THB"), ("IL", "ILS"), ("AU", "AUD"), ("NZ", "NZD"),
        ("CA", "CAD"), ("MX", "MXN"), ("BR", "BRL"), ("ZA", "ZAR"),
    ]
    .map { EconomicsCountry(code: $0.0, currency: $0.1) }
    .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }

    static func named(_ code: String) -> EconomicsCountry? {
        all.first { $0.code == code.uppercased() }
    }

    /// The Mac's region, or the United States if Uncoil does not know it.
    static var current: EconomicsCountry {
        named(Locale.current.region?.identifier ?? "") ?? named("US")!
    }
}

/// One published exchange rate: how many units of `currency` one euro buys
/// on `day`. Every source is stored this way, so rates from the ECB and from
/// a national bank convert through the same arithmetic.
struct FXRate: Codable, Equatable {
    enum Source: String, Codable {
        /// European Central Bank reference rates.
        case ecb
        /// Central Bank of the Republic of Türkiye, indicative forex buying.
        case tcmb
    }

    /// `yyyy-MM-dd`, the publishing bank's own date.
    var day: String
    var currency: String
    var perEuro: Decimal
    var source: Source

    var id: String { "\(source.rawValue)|\(currency)|\(day)" }
}

/// Annual consumer price inflation for a country.
struct InflationRate: Codable, Equatable {
    enum Source: String, Codable {
        /// World Bank indicator FP.CPI.TOTL.ZG.
        case worldBank
    }

    var country: String
    var year: Int
    /// Percent, e.g. 34.9.
    var percent: Decimal
    var source: Source
}

/// Converts money between currencies at the rate of a given day.
///
/// Rates are looked up on the day itself or the nearest working day before
/// it — banks publish nothing at weekends — and if the day is older than
/// every rate known, at the oldest one. A preferred source (the national
/// bank where the user lives) wins over the ECB on any day it has published.
struct CurrencyConverter {
    private var rates: [String: [(day: String, perEuro: Decimal)]] = [:]

    init(_ fxRates: [FXRate], preferred: FXRate.Source? = nil) {
        var best: [String: [String: (Decimal, Bool)]] = [:]
        for rate in fxRates {
            let isPreferred = rate.source == preferred
            if let existing = best[rate.currency]?[rate.day], existing.1, !isPreferred { continue }
            best[rate.currency, default: [:]][rate.day] = (rate.perEuro, isPreferred)
        }
        for (currency, days) in best {
            rates[currency] = days.map { (day: $0.key, perEuro: $0.value.0) }.sorted { $0.day < $1.day }
        }
    }

    var isEmpty: Bool { rates.isEmpty }

    static func dayString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    /// Units of `currency` per euro on `day`; 1 for the euro itself.
    func perEuro(_ currency: String, on date: Date) -> Decimal? {
        if currency == "EUR" { return 1 }
        guard let series = rates[currency], !series.isEmpty else { return nil }
        let day = Self.dayString(date)
        // Binary search for the last day on or before `day`.
        var low = 0
        var high = series.count - 1
        var found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if series[mid].day <= day {
                found = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return series[found ?? 0].perEuro
    }

    func convert(_ amount: Decimal, from: String, to: String, on date: Date) -> Decimal? {
        if from == to { return amount }
        guard let source = perEuro(from, on: date), let target = perEuro(to, on: date), source > 0 else { return nil }
        // Multiplied first: exact whenever the rates allow it.
        return amount * target / source
    }

    /// The latest day a currency has a rate for.
    func latestDay(_ currency: String) -> String? {
        currency == "EUR" ? nil : rates[currency]?.last?.day
    }
}

/// Inflation arithmetic for the rate card.
enum InflationMath {
    /// How much prices rose between two moments at an annual rate,
    /// compounded: 1.5 means things cost half as much again.
    static func factor(annualPercent: Decimal, from: Date, to: Date) -> Double {
        let years = max(0, to.timeIntervalSince(from)) / (365.25 * 86_400)
        let rate = NSDecimalNumber(decimal: annualPercent).doubleValue / 100
        return pow(1 + rate, years)
    }
}

// MARK: - Parsing what the sources publish

enum ReferenceDataParser {
    /// The ECB data API's `csvdata` for EXR.D.<currencies>.EUR.SP00.A.
    static func ecbCSV(_ text: String) -> [FXRate] {
        var lines = text.split(whereSeparator: \.isNewline)
        guard let header = lines.first?.split(separator: ",", omittingEmptySubsequences: false).map(String.init) else { return [] }
        lines.removeFirst()
        guard let currency = header.firstIndex(of: "CURRENCY"),
              let period = header.firstIndex(of: "TIME_PERIOD"),
              let value = header.firstIndex(of: "OBS_VALUE") else { return [] }
        return lines.compactMap { line in
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count > max(currency, period, value),
                  let rate = Decimal(string: String(fields[value]), locale: Locale(identifier: "en_US_POSIX")),
                  rate > 0 else { return nil }
            return FXRate(day: String(fields[period]), currency: String(fields[currency]), perEuro: rate, source: .ecb)
        }
    }

    /// TCMB's `today.xml`: lira per unit of each currency. Turned into units
    /// per euro through its own EUR line, so it converts like the ECB's.
    static func tcmbXML(_ data: Data) -> [FXRate] {
        let parser = TCMBParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse(), let day = parser.day,
              let euro = parser.liraPerUnit["EUR"], euro > 0 else { return [] }
        var result = [FXRate(day: day, currency: "TRY", perEuro: euro, source: .tcmb)]
        for (code, lira) in parser.liraPerUnit where code != "EUR" && lira > 0 {
            result.append(FXRate(day: day, currency: code, perEuro: euro / lira, source: .tcmb))
        }
        return result.sorted { $0.currency < $1.currency }
    }

    /// World Bank `?format=json`: `[meta, [{date, value}, …]]`.
    static func worldBankJSON(_ data: Data, country: String) -> [InflationRate] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              root.count > 1, let rows = root[1] as? [[String: Any]] else { return [] }
        return rows.compactMap { row in
            guard let year = Int(row["date"] as? String ?? ""),
                  let value = row["value"] as? NSNumber else { return nil }
            return InflationRate(
                country: country, year: year,
                percent: Decimal(string: value.stringValue) ?? Decimal(value.doubleValue),
                source: .worldBank
            )
        }
        .sorted { $0.year < $1.year }
    }
}

private final class TCMBParser: NSObject, XMLParserDelegate {
    var day: String?
    var liraPerUnit: [String: Decimal] = [:]
    private var code: String?
    private var unit: Decimal = 1
    private var element = ""
    private var text = ""

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        element = name
        text = ""
        if name == "Tarih_Date", let us = attributes["Date"] {
            // "12/07/2026" — month first.
            let parts = us.split(separator: "/")
            if parts.count == 3 { day = "\(parts[2])-\(parts[0])-\(parts[1])" }
        }
        if name == "Currency" {
            code = attributes["CurrencyCode"] ?? attributes["Kod"]
            unit = 1
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "Unit":
            unit = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")) ?? 1
        case "ForexBuying":
            if let code, let rate = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")), unit > 0 {
                liraPerUnit[code] = rate / unit
            }
        case "Currency":
            code = nil
        default:
            break
        }
        text = ""
    }
}

// MARK: - Fetching

/// Fetches exchange rates and inflation from free public sources that need
/// no key and no account: the ECB data API, TCMB's daily bulletin and the
/// World Bank indicators API. Only currency and country codes are sent.
enum ReferenceDataFetcher {
    static func ecb(currencies: [String], since: Date) async throws -> [FXRate] {
        let wanted = Set(currencies.map { $0.uppercased() }).subtracting(["EUR"]).sorted()
        guard !wanted.isEmpty else { return [] }
        let day = CurrencyConverter.dayString(since)
        let url = URL(string: "https://data-api.ecb.europa.eu/service/data/EXR/D.\(wanted.joined(separator: "+")).EUR.SP00.A?startPeriod=\(day)&format=csvdata")!
        let (data, response) = try await URLSession.shared.data(from: url)
        try check(response)
        return ReferenceDataParser.ecbCSV(String(decoding: data, as: UTF8.self))
    }

    static func tcmbToday() async throws -> [FXRate] {
        let (data, response) = try await URLSession.shared.data(from: URL(string: "https://www.tcmb.gov.tr/kurlar/today.xml")!)
        try check(response)
        return ReferenceDataParser.tcmbXML(data)
    }

    static func worldBankInflation(country: String) async throws -> [InflationRate] {
        let code = country.uppercased().filter(\.isLetter)
        let url = URL(string: "https://api.worldbank.org/v2/country/\(code)/indicator/FP.CPI.TOTL.ZG?format=json&mrv=10")!
        let (data, response) = try await URLSession.shared.data(from: url)
        try check(response)
        return ReferenceDataParser.worldBankJSON(data, country: code)
    }

    private static func check(_ response: URLResponse) throws {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
    }
}
