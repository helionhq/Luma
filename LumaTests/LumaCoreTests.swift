import Foundation
import Testing
import UIKit
@testable import Luma

@Suite("PKR Formatting")
struct PKRFormatterTests {
    @Test(arguments: [
        (0, "0"),
        (350, "350"),
        (1_850, "1,850"),
        (42_750, "42,750"),
        (285_000, "285,000"),
        (1_248_050, "1,248,050")
    ])
    func `formats whole PKR integers with thousand separators`(amount: Int, expected: String) {
        #expect(PKRFormatter.number(amount) == expected)
    }

    @Test func `formats signed income and expense with typographic minus`() {
        #expect(PKRFormatter.signed(350, isIncome: false) == "\u{2212} Rs 350")
        #expect(PKRFormatter.signed(285_000, isIncome: true) == "+ Rs 285,000")
        #expect(PKRFormatter.delta(198_580) == "+ Rs 198,580")
        #expect(PKRFormatter.delta(-12_400) == "\u{2212} Rs 12,400")
    }

    @Test func `formats relative transaction days without clock times`() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        let ref = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15)))
        let yesterday = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 9)))
        let earlier = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 21)))

        #expect(PKRFormatter.relativeDay(ref, reference: ref, calendar: cal) == "Today")
        #expect(PKRFormatter.relativeDay(yesterday, reference: ref, calendar: cal) == "Yesterday")
        #expect(PKRFormatter.relativeDay(earlier, reference: ref, calendar: cal) == "Dec 11")
    }

    @Test func `strictly parses whole PKR amounts and rejects decimal notation`() {
        #expect(PKRFormatter.parseAmount("1850") == 1_850)
        #expect(PKRFormatter.parseAmount("Rs 1,248,050") == 1_248_050)
        #expect(PKRFormatter.parseAmount("-5,000", allowNegative: true) == -5_000)
        #expect(PKRFormatter.parseAmount("-500", allowNegative: false) == nil)
        #expect(PKRFormatter.parseAmount("12.50") == nil)
        #expect(PKRFormatter.parseAmount("12.50", allowNegative: true) == nil)
        #expect(PKRFormatter.parseAmount("abc") == nil)
    }
}

@Suite("Ledger Calculations")
struct LedgerCalculatorTests {
    @Test func `computes period money in and money out while excluding internal transfers`() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        let dec14 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 14)))
        let dec11 = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 11)))
        let nov20 = try #require(cal.date(from: DateComponents(year: 2026, month: 11, day: 20)))

        let items: [TransactionMetricsItem] = [
            .init(amount: 285_000, kind: .income, date: dec14),
            .init(amount: 2_000, kind: .income, date: dec11),
            .init(amount: 1_850, kind: .expense, date: dec14),
            .init(amount: 640, kind: .expense, date: dec11),
            .init(amount: 25_000, kind: .transfer, date: dec14),
            .init(amount: 50_000, kind: .expense, date: nov20)
        ]

        let thisMonth = LedgerCalculator.flowSummary(for: items, in: .thisMonth, reference: dec14, calendar: cal)
        #expect(thisMonth.moneyIn == 287_000)
        #expect(thisMonth.moneyInCount == 2)
        #expect(thisMonth.moneyOut == 2_490)
        #expect(thisMonth.moneyOutCount == 2)
        #expect(thisMonth.netChange == 284_510)

        let lastMonth = LedgerCalculator.flowSummary(for: items, in: .lastMonth, reference: dec14, calendar: cal)
        #expect(lastMonth.moneyOut == 50_000)
        #expect(lastMonth.moneyOutCount == 1)

        let allTime = LedgerCalculator.flowSummary(for: items, in: .allTime, reference: dec14, calendar: cal)
        #expect(allTime.moneyOut == 52_490)
        #expect(allTime.moneyOutCount == 3)
    }
}

@Suite("Nebius GLM 5.3 Flash Parsing")
struct NebiusLLMServiceTests {
    @Test func `parses fenced JSON with multiple transactions and brand hints`() throws {
        let raw = """
        ```json
        {
          "status_summary": "Logging Rs 1,850 at KFC…",
          "transactions": [
            {
              "title": "KFC",
              "amount": 1850,
              "kind": "expense",
              "account_name": "Cash",
              "destination_account_name": null,
              "category": "Food",
              "date_iso": "2026-12-14",
              "note": "Zinger box",
              "is_recognized_brand": true,
              "brand_domain": "https://kfc.com.pk/menu"
            },
            {
              "title": "Chai Dhaba",
              "amount": 350,
              "kind": "expense",
              "account_name": null,
              "destination_account_name": null,
              "category": "chai",
              "date_iso": "2026-12-14",
              "note": "",
              "is_recognized_brand": false,
              "brand_domain": null
            }
          ]
        }
        ```
        """

        let parsed = try NebiusLLMService.decodeStructuredResponse(raw)
        #expect(parsed.statusSummary == "Logging Rs 1,850 at KFC…")
        #expect(parsed.transactions.count == 2)

        let first = try #require(parsed.transactions.first)
        #expect(first.title == "KFC")
        #expect(first.amount == 1_850)
        #expect(first.kind == .expense)
        #expect(first.category == .food)
        #expect(first.isRecognizedBrand == true)
        #expect(first.brandDomain == "kfc.com.pk")

        let second = parsed.transactions[1]
        #expect(second.title == "Chai Dhaba")
        #expect(second.category == .food)
        #expect(second.isRecognizedBrand == false)
        #expect(second.accountName == nil)
    }

    @Test func `rejects out-of-range AI amounts without crashing`() {
        let raw = """
        {
          "status_summary": "Logging…",
          "transactions": [
            {
              "title": "Overflow",
              "amount": 1e20,
              "kind": "expense",
              "category": "Other",
              "date_iso": "2026-12-14",
              "note": "",
              "is_recognized_brand": false
            }
          ]
        }
        """

        #expect(throws: NebiusLLMError.self) {
            _ = try NebiusLLMService.decodeStructuredResponse(raw)
        }
    }

    @Test func `parses ISO dates using Gregorian calendar`() throws {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        let ref = try #require(greg.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))

        let parsed = NebiusLLMService.parseISODay("2026-12-11", fallback: ref, calendar: greg)
        let comps = greg.dateComponents([.year, .month, .day], from: parsed)
        #expect(comps.year == 2026)
        #expect(comps.month == 12)
        #expect(comps.day == 11)
    }

    @Test func `decodes agent tool calls and log_transaction arguments`() throws {
        let responseJSON = """
        {
          "choices": [
            {
              "message": {
                "role": "assistant",
                "content": "",
                "tool_calls": [
                  {
                    "id": "call_123",
                    "type": "function",
                    "function": {
                      "name": "log_transaction",
                      "arguments": "{\\"title\\":\\"KFC\\",\\"amount\\":1850,\\"kind\\":\\"expense\\",\\"category\\":\\"Food\\",\\"date_iso\\":\\"2026-12-14\\",\\"is_recognized_brand\\":true,\\"brand_domain\\":\\"kfc.com.pk\\"}"
                    }
                  }
                ]
              }
            }
          ]
        }
        """

        let step = try NebiusLLMService.decodeAgentStepResponse(Data(responseJSON.utf8))
        #expect(step.toolCalls.count == 1)
        let call = try #require(step.toolCalls.first)
        #expect(call.name == "log_transaction")

        let draft = try NebiusLLMService.decodeLogTransactionArguments(call.argumentsJSON)
        #expect(draft.title == "KFC")
        #expect(draft.amount == 1_850)
        #expect(draft.kind == .expense)
        #expect(draft.category == .food)
        #expect(draft.isRecognizedBrand == true)
        #expect(draft.brandDomain == "kfc.com.pk")
    }

    @Test func `decodes multiple parallel tool calls with null content and object arguments`() throws {
        let responseJSON = """
        {
          "choices": [
            {
              "message": {
                "role": "assistant",
                "content": null,
                "tool_calls": [
                  {
                    "type": "function",
                    "function": {
                      "name": "log_transaction",
                      "arguments": {"title": "KFC", "amount": 1850, "kind": "expense", "category": "Food"}
                    }
                  },
                  {
                    "id": "call_2",
                    "type": "function",
                    "function": {
                      "name": "log_transaction",
                      "arguments": "{\\"title\\":\\"Careem\\",\\"amount\\":640,\\"kind\\":\\"expense\\",\\"category\\":\\"Transport\\"}"
                    }
                  }
                ]
              }
            }
          ]
        }
        """

        let step = try NebiusLLMService.decodeAgentStepResponse(Data(responseJSON.utf8))
        #expect(step.assistantText.isEmpty)
        #expect(step.toolCalls.count == 2)
        #expect(!step.toolCalls[0].id.isEmpty)
        #expect(step.toolCalls[1].id == "call_2")

        let first = try NebiusLLMService.decodeLogTransactionArguments(step.toolCalls[0].argumentsJSON)
        let second = try NebiusLLMService.decodeLogTransactionArguments(step.toolCalls[1].argumentsJSON)
        #expect(first.title == "KFC")
        #expect(first.amount == 1_850)
        #expect(second.title == "Careem")
        #expect(second.amount == 640)
    }

    @Test func `exposes full agent tool suite and maps LLM account kinds`() {
        let toolNames = Set(NebiusLLMService.toolDefinitions.compactMap { def -> String? in
            (def["function"] as? [String: Any])?["name"] as? String
        })
        let expected: Set<String> = [
            "log_transaction",
            "list_transactions",
            "get_ledger_summary",
            "edit_transaction",
            "delete_transaction",
            "list_accounts",
            "create_account",
            "update_account",
            "delete_account"
        ]
        #expect(expected.isSubset(of: toolNames))

        #expect(AccountKind.fromLLM("mobile_wallet") == .mobileWallet)
        #expect(AccountKind.fromLLM("Wallet") == .mobileWallet)
        #expect(AccountKind.fromLLM("cash") == .cash)
        #expect(AccountKind.fromLLM("bank") == .bank)
    }

    @Test func `builds system prompt with accounts and total balance`() {
        let prompt = NebiusLLMService.buildAgentSystemPrompt(
            accounts: [
                AccountContextItem(name: "Cash", kind: "Cash", balance: 15_000, isDefault: true),
                AccountContextItem(name: "Meezan Bank", kind: "Bank", balance: 100_000, isDefault: false)
            ]
        )
        #expect(prompt.contains("Rs 115,000"))
        #expect(prompt.contains("Meezan Bank"))
        #expect(prompt.contains("get_ledger_summary"))
        #expect(prompt.contains("delete_account"))
    }
}

@Suite("Motion & Overflow Safety")
struct MotionAndSafetyTests {
    @Test func `produces non-uniform shrinking arrival stagger capped under 200ms`() {
        let d0 = LumaMotion.arrivalStaggerDelay(for: 0)
        let d1 = LumaMotion.arrivalStaggerDelay(for: 1)
        let d2 = LumaMotion.arrivalStaggerDelay(for: 2)
        let d3 = LumaMotion.arrivalStaggerDelay(for: 3)
        let d10 = LumaMotion.arrivalStaggerDelay(for: 10)

        #expect(d0 == 0.0)
        #expect(d1 > d0 && d2 > d1 && d3 > d2)
        #expect((d2 - d1) < (d1 - d0))
        #expect(d10 <= 0.2)
    }

    @Test func `handles integer overflow safely in total balance calculation`() {
        let total = LedgerCalculator.totalBalance(accountBalances: [Int.max, 500])
        #expect(total == Int.max)
    }

    @Test func `prefers full-name account matches over short aliases and rejects ambiguity`() {
        let accounts = ["Spending Cash", "SadaPay Wallet", "Habib Bank Limited"]

        #expect(AccountMatcher.resolve(query: "SadaPay", accountNames: accounts) == .matched(index: 1))
        #expect(AccountMatcher.resolve(query: "SP", accountNames: accounts) == .matched(index: 1))
        #expect(AccountMatcher.resolve(query: "HBL", accountNames: accounts) == .matched(index: 2))
        #expect(AccountMatcher.resolve(query: "Spending Cash", accountNames: accounts) == .matched(index: 0))

        let ambiguousAccounts = ["Meezan Bank", "HBL Bank"]
        #expect(AccountMatcher.resolve(query: "Bank", accountNames: ambiguousAccounts) == .ambiguous(candidates: ["Meezan Bank", "HBL Bank"]))

        let shortVsLong = ["SP", "Spending Cash"]
        #expect(AccountMatcher.resolve(query: "Spending", accountNames: shortVsLong) == .matched(index: 1))
        #expect(AccountMatcher.resolve(query: "HBL Bank", accountNames: ["HBL", "Meezan Bank"]) == .matched(index: 0))
        #expect(AccountMatcher.resolve(query: "HBL", accountNames: ["Cash", "H.B.L Savings"]) == .matched(index: 1))
        #expect(AccountMatcher.resolve(query: "HBL", accountNames: ["Cash", "HBL-Savings"]) == .matched(index: 1))
    }

    @Test func `strictly rejects malformed or impossible ISO dates`() throws {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = try #require(TimeZone(secondsFromGMT: 0))

        #expect(NebiusLLMService.parseStrictISODay("2026-12-20", calendar: greg) != nil)
        #expect(NebiusLLMService.parseStrictISODay("2026-02-31", calendar: greg) == nil)
        #expect(NebiusLLMService.parseStrictISODay("2026-13-01", calendar: greg) == nil)
        #expect(NebiusLLMService.parseStrictISODay("not-a-date", calendar: greg) == nil)
    }

    @Test func `accepts wide brand logos while rejecting tiny tracking pixels`() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1

        let wideRenderer = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 32), format: format)
        let widePNG = try #require(wideRenderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 512, height: 32))
        }.pngData())
        #expect(LogoImageAnalyzer.processAndClassify(imageData: widePNG) != nil)

        let tinyRenderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16), format: format)
        let tinyPNG = try #require(tinyRenderer.image { ctx in
            UIColor.systemRed.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }.pngData())
        #expect(LogoImageAnalyzer.processAndClassify(imageData: tinyPNG) == nil)
    }
}

@Suite("On-Device Logo Cache")
struct LogoCacheTests {
    @Test func `stores, reads, reports stats, and invalidates cached logos on disk`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LumaLogoCacheTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let cache = LogoCache(directoryURL: tempDir)
        let slug = LogoCache.slug(for: "Meezan Bank")
        #expect(slug == "meezan-bank")

        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        await cache.store(CachedLogo(slug: slug, pngData: fakePNG, plate: .cover, source: "firecrawl"))

        let lookup = await cache.lookup(slug: slug)
        guard case .hit(let cached) = lookup else {
            Issue.record("Expected cache hit for \(slug)")
            return
        }
        #expect(cached.plate == .cover)
        #expect(cached.pngData == fakePNG)

        let stats = await cache.stats()
        #expect(stats.count == 1)
        #expect(stats.bytes > 0)

        await cache.invalidate(slug: slug)
        let afterInvalidate = await cache.lookup(slug: slug)
        guard case .absent = afterInvalidate else {
            Issue.record("Expected cache miss after invalidation")
            return
        }
    }

    @Test func `preserves custom account icons across cache clearing and isolates them from brand slugs`() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LumaLogoCacheCustom-\(UUID().uuidString)", isDirectory: true)
        let customDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LumaCustomIcons-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
            try? FileManager.default.removeItem(at: customDir)
        }

        let cache = LogoCache(directoryURL: tempDir, customDirectoryURL: customDir)
        let brandPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x01])
        let customPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x02])

        let brandSlug = LogoCache.slug(for: "Meezan Bank")
        await cache.store(CachedLogo(slug: brandSlug, pngData: brandPNG, plate: .cover, source: "firecrawl"))
        let custom = await cache.storeCustomIcon(pngData: customPNG, plate: .cover)

        #expect(custom.slug != brandSlug)
        #expect(LogoCache.isCustomSlug(custom.slug))

        await cache.clearAll()

        // Brand download cache is cleared, custom icon remains intact
        if case .hit = await cache.lookup(slug: brandSlug) {
            Issue.record("Expected downloaded brand cache to be cleared")
        }
        guard case .hit(let survivingCustom) = await cache.lookup(slug: custom.slug) else {
            Issue.record("Expected custom icon to survive Clear Logo Cache")
            return
        }
        #expect(survivingCustom.pngData == customPNG)
    }
}
