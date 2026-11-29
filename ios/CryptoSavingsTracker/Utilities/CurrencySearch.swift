import Foundation

enum CurrencySearch {
    private static let isoFiatCurrencyCodes = Set(Locale.Currency.isoCurrencies.map { $0.identifier.uppercased() })

    static func fiatCoins(from codes: [String]) -> [CoinInfo] {
        codes.filter { isoFiatCurrencyCodes.contains($0.uppercased()) }
            .map { CoinInfo(id: $0.lowercased(), symbol: $0, name: $0) }
    }

    static func fiatCatalog(from quoteCurrencies: [String]) -> [CoinInfo] {
        fiatCoins(from: Set(quoteCurrencies.map { $0.uppercased() }).union(RevolutCurrency.holdings).sorted())
    }

    static func rankedMatches(
        in coins: [CoinInfo],
        query: String,
        localizedSymbolOnly: Bool = false
    ) -> [CoinInfo] {
        guard !query.isEmpty else { return coins }

        let search = query.lowercased()
        let matches: [(coin: CoinInfo, rank: (Int, Int, Int, Int, String))] = coins.compactMap { coin in
            let symbol = coin.symbol.lowercased()
            let name = coin.name.lowercased()
            let matchesQuery = localizedSymbolOnly
                ? coin.symbol.localizedCaseInsensitiveContains(query)
                : symbol.contains(search) || name.contains(search)
            guard matchesQuery else { return nil }

            // Keep all tie-breakers when two coins share a higher-priority match.
            let rank = (
                symbol == search ? 0 : 1,
                name == search ? 0 : 1,
                symbol.hasPrefix(search) ? 0 : 1,
                name.hasPrefix(search) ? 0 : 1,
                symbol
            )
            return (coin, rank)
        }
        return matches.sorted { $0.rank < $1.rank }.map(\.coin)
    }
}
