//
//  ExchangeRateService.swift
//  CryptoSavingsTracker
//
//  Created by user on 26/07/2025.
//

import Foundation

// Import protocol definitions - this should be resolved by having them in the same module

class ExchangeRateService: ExchangeRateServiceProtocol {
    static let shared = ExchangeRateService()
    
    private var cachedRates: [String: [String: Double]] = [:]
    private var replacementRates: [String: ExchangeRateSnapshotEvidence] = [:]
    private var replacementCoinCatalog: (loadedAt: Date, idsBySymbol: [String: Set<String>])?
    private let cacheExpiration: TimeInterval
    private var lastFetchTime: [String: Date] = [:]
    private let cacheQueue = DispatchQueue(label: "com.cryptosavings.exchangerate.cache", attributes: .concurrent)
    private let apiKey: String
    private let userDefaults: UserDefaults

    private static let isoFiatCurrencyCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier).map { $0.uppercased() })
    
    private var isOffline = false
    
    // Map common crypto symbols to CoinGecko IDs.
    // Note: this is only used for the "base asset" side of CoinGecko queries (ids=...), not for vs_currencies.
    private static let cryptoIdMap: [String: String] = [
        "BTC": "bitcoin",
        "ETH": "ethereum",
        "USDT": "tether",
        "BNB": "binancecoin",
        "SOL": "solana",
        "USDC": "usd-coin",
        "XRP": "ripple",
        "ADA": "cardano",
        "DOGE": "dogecoin",
        "TRX": "tron",
        "AVAX": "avalanche-2",
        "DOT": "polkadot",
        "MATIC": "matic-network",
        "POL": "polygon-ecosystem-token",
        "LINK": "chainlink",
        "SHIB": "shiba-inu",
        "LTC": "litecoin",
        "BCH": "bitcoin-cash",
        "ALGO": "algorand",
        "XLM": "stellar",
        "UNI": "uniswap"
    ]

    private var coinGeckoHeaders: [String: String] {
        var headers = ["accept": "application/json"]
        if hasValidConfiguration() { headers["x-cg-demo-api-key"] = apiKey }
        return headers
    }

    private static func normalizedCurrencyCode(_ code: String) -> String {
        code.uppercased()
    }

    private static func coinGeckoId(forCryptoSymbol symbol: String) -> String {
        let upper = normalizedCurrencyCode(symbol)
        return cryptoIdMap[upper] ?? upper.lowercased()
    }
    
    private static func loadAPIKey() -> String {
        guard KeychainManager.usesProviderCredentials else { return "YOUR_COINGECKO_API_KEY" }

        // Try to get API key from Keychain first
        if let keychainKey = KeychainManager.coinGeckoAPIKey {
            return keychainKey
        }
        
        // Fall back to Config.plist and migrate if found
        guard let path = Bundle.main.path(forResource: "Config", ofType: "plist"),
              let plist = NSDictionary(contentsOfFile: path),
              let key = plist["CoinGeckoAPIKey"] as? String else {
            // API key not found in Config.plist - using placeholder
            return "YOUR_COINGECKO_API_KEY"
        }
        
        // Migrate to Keychain if we have a valid key
        if !key.isEmpty && key != "YOUR_COINGECKO_API_KEY" {
            try? KeychainManager.storeAPIKey(key, for: "coingecko")
            AppLog.info("Migrated CoinGecko API key to Keychain", category: .api)
        }
        
        return key
    }
    
    init(
        apiKey: String? = nil,
        userDefaults: UserDefaults = .standard,
        cacheExpiration: TimeInterval = 300
    ) {
        self.apiKey = apiKey ?? Self.loadAPIKey()
        self.userDefaults = userDefaults
        self.cacheExpiration = cacheExpiration
        loadCachedData()
    }

    func fetchRate(from: String, to: String) async throws -> Double {
        let canonicalFrom = Self.normalizedCurrencyCode(from)
        let canonicalTo = Self.normalizedCurrencyCode(to)

        #if DEBUG
        if let fixture = Self.cashFlowTestQuote(from: canonicalFrom, to: canonicalTo) {
            return Double(bitPattern: fixture.rate)
        }
        #endif

        // Track this pair for staleness checking by refreshRatesIfStale()
        trackPair(from: canonicalFrom, to: canonicalTo)

        if canonicalFrom == canonicalTo {
            return 1.0
        }

        // Fast-path stablecoin pegs to avoid unnecessary network calls and keep the app usable offline.
        // This intentionally errs on "good UX" over minor peg deviations.
        let usdPegged: Set<String> = ["USD", "USDT", "USDC"]
        if usdPegged.contains(canonicalFrom), usdPegged.contains(canonicalTo) {
            return 1.0
        }
        
        if let cachedRate = getCachedRate(from: canonicalFrom, to: canonicalTo) {
            return cachedRate
        }
        
        let rate = try await fetchRateFromAPI(from: canonicalFrom, to: canonicalTo)
        cacheRate(from: canonicalFrom, to: canonicalTo, rate: rate)
        
        return rate
    }

    /// These estimates come only from a market quote for an identified coin.
    /// Confirmation always bypasses the preview cache and any synthetic peg.
    func cashReplacementRate(from: String, to: String, refresh: Bool) async throws -> ExchangeRateSnapshotEvidence {
        let pair = CurrencyPair(from: from, to: to)
        guard !isOffline, !pair.from.isEmpty, !Asset.isFiatCurrency(pair.from), Asset.isFiatCurrency(pair.to) else {
            throw ExchangeRateError.rateNotAvailable
        }
        #if DEBUG
        if let fixture = Self.cashFlowTestQuote(from: pair.from, to: pair.to) { return fixture }
        #endif

        if !refresh, let cached = cacheQueue.sync(execute: { replacementRates[pair.canonicalKey] }),
           let timestamp = cached.timestamp,
           abs(Date(timeIntervalSinceReferenceDate: Double(bitPattern: timestamp)).timeIntervalSinceNow) < cacheExpiration {
            return cached
        }

        await waitForRateProvider(from: pair.from, to: pair.to)
        let coinID = try await replacementCoinID(for: pair.from)
        let response = try await simplePriceData(coinID: coinID, to: pair.to, includeMarketTimestamp: true)
        try Task.checkCancellation()
        guard (200..<300).contains(response.status),
              let prices = try JSONDecoder().decode([String: [String: Double]].self, from: response.data)[coinID],
              let rate = prices[pair.to.lowercased()], rate.isFinite, rate > 0,
              let timestamp = prices["last_updated_at"], timestamp.isFinite else {
            throw ExchangeRateError.rateNotAvailable
        }
        let marketUpdatedAt = Date(timeIntervalSince1970: timestamp)
        guard abs(marketUpdatedAt.timeIntervalSinceNow) < cacheExpiration else {
            throw ExchangeRateError.rateNotAvailable
        }
        let evidence = ExchangeRateSnapshotEvidence(
            from: pair.from, to: pair.to, rate: rate, timestamp: marketUpdatedAt
        )
        cacheQueue.sync(flags: .barrier) {
            replacementRates[pair.canonicalKey] = evidence
        }
        return evidence
    }

    private func replacementCoinID(for symbol: String) async throws -> String {
        if let known = Self.cryptoIdMap[symbol] { return known }

        let catalog = try await replacementCatalog()
        guard let matches = catalog[symbol], matches.count == 1, let coinID = matches.first else {
            throw ExchangeRateError.rateNotAvailable
        }
        return coinID
    }

    private func replacementCatalog() async throws -> [String: Set<String>] {
        let cached = cacheQueue.sync { replacementCoinCatalog }
        if let cached, Date().timeIntervalSince(cached.loadedAt) < 6 * 60 * 60 {
            return cached.idsBySymbol
        }

        let url = URL(string: "https://api.coingecko.com/api/v3/coins/list")!
        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.allHTTPHeaderFields = coinGeckoHeaders
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw ExchangeRateError.rateNotAvailable
        }

        struct CoinSymbol: Decodable {
            let id: String
            let symbol: String
        }
        let coins = try JSONDecoder().decode([CoinSymbol].self, from: data)
        var idsBySymbol: [String: Set<String>] = [:]
        for coin in coins where !coin.id.isEmpty && !coin.symbol.isEmpty {
            idsBySymbol[coin.symbol.uppercased(), default: []].insert(coin.id)
        }
        guard !idsBySymbol.isEmpty else { throw ExchangeRateError.rateNotAvailable }
        cacheQueue.sync(flags: .barrier) {
            replacementCoinCatalog = (loadedAt: Date(), idsBySymbol: idsBySymbol)
        }
        return idsBySymbol
    }
    
    private func getCachedRate(from: String, to: String) -> Double? {
        let cacheKey = "\(from)-\(to)"
        return cacheQueue.sync {
            if let lastFetch = lastFetchTime[cacheKey],
               Date().timeIntervalSince(lastFetch) < cacheExpiration,
               let rate = cachedRates[from]?[to] {
                return rate
            }
            return nil
        }
    }
    
    private func cacheRate(from: String, to: String, rate: Double) {
        let cacheKey = "\(from)-\(to)"

        cacheQueue.sync(flags: .barrier) {
            if cachedRates[from] == nil {
                cachedRates[from] = [:]
            }
            cachedRates[from]?[to] = rate
            lastFetchTime[cacheKey] = Date()
        }
        saveCachedData()
    }
    
    private func waitForRateProvider(from: String, to: String) async {
        if StartupThrottler.shared.shouldThrottleAPICall() {
            AppLog.info("Startup throttling in effect, delaying rate fetch for \(from)->\(to)", category: .exchangeRate)
            await StartupThrottler.shared.waitForStartup()
        }
    }

    private func fetchRateFromAPI(from: String, to: String) async throws -> Double {
        await waitForRateProvider(from: from, to: to)

        let fromUppercase = from.uppercased()
        let toUppercase = to.uppercased()

        let fromIsFiat = Self.isoFiatCurrencyCodes.contains(fromUppercase)
        let toIsFiat = Self.isoFiatCurrencyCodes.contains(toUppercase)
        
        // Check if both are fiat currencies - if so, use cross-conversion through USDT
        if fromIsFiat && toIsFiat {
            return try await fetchCrossRate(from: from, to: to, through: "USDT")
        }

        // Crypto ↔ Fiat
        if !fromIsFiat && toIsFiat {
            return try await fetchDirectRate(from: from, to: to)
        }
        if fromIsFiat && !toIsFiat {
            // Fiat -> Crypto = 1 / (Crypto -> Fiat)
            let cryptoInFiat = try await fetchDirectRate(from: to, to: from)
            guard cryptoInFiat > 0 else { throw ExchangeRateError.rateNotAvailable }
            return 1.0 / cryptoInFiat
        }

        // Crypto ↔ Crypto (including stablecoins like USDT): compute via USD to avoid unsupported vs_currency codes.
        return try await fetchCryptoToCryptoRateViaUSD(from: from, to: to)
    }
    
    private func simplePriceData(
        coinID: String, to: String, includeMarketTimestamp: Bool = false
    ) async throws -> (data: Data, status: Int) {
        let url = URL(string: "https://api.coingecko.com/api/v3/simple/price")!
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "vs_currencies", value: to.lowercased()),
            URLQueryItem(name: "ids", value: coinID),
        ]
        if includeMarketTimestamp {
            queryItems.append(URLQueryItem(name: "include_last_updated_at", value: "true"))
            queryItems.append(URLQueryItem(name: "precision", value: "full"))
        }
        components.queryItems = components.queryItems.map { $0 + queryItems } ?? queryItems

        var request = URLRequest(url: components.url!)
        if includeMarketTimestamp { request.cachePolicy = .reloadIgnoringLocalCacheData }
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.allHTTPHeaderFields = coinGeckoHeaders

        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? -1)
    }

    private func fetchDirectRate(from: String, to: String) async throws -> Double {
        let fromId = Self.coinGeckoId(forCryptoSymbol: from)
        let (data, status) = try await simplePriceData(coinID: fromId, to: to)
        
        // Parse response: { "bitcoin": { "usd": 45000 } }
        if let json = try JSONSerialization.jsonObject(with: data) as? [String: [String: Double]],
           let fromRates = json[fromId],
           let rate = fromRates[to.lowercased()] {
            return rate
        }

        // Fallback: try coins/markets to handle cases where simple/price omits the pair
        if let marketsRate = try await fetchRateFromMarkets(id: fromId, to: to) {
            return marketsRate
        }
        
        AppLog.warning("Rate not available in response for \(fromId) to \(to). HTTP \(status). Response: \(String(data: data, encoding: .utf8) ?? "nil")", category: .exchangeRate)
        throw ExchangeRateError.rateNotAvailable
    }

    private func fetchCryptoToCryptoRateViaUSD(from: String, to: String) async throws -> Double {
        let fromId = Self.coinGeckoId(forCryptoSymbol: from)
        let toId = Self.coinGeckoId(forCryptoSymbol: to)

        let url = URL(string: "https://api.coingecko.com/api/v3/simple/price")!
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        components.queryItems = [
            URLQueryItem(name: "vs_currencies", value: "usd"),
            URLQueryItem(name: "ids", value: "\(fromId),\(toId)")
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.allHTTPHeaderFields = coinGeckoHeaders

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1

        guard
            let json = try JSONSerialization.jsonObject(with: data) as? [String: [String: Double]],
            let fromUsd = json[fromId]?["usd"],
            let toUsd = json[toId]?["usd"],
            fromUsd > 0,
            toUsd > 0
        else {
            AppLog.warning("Crypto cross rate not available for \(from)->\(to) via USD. HTTP \(status). Response: \(String(data: data, encoding: .utf8) ?? "nil")", category: .exchangeRate)
            throw ExchangeRateError.rateNotAvailable
        }

        return fromUsd / toUsd
    }

    // Some assets (or temporarily missing pairs) are available via /coins/markets even when /simple/price omits them.
    private func fetchRateFromMarkets(id: String, to: String) async throws -> Double? {
        guard !id.isEmpty else { return nil }

        let url = URL(string: "https://api.coingecko.com/api/v3/coins/markets")!
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        components.queryItems = [
            URLQueryItem(name: "vs_currency", value: to.lowercased()),
            URLQueryItem(name: "ids", value: id),
            URLQueryItem(name: "order", value: "market_cap_desc"),
            URLQueryItem(name: "per_page", value: "1"),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "sparkline", value: "false")
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.allHTTPHeaderFields = coinGeckoHeaders

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1

        struct MarketRate: Decodable {
            let current_price: Double?
        }

        do {
            let markets = try JSONDecoder().decode([MarketRate].self, from: data)
            if let price = markets.first?.current_price, price > 0 {
                return price
            } else {
                AppLog.warning("Market rate missing/zero for \(id)->\(to). HTTP \(status). Response: \(String(data: data, encoding: .utf8) ?? "nil")", category: .exchangeRate)
            }
        } catch {
            AppLog.warning("Failed to decode market rate for \(id)->\(to). HTTP \(status). Error: \(error.localizedDescription). Response: \(String(data: data, encoding: .utf8) ?? "nil")", category: .exchangeRate)
        }

        return nil
    }
    
    private func fetchCrossRate(from: String, to: String, through intermediary: String) async throws -> Double {
        // Get both rates: from -> intermediary and intermediary -> to
        // Then calculate: from -> to = (1 / (intermediary -> from)) * (intermediary -> to)
        
        let intermediaryLower = intermediary.lowercased()
        
        // Fetch both currencies' rates against the intermediary
        let url = URL(string: "https://api.coingecko.com/api/v3/simple/price")!
        var components = URLComponents(url: url, resolvingAgainstBaseURL: true)!
        
        // For USDT, we need to use "tether" as the ID
        let intermediaryId = intermediary == "USDT" ? "tether" : intermediaryLower
        
        let queryItems: [URLQueryItem] = [
            URLQueryItem(name: "ids", value: intermediaryId),
            URLQueryItem(name: "vs_currencies", value: "\(from.lowercased()),\(to.lowercased())")
        ]
        components.queryItems = queryItems

        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 10
        request.allHTTPHeaderFields = coinGeckoHeaders

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        
        // Parse response: { "tether": { "usd": 1.0, "eur": 0.85 } }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: [String: Double]],
              let intermediaryRates = json[intermediaryId],
              let fromRate = intermediaryRates[from.lowercased()],
              let toRate = intermediaryRates[to.lowercased()],
              fromRate > 0 else {
            AppLog.warning("Cross rate not available for \(from)->\(to) via \(intermediary). HTTP \(status). Response: \(String(data: data, encoding: .utf8) ?? "nil")", category: .exchangeRate)
            throw ExchangeRateError.rateNotAvailable
        }
        
        // Calculate cross rate: from -> to = toRate / fromRate
        // This works because: 1 USDT = fromRate FROM, and 1 USDT = toRate TO
        // So: 1 FROM = 1/fromRate USDT = (toRate/fromRate) TO
        let crossRate = toRate / fromRate
        
        
        return crossRate
    }
    
    private func saveCachedData() {
        let snapshot = cacheQueue.sync { (cachedRates, lastFetchTime) }
        if let ratesData = try? JSONEncoder().encode(snapshot.0) {
            userDefaults.set(ratesData, forKey: "cached_exchange_rates")
        }
        
        if let timesData = try? JSONEncoder().encode(snapshot.1) {
            userDefaults.set(timesData, forKey: "cached_fetch_times")
        }
    }
    
    private func loadCachedData() {
        var loadedRates: [String: [String: Double]] = [:]
        var loadedTimes: [String: Date] = [:]
        if let ratesData = userDefaults.data(forKey: "cached_exchange_rates"),
           let rates = try? JSONDecoder().decode([String: [String: Double]].self, from: ratesData) {
            loadedRates = rates
        }
        
        if let timesData = userDefaults.data(forKey: "cached_fetch_times"),
           let times = try? JSONDecoder().decode([String: Date].self, from: timesData) {
            loadedTimes = times
        }

        cacheQueue.sync(flags: .barrier) {
            cachedRates = loadedRates
            lastFetchTime = loadedTimes
        }
    }
    
    // MARK: - Fallback Rates
    private func getFallbackRate(from: String, to: String) -> Double? {
        // NEVER return fake rates - this is dangerous for financial calculations
        // Only return nil to indicate rate is unavailable
        return nil
    }
    
    // MARK: - Error Recovery Support
    func hasValidConfiguration() -> Bool {
        return apiKey != "YOUR_COINGECKO_API_KEY" && !apiKey.isEmpty
    }
    
    func setOfflineMode(_ offline: Bool) {
        isOffline = offline
        if offline {
            AppLog.info("Exchange rate service operating in offline mode", category: .api)
        }
    }

    // MARK: - Freshness Pipeline Support

    /// Set of currency pairs that have been fetched during the current session.
    /// Used by `refreshRatesIfStale()` to know which pairs to check.
    private var trackedPairs: Set<String> = []

    /// Triggers a rate fetch for all tracked pairs whose cache has expired.
    /// No-op if all rates are still fresh. Posts `exchangeRatesDidRefresh`
    /// after any successful fetch batch.
    func refreshRatesIfStale() async {
        let stalePairs = cacheQueue.sync { () -> [(String, String)] in
            var result: [(String, String)] = []
            let timestamp = Date()
            for key in trackedPairs {
                let parts = key.split(separator: "→")
                guard parts.count == 2 else { continue }
                let from = String(parts[0])
                let to = String(parts[1])
                let cacheKey = "\(from)-\(to)"
                let isFresh = lastFetchTime[cacheKey].map {
                    timestamp.timeIntervalSince($0) < cacheExpiration
                } ?? false
                let hasRate = cachedRates[from]?[to] != nil
                if !isFresh || !hasRate {
                    result.append((from, to))
                }
            }
            return result
        }

        guard !stalePairs.isEmpty else { return }

        var refreshedPairs: Set<String> = []
        var refreshedRates: [String: Decimal] = [:]
        for (from, to) in stalePairs {
            do {
                let refreshedRate = try await fetchRate(from: from, to: to)
                let pairKey = CurrencyPair.canonicalKey(from: from, to: to)
                refreshedPairs.insert(pairKey)
                refreshedRates[pairKey] = Decimal(refreshedRate)
            } catch {
                AppLog.warning("Failed to refresh stale rate \(from)→\(to): \(error)", category: .api)
            }
        }

        if !refreshedPairs.isEmpty {
            NotificationCenter.default.post(
                name: .exchangeRatesDidRefresh,
                object: self,
                userInfo: [
                    "refreshedPairs": refreshedPairs,
                    "refreshedRates": refreshedRates,
                    "rateSnapshotTimestamp": Date()
                ]
            )
        }
    }

    func rateSnapshotTimestamp(for pairs: Set<String>) -> Date? {
        cacheQueue.sync {
            let timestamps: [Date] = pairs.compactMap { pairKey -> Date? in
                let components = pairKey.split(separator: "→", maxSplits: 1).map(String.init)
                guard components.count == 2 else { return nil }
                return lastFetchTime["\(components[0].uppercased())-\(components[1].uppercased())"]
            }
            return timestamps.min()
        }
    }

    func rateSnapshotEvidence(from: String, to: String) -> ExchangeRateSnapshotEvidence? {
        let canonicalFrom = Self.normalizedCurrencyCode(from)
        let canonicalTo = Self.normalizedCurrencyCode(to)
        #if DEBUG
        if let fixture = Self.cashFlowTestQuote(from: canonicalFrom, to: canonicalTo) { return fixture }
        #endif
        let usdPegged: Set<String> = ["USD", "USDT", "USDC"]

        if canonicalFrom == canonicalTo
            || (usdPegged.contains(canonicalFrom) && usdPegged.contains(canonicalTo)) {
            return ExchangeRateSnapshotEvidence(
                from: canonicalFrom,
                to: canonicalTo,
                rate: 1,
                timestamp: nil
            )
        }

        return cacheQueue.sync {
            let cacheKey = "\(canonicalFrom)-\(canonicalTo)"
            guard
                let timestamp = lastFetchTime[cacheKey],
                Date().timeIntervalSince(timestamp) < cacheExpiration,
                let rate = cachedRates[canonicalFrom]?[canonicalTo]
            else {
                return nil
            }
            return ExchangeRateSnapshotEvidence(
                from: canonicalFrom,
                to: canonicalTo,
                rate: rate,
                timestamp: timestamp
            )
        }
    }

    #if DEBUG
    private static func cashFlowTestQuote(from: String, to: String) -> ExchangeRateSnapshotEvidence? {
        let rate: Double
        switch (from, to) {
        case ("GBP", "EUR") where UITestRevolutAllocationFixture.isEnabled:
            rate = 1.25
        case ("USDT", "EUR") where UITestFlags.shouldSeedCashFlow || UITestFlags.shouldSeedCashReplacementPairs:
            rate = 0.90
        case ("BTC", "GBP") where UITestFlags.shouldSeedCashReplacementPairs:
            rate = 50_000
        case ("BTC", "EUR") where UITestFlags.shouldSeedCashReplacementPairs:
            rate = 60_000
        case ("ETH", "GBP") where UITestFlags.shouldSeedCashReplacementPairs:
            rate = 2_000
        case ("ETH", "EUR") where UITestFlags.shouldSeedCashReplacementPairs:
            rate = 2_500
        case ("EUR", "GBP") where UITestFlags.shouldSeedCashReplacementPairs:
            rate = 0.85
        default:
            return nil
        }
        return ExchangeRateSnapshotEvidence(from: from, to: to, rate: rate, timestamp: Date())
    }
    #endif

    /// Track a currency pair for staleness checking by `refreshRatesIfStale()`.
    private func trackPair(from: String, to: String) {
        let key = "\(from.uppercased())→\(to.uppercased())"
        _ = cacheQueue.sync(flags: .barrier) {
            trackedPairs.insert(key)
        }
    }
}

enum ExchangeRateError: LocalizedError {
    case rateNotAvailable
    case networkError
    case rateLimitExceeded
    case apiKeyMissing
    
    var errorDescription: String? {
        switch self {
        case .rateNotAvailable:
            return "Exchange rate temporarily unavailable. Please check your internet connection."
        case .networkError:
            return "Network error. Please try again later."
        case .rateLimitExceeded:
            return "API rate limit exceeded. Please wait before trying again."
        case .apiKeyMissing:
            return "API key not configured. Please add your CoinGecko API key in settings."
        }
    }
}
