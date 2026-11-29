import Testing
@testable import CryptoSavingsTracker

@MainActor
struct CurrencySearchTests {
    @Test
    func ranksExactTickerThenExactNameThenTickerAndNamePrefixes() {
        let coins = [
            CoinInfo(id: "unmatched", symbol: "EUR", name: "Euro"),
            CoinInfo(id: "substring", symbol: "A", name: "Orbit"),
            CoinInfo(id: "name-prefix", symbol: "B", name: "Bitcoin"),
            CoinInfo(id: "ticker-prefix", symbol: "bItC", name: "Other"),
            CoinInfo(id: "both-prefixes", symbol: "BITZ", name: "Bit Zone"),
            CoinInfo(id: "name", symbol: "C", name: "bit"),
            CoinInfo(id: "ticker", symbol: "BIT", name: "Other"),
            CoinInfo(id: "both-exact", symbol: "bit", name: "BIT")
        ]

        let results = CurrencySearch.rankedMatches(in: coins, query: "bIt")

        #expect(results.map(\.id) == [
            "both-exact", "ticker", "name", "both-prefixes", "ticker-prefix", "name-prefix", "substring"
        ])
    }

    @Test
    func ordersEqualRanksByTickerAndKeepsEqualTickersInInputOrder() {
        let coins = [
            CoinInfo(id: "duplicate-2", symbol: "BITZ", name: "Bit Zeta"),
            CoinInfo(id: "duplicate-1", symbol: "bitz", name: "Bit Alpha"),
            CoinInfo(id: "earlier", symbol: "bitA", name: "Bit Alpha")
        ]

        #expect(CurrencySearch.rankedMatches(in: coins, query: "bit").map(\.id) == [
            "earlier", "duplicate-2", "duplicate-1"
        ])
        #expect(CurrencySearch.rankedMatches(in: coins, query: "").map(\.id) == coins.map(\.id))
        #expect(CurrencySearch.rankedMatches(in: coins, query: " bit ").isEmpty)
    }

    @Test
    func convertsOnlyISOFiatCodesAndPreservesTheirOrderAndSpelling() {
        let coins = CurrencySearch.fiatCoins(from: ["USD", "BTC", "eUr", "usd", "NOT_ISO"])
        #expect(coins.map(\.id) == ["usd", "eur", "usd"])
        #expect(coins.map(\.symbol) == ["USD", "eUr", "usd"])
        #expect(coins.map(\.name) == coins.map(\.symbol))
    }

    @Test
    func fiatCatalogIncludesAllRevolutHoldingsWithoutQuoteData() {
        let offline = CurrencySearch.fiatCatalog(from: [])
        #expect(offline.count == 39)
        #expect(Set(offline.map(\.symbol)).isSuperset(of: ["GBP", "JPY", "RON", "COP"]))
        let quoted = CurrencySearch.fiatCatalog(from: ["gbp", "BRL", "BTC"])
        #expect(quoted.count == 40)
        #expect(quoted.contains { $0.symbol == "BRL" })
        #expect(!quoted.contains { $0.symbol == "BTC" })
    }

    @Test
    func searchesFiatSymbolsWithLocalizedComparison() {
        let coins = CurrencySearch.fiatCoins(from: ["USD", "CAD", "SEK"])
        let results = CurrencySearch.rankedMatches(in: coins, query: "ſ", localizedSymbolOnly: true)

        #expect(results.map(\.id) == ["sek", "usd"])
        #expect(CurrencySearch.rankedMatches(in: coins, query: "ſ").isEmpty)
    }
}
