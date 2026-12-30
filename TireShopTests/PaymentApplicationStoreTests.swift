import XCTest
@testable import TireShop

@MainActor
final class PaymentApplicationStoreTests: XCTestCase {
    private let filter = PaymentApplicationListFilter(view: "mine", query: nil, status: nil)

    func testBankNumbersRequirePermissionAndExplicitDisclosure() throws {
        func number(_ full: String?, _ mask: String?, canView: Bool, revealed: Bool) -> String? {
            BankAccountPresentation.number(full, mask: mask, canView: canView, revealed: revealed)
        }
        XCTAssertEqual(number("00001234", "****1234", canView: false, revealed: true), "****1234")
        XCTAssertEqual(number("00001234", "****1234", canView: true, revealed: false), "****1234")
        XCTAssertEqual(number("00001234", "****1234", canView: true, revealed: true), "00001234")
        XCTAssertEqual(number(nil, "****", canView: true, revealed: true), "****")
        XCTAssertEqual(number(nil, "00001234", canView: false, revealed: false), "****")
        XCTAssertEqual(number("00001234", nil, canView: false, revealed: false), "****")
        XCTAssertNil(number(nil, nil, canView: true, revealed: true))
    }

    func testCorrespondentPatchDistinguishesHiddenReplacementAndDeliberateRemoval() throws {
        let json = """
        {"id":"bank","vendorId":"vendor","beneficiaryName":"Payee","bankName":"Bank",
         "accountLast4":"1234","accountMasked":"****1234","intermediaryAccount":"98765432",
         "currency":"USD","isDefault":false,"active":true,"createdAt":"2026-01-01","updatedAt":"2026-01-02"}
        """
        let bank = try JSONDecoder().decode(VendorBankAccount.self, from: Data(json.utf8))
        XCTAssertFalse(BankAccountPresentation.mayClear(bank, canView: false))
        XCTAssertTrue(BankAccountPresentation.mayClear(bank, canView: true))
        XCTAssertFalse(BankAccountPresentation.mayClear(nil, canView: true))
        func patch(_ number: String?, clear: Bool = false) throws -> [String: Any] {
            let input = VendorBankAccountPatchInput(
                label: nil, beneficiaryName: "Payee", bankName: "Bank", accountNumber: nil,
                bankCountry: "US", currency: "USD", routingNumber: "123456789", swift: "BANKUS00",
                bankAddress: nil, intermediaryBankName: nil, intermediarySwift: nil,
                intermediaryAccount: number, financeContactName: nil, financeContactEmail: nil,
                isDefault: false, note: nil, clearIntermediaryAccount: clear
            )
            let data = try JSONEncoder().encode(input)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        XCTAssertNil(try patch("  ")["intermediaryAccount"])
        XCTAssertEqual(try patch(" 012377 ")["intermediaryAccount"] as? String, "012377")
        let cleared = try patch(nil, clear: true)
        XCTAssertTrue(cleared["intermediaryAccount"] is NSNull)
        XCTAssertNil(cleared["accountNumber"])
        XCTAssertEqual(cleared["routingNumber"] as? String, "123456789")
        XCTAssertEqual(cleared["swift"] as? String, "BANKUS00")
    }

    func testBankCountryNormalizationAndRoutingRequirements() {
        XCTAssertEqual(VendorBankCountry.normalized(" U.S.A. "), "US")
        XCTAssertEqual(VendorBankCountry.normalized("UK"), "GB")
        XCTAssertEqual(VendorBankCountry.normalized("中国"), "CN")
        XCTAssertEqual(VendorBankCountry.normalized(" China "), "CN")
        XCTAssertEqual(VendorBankCountry.normalized("Canada"), "CA")
        XCTAssertEqual(VendorBankCountry.normalized("香港"), "HK")
        XCTAssertEqual(VendorBankCountry.normalized("unknown country"), "")
        XCTAssertFalse(VendorBankCountry.validCoordinates(country: "US", routing: "", swift: "BANKUS00"))
        XCTAssertTrue(VendorBankCountry.validCoordinates(country: "US", routing: "123 456 789", swift: ""))
        XCTAssertTrue(VendorBankCountry.validCoordinates(country: "CN", routing: "", swift: "BANKCN00ABC"))
        XCTAssertFalse(VendorBankCountry.validCoordinates(country: "CN", routing: "123456789", swift: "INVALID"))
    }

    func testApprovalLineKeepsTheSubmittedDescriptionAndReference() throws {
        let json = """
        {"id":"one","containerCostId":"123456789","amount":30,"paidAmount":0,"billAmount":50,
         "category":"OCEAN_FREIGHT","companyRef":null,"description":null,
         "cost":{"amount":999,"amountPaid":0,"status":"OPEN","description":"Later bill edit",
                 "container":{"id":"new","ref":"Later container edit"}}}
        """
        let line = try JSONDecoder().decode(PaymentApplicationLine.self, from: Data(json.utf8))
        XCTAssertEqual(line.documentReference, "12345678")
        XCTAssertEqual(line.documentDescription, "Ocean Freight")
        XCTAssertEqual(line.billAmount, 50)
    }

    func testEditingApplicationPreservesTheCalendarDayInTheShopTimeZone() throws {
        for zone in ["America/Los_Angeles", "Asia/Shanghai"] {
            let timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            for value in ["2026-03-08", "2026-03-08T00:00:00.000Z", "2026-11-01T00:00:00Z"] {
                let date = try XCTUnwrap(PaymentApplicationDay.date(value, in: timeZone))
                XCTAssertEqual(ShopClock.dayString(from: date, in: timeZone), String(value.prefix(10)))
            }
        }
        XCTAssertNil(PaymentApplicationDay.date(nil))
        XCTAssertNil(PaymentApplicationDay.date("2026-02-29"))
    }

    func testChangingAndClearingSearchResetPagination() async {
        var pages: [Int] = []
        let store = PaymentApplicationsListStore(pageSize: 1) { filter, page, size in
            pages.append(page)
            return Paged(items: [self.row(filter.query ?? "all")], total: 3, page: page, pageSize: size)
        }
        let search = PaymentApplicationListFilter(view: "mine", query: "Harbor", status: nil)
        await store.load(filter: filter, page: 1)
        await store.load(filter: filter, page: 2)
        await store.load(filter: search, page: store.page)
        XCTAssertEqual(store.data?.items.map(\.id), ["Harbor"])
        await store.load(filter: search, page: 2)
        await store.load(filter: filter, page: store.page, debounceSearch: true)
        XCTAssertEqual(store.data?.items.map(\.id), ["all"])
        XCTAssertEqual(pages, [1, 2, 1, 2, 1])
    }

    func testPaymentApplicationAmountsPreserveCentsWithoutFractionalTails() throws {
        let locale = Locale(identifier: "en_US")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for (text, encoded) in [("288.58", "288.58"), ("0.07", "0.07"), ("12.34", "12.34"),
                                ("0.01", "0.01"), ("100", "100"), (".25", "0.25"),
                                ("12.340", "12.34"), (" 288.5800 ", "288.58")] {
            let amount = try XCTUnwrap(PaymentApplicationAmount.parse(text, locale: locale), text)
            XCTAssertEqual(amount, Double(encoded))
            let data = try encoder.encode(PaymentApplicationLineInput(
                containerCostId: "bill", amount: amount, note: nil))
            XCTAssertEqual(String(data: data, encoding: .utf8),
                "{\"amount\":\(encoded),\"containerCostId\":\"bill\"}", text)
        }
    }

    func testPaymentApplicationAmountsAcceptLocalizedCents() {
        let locale = Locale(identifier: "de_DE")
        XCTAssertEqual(PaymentApplicationAmount.parse("288,58", locale: locale), 288.58)
        XCTAssertEqual(PaymentApplicationAmount.parse("1.234,56", locale: locale), 1234.56)
        XCTAssertEqual(PaymentApplicationAmount.parse("0,07", locale: locale), 0.07)
        XCTAssertEqual(PaymentApplicationAmount.parse("288.58", locale: locale), 288.58)
        XCTAssertNil(PaymentApplicationAmount.parse("12,345", locale: locale))
    }

    func testPaymentApplicationAmountsRejectExtraPrecisionAndInvalidInput() {
        let locale = Locale(identifier: "en_US")
        for text in ["12.345", "0.001", "0", "-1", "", " ", "bad", "12.34.56", "12.34 USD", "NaN", "inf", "1e309"] {
            XCTAssertNil(PaymentApplicationAmount.parse(text, locale: locale), text)
        }
        XCTAssertEqual(AppFormat.parseAmount("12.345", locale: locale), 12.345,
            "Non-money inputs such as rates retain their existing precision")
    }

    func testPaymentApplicationNumericAmountsRequireWholeCents() {
        for amount in [288.58, 0.07, 0.01, 100, 12.340] {
            XCTAssertTrue(PaymentApplicationAmount.isValid(amount), String(amount))
        }
        for amount in [12.345, 0.001, 0, -1, Double.nan, .infinity, -.infinity, 0.1 + 0.2] {
            XCTAssertFalse(PaymentApplicationAmount.isValid(amount), String(amount))
        }
    }

    func testFailedNextPageKeepsDisplayedPageAndRetriesIt() async {
        var pages: [Int] = []
        var fail = true
        let store = PaymentApplicationsListStore(pageSize: 1) { _, page, size in
            pages.append(page)
            if page == 2 && fail { throw URLError(.notConnectedToInternet) }
            return Paged(items: [self.row("page-\(page)")], total: 3, page: page, pageSize: size)
        }
        await store.load(filter: filter, page: 1)
        await store.load(filter: filter, page: store.page + 1)
        XCTAssertEqual(store.page, 1)
        XCTAssertEqual(store.data?.items.map(\.id), ["page-1"])
        XCTAssertNotNil(store.errorMessage)
        XCTAssertFalse(store.loading)
        fail = false
        await store.retry()
        XCTAssertEqual(pages, [1, 2, 2])
        XCTAssertEqual(store.page, 2)
        XCTAssertNil(store.errorMessage)
        await store.load(filter: filter, page: store.page + 1)
        XCTAssertEqual(pages, [1, 2, 2, 3])
    }

    func testFailedLastPageCanStillBeRequestedWithNext() async {
        var pages: [Int] = []
        let store = PaymentApplicationsListStore(pageSize: 1) { _, page, size in
            pages.append(page)
            if pages.count == 2 { throw URLError(.timedOut) }
            return Paged(items: [self.row("page-\(page)")], total: 2, page: page, pageSize: size)
        }
        await store.load(filter: filter, page: 1)
        await store.load(filter: filter, page: store.page + 1)
        XCTAssertEqual(store.page, 1)
        await store.load(filter: filter, page: store.page + 1)
        XCTAssertEqual(pages, [1, 2, 2])
        XCTAssertEqual(store.page, 2)
    }

    func testOlderPageCannotReplaceNewFilterResults() async {
        let started = expectation(description: "Old page started")
        var finish: CheckedContinuation<Paged<PaymentApplicationRow>, Error>?
        let store = PaymentApplicationsListStore(pageSize: 1) { filter, page, size in
            if page == 2 {
                return try await withCheckedThrowingContinuation { continuation in
                    finish = continuation
                    started.fulfill()
                }
            }
            return Paged(items: [self.row(filter.query ?? "all")], total: 3, page: page, pageSize: size)
        }
        await store.load(filter: filter, page: 1)
        let old = Task { await store.load(filter: filter, page: 2) }
        await fulfillment(of: [started], timeout: 1)
        let newFilter = PaymentApplicationListFilter(view: "all", query: "Acme", status: "DRAFT")
        await store.load(filter: newFilter, page: 1)
        finish?.resume(returning: Paged(items: [row("old")], total: 3, page: 2, pageSize: 1))
        await old.value
        XCTAssertEqual(store.page, 1)
        XCTAssertEqual(store.data?.items.map(\.id), ["Acme"])
        XCTAssertFalse(store.loading)
    }

    func testChangingPayeeClearsSelectionsBeforeLoadingAndRejectsOldRows() async {
        let store = PaymentApplicationResourcesStore(
            billsLoader: { [self] vendor in [bill(vendor)] },
            banksLoader: { [self] vendor, currency in [bank(vendor, currency: currency)] })
        seed(store, vendor: "a")
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))

        let request = store.prepare(vendorId: "b", currency: "USD")
        XCTAssertTrue(store.bills.isEmpty)
        XCTAssertTrue(store.bankOptions.isEmpty)
        XCTAssertTrue(store.bankAccountId.isEmpty)
        XCTAssertTrue(store.selectedBillIDs.isEmpty)
        XCTAssertTrue(store.amounts.isEmpty)
        XCTAssertTrue(store.lineNotes.isEmpty)
        XCTAssertFalse(store.canSelectBills(vendorId: "b"))
        XCTAssertFalse(store.ownsSelections(vendorId: "b", currency: "USD"))
        store.toggle(bill("a"), selected: true)
        XCTAssertTrue(store.selectedBillIDs.isEmpty)

        await store.load(request)
        store.toggle(bill("a"), selected: true)
        XCTAssertTrue(store.selectedBillIDs.isEmpty)
        store.toggle(bill("b"), selected: true)
        XCTAssertTrue(store.ownsSelections(vendorId: "b", currency: "USD"))
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))
        store.selectBankAccount("bank-a-USD")
        XCTAssertFalse(store.ownsSelections(vendorId: "b", currency: "USD"))
    }

    func testLatePayeeResponsesCannotRestorePreviousResources() async {
        let billsStarted = expectation(description: "Old bills started")
        let banksStarted = expectation(description: "Old banks started")
        var finishBills: CheckedContinuation<[PaymentApplicationOpenBill], Error>?
        var finishBanks: CheckedContinuation<[PaymentApplicationBankOption], Error>?
        let store = PaymentApplicationResourcesStore(billsLoader: { vendor in
            if vendor == "a" {
                return try await withCheckedThrowingContinuation { continuation in
                    finishBills = continuation
                    billsStarted.fulfill()
                }
            }
            return [self.bill(vendor)]
        }, banksLoader: { vendor, currency in
            if vendor == "a" {
                return try await withCheckedThrowingContinuation { continuation in
                    finishBanks = continuation
                    banksStarted.fulfill()
                }
            }
            return [self.bank(vendor, currency: currency)]
        })
        let oldRequest = store.prepare(vendorId: "a", currency: "USD")
        let old = Task { await store.load(oldRequest) }
        await fulfillment(of: [billsStarted, banksStarted], timeout: 1)
        await store.load(store.prepare(vendorId: "b", currency: "USD"))
        finishBills?.resume(returning: [bill("a")])
        finishBanks?.resume(returning: [bank("a")])
        await old.value
        XCTAssertEqual(store.bills.map(\.id), ["bill-b"])
        XCTAssertEqual(store.bankOptions.map(\.id), ["bank-b-USD"])
        XCTAssertEqual(store.bankAccountId, "bank-b-USD")
        store.toggle(bill("b"), selected: true)
        XCTAssertTrue(store.ownsSelections(vendorId: "b", currency: "USD"))
    }

    func testClearingPayeeInvalidatesInFlightRequests() async {
        let started = expectation(description: "Old bank started")
        var finish: CheckedContinuation<[PaymentApplicationBankOption], Error>?
        let store = PaymentApplicationResourcesStore(billsLoader: { [self] in [bill($0)] },
            banksLoader: { _, _ in
                try await withCheckedThrowingContinuation { continuation in
                    finish = continuation
                    started.fulfill()
                }
            })
        let request = store.prepare(vendorId: "a", currency: "USD")
        let old = Task { await store.load(request) }
        await fulfillment(of: [started], timeout: 1)
        _ = store.prepare(vendorId: "", currency: "USD")
        finish?.resume(returning: [bank("a")])
        await old.value
        XCTAssertTrue(store.bills.isEmpty)
        XCTAssertTrue(store.bankOptions.isEmpty)
        XCTAssertTrue(store.bankAccountId.isEmpty)
        XCTAssertTrue(store.selectedBillIDs.isEmpty)
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))
        XCTAssertFalse(store.billsLoading)
        XCTAssertFalse(store.banksLoading)
    }

    func testRapidCurrencyChangesClearBankSelectionAndRejectLateCurrencyResponse() async {
        let started = expectation(description: "CAD bank started")
        var finish: CheckedContinuation<[PaymentApplicationBankOption], Error>?
        var billLoads = 0
        let store = PaymentApplicationResourcesStore(billsLoader: { _ in
            billLoads += 1
            return []
        }, banksLoader: { vendor, currency in
            if currency == "CAD" {
                return try await withCheckedThrowingContinuation { continuation in
                    finish = continuation
                    started.fulfill()
                }
            }
            return [self.bank(vendor, currency: currency)]
        })
        seed(store, vendor: "a")
        let request = store.prepare(vendorId: "a", currency: "CAD")
        XCTAssertTrue(store.bankOptions.isEmpty)
        XCTAssertTrue(store.bankAccountId.isEmpty)
        XCTAssertEqual(store.selectedBillIDs, ["bill-a"])
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "CAD"))
        let old = Task { await store.load(request) }
        await fulfillment(of: [started], timeout: 1)
        await store.load(store.prepare(vendorId: "a", currency: "EUR"))
        finish?.resume(returning: [bank("a", currency: "CAD")])
        await old.value
        XCTAssertEqual(billLoads, 0)
        XCTAssertEqual(store.bankOptions.map(\.id), ["bank-a-EUR"])
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "EUR"))
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))
    }

    func testFailedBankLoadKeepsSavingBlockedAndRetriesOnlyBanks() async {
        var billLoads = 0
        var bankLoads = 0
        let store = PaymentApplicationResourcesStore(billsLoader: { vendor in
            billLoads += 1
            return [self.bill(vendor)]
        }, banksLoader: { vendor, currency in
            bankLoads += 1
            if bankLoads == 1 { throw URLError(.timedOut) }
            return [self.bank(vendor, currency: currency)]
        })
        await store.load(store.prepare(vendorId: "a", currency: "USD"))
        store.toggle(bill("a"), selected: true)
        XCTAssertNotNil(store.banksError)
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))
        await store.load(store.prepare(vendorId: "a", currency: "USD"))
        XCTAssertEqual(billLoads, 1)
        XCTAssertEqual(bankLoads, 2)
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))
    }

    func testCurrencyWhitespaceLoadsCanonicalBankOptions() async {
        var requestedCurrencies: [String] = []
        let store = PaymentApplicationResourcesStore(
            billsLoader: { [self] vendor in [bill(vendor)] },
            banksLoader: { [self] vendor, currency in
                requestedCurrencies.append(currency)
                return [bank(vendor, currency: "USD")]
            })
        let request = store.prepare(vendorId: "a", currency: " \n usd \t")
        XCTAssertEqual(request.banks?.currency, "USD")
        await store.load(request)
        store.toggle(bill("a"), selected: true)

        XCTAssertEqual(requestedCurrencies, ["USD"])
        XCTAssertEqual(store.bankOptions.map(\.id), ["bank-a-USD"])
        XCTAssertEqual(store.bankAccountId, "bank-a-USD")
        XCTAssertTrue(store.canSelectBank(vendorId: "a", currency: " usd "))
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: " \tUSD\n"))
        XCTAssertNil(store.errorMessage)
    }

    func testSeededCurrencyWhitespacePreservesBankAndEquivalentContext() async {
        var billLoads = 0
        var bankLoads = 0
        let preferred = bank("preferred", isDefault: false)
        let defaultBank = bank("default")
        let store = PaymentApplicationResourcesStore(
            billsLoader: { [self] vendor in
                billLoads += 1
                return [bill(vendor)]
            }, banksLoader: { _, _ in
                bankLoads += 1
                return [defaultBank, preferred]
            })
        store.seed(vendorId: "a", currency: " \n usd \t", bills: [bill("a")],
            bankOptions: [defaultBank, preferred], preferredBankId: preferred.id,
            selectedBillIDs: ["bill-a"], amounts: ["bill-a": "100.00"], lineNotes: [:])

        XCTAssertEqual(store.bankAccountId, preferred.id)
        XCTAssertNil(store.bankSelectionError)
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))
        let request = store.prepare(vendorId: "a", currency: " \tUsD\n ")
        XCTAssertNil(request.bills)
        XCTAssertNil(request.banks)
        await store.load(request)

        XCTAssertEqual(billLoads, 0)
        XCTAssertEqual(bankLoads, 0)
        XCTAssertEqual(store.bankAccountId, preferred.id)
        XCTAssertEqual(store.selectedBillIDs, ["bill-a"])
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: " usd "))
        XCTAssertNil(store.errorMessage)
    }

    func testUnavailableSavedBankRequiresExplicitSelectionAcrossReloads() async {
        let replacement = bank("replacement")
        let store = PaymentApplicationResourcesStore(
            billsLoader: { [self] vendor in [bill(vendor)] },
            banksLoader: { _, _ in [replacement] })
        store.seed(vendorId: "a", currency: "USD", bills: [bill("a")], bankOptions: [replacement],
            preferredBankId: "deactivated-account", selectedBillIDs: ["bill-a"],
            amounts: ["bill-a": "100.00"], lineNotes: [:])

        XCTAssertTrue(store.bankAccountId.isEmpty)
        XCTAssertNotNil(store.bankSelectionError)
        XCTAssertTrue(store.errorMessage?.contains("previously selected") == true)
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))
        store.selectBankAccount("")
        XCTAssertNotNil(store.bankSelectionError)
        store.selectBankAccount("unknown-account")
        XCTAssertNotNil(store.bankSelectionError)
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))

        store.invalidate()
        await store.load(store.prepare(vendorId: "a", currency: "USD"))
        XCTAssertTrue(store.bankAccountId.isEmpty)
        XCTAssertNotNil(store.bankSelectionError)
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))

        store.selectBankAccount(replacement.id)
        XCTAssertNil(store.bankSelectionError)
        XCTAssertNil(store.errorMessage)
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))
    }

    func testSameContextReloadPreservesSelectedActiveBank() async {
        let preferred = bank("preferred", isDefault: false)
        let defaultBank = bank("default")
        let store = PaymentApplicationResourcesStore(
            billsLoader: { [self] vendor in [bill(vendor)] },
            banksLoader: { _, _ in [defaultBank, preferred] })
        store.seed(vendorId: "a", currency: "USD", bills: [bill("a")], bankOptions: [defaultBank, preferred],
            preferredBankId: preferred.id, selectedBillIDs: ["bill-a"],
            amounts: ["bill-a": "100.00"], lineNotes: [:])
        store.invalidate()
        await store.load(store.prepare(vendorId: "a", currency: "USD"))

        XCTAssertEqual(store.bankAccountId, preferred.id)
        XCTAssertNil(store.bankSelectionError)
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))
    }

    func testSelectedBankDisappearingOnReloadRequiresExplicitSelection() async {
        let preferred = bank("preferred")
        let replacement = bank("replacement")
        let store = PaymentApplicationResourcesStore(
            billsLoader: { [self] vendor in [bill(vendor)] },
            banksLoader: { _, _ in [replacement] })
        store.seed(vendorId: "a", currency: "USD", bills: [bill("a")], bankOptions: [preferred, replacement],
            preferredBankId: preferred.id, selectedBillIDs: ["bill-a"],
            amounts: ["bill-a": "100.00"], lineNotes: [:])
        store.invalidate()
        await store.load(store.prepare(vendorId: "a", currency: "USD"))

        XCTAssertTrue(store.bankAccountId.isEmpty)
        XCTAssertNotNil(store.bankSelectionError)
        XCTAssertFalse(store.ownsSelections(vendorId: "a", currency: "USD"))
        store.selectBankAccount(replacement.id)
        XCTAssertNil(store.bankSelectionError)
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))
    }

    func testLegacyDraftWithoutSavedBankCanUseTheDefault() {
        let defaultBank = bank("a")
        let store = PaymentApplicationResourcesStore()
        store.seed(vendorId: "a", currency: "USD", bills: [bill("a")], bankOptions: [defaultBank],
            preferredBankId: nil, selectedBillIDs: ["bill-a"], amounts: ["bill-a": "100.00"], lineNotes: [:])

        XCTAssertEqual(store.bankAccountId, defaultBank.id)
        XCTAssertNil(store.bankSelectionError)
        XCTAssertTrue(store.ownsSelections(vendorId: "a", currency: "USD"))
    }

    private func seed(_ store: PaymentApplicationResourcesStore, vendor: String) {
        store.seed(vendorId: vendor, currency: "USD", bills: [bill(vendor)], bankOptions: [bank(vendor)],
            preferredBankId: "bank-\(vendor)-USD", selectedBillIDs: ["bill-\(vendor)"],
            amounts: ["bill-\(vendor)": "100.00"], lineNotes: ["bill-\(vendor)": "Reviewed"])
    }

    private func row(_ id: String) -> PaymentApplicationRow {
        .init(id: id, ref: id, status: "DRAFT", vendor: "Payee", vendorId: "vendor", currency: "USD",
            purpose: "GOODS", requestedAt: "2026-10-11", plannedPayAt: nil, totalAmount: 100,
            paidAmount: 0, requestedBy: "Operator", approvedBy: nil, decidedAt: nil, lineCount: 1, attachmentCount: 0)
    }

    private func bill(_ vendor: String) -> PaymentApplicationOpenBill {
        .init(id: "bill-\(vendor)", vendor: vendor, vendorId: vendor, category: "GOODS", description: "Tires",
            reference: nil, poReference: nil, amount: 100, amountPaid: 0, committed: 0, applicable: 100,
            occurredAt: "2026-10-11", dueAt: nil, createdAt: "2026-10-11")
    }

    private func bank(_ vendor: String, currency: String = "USD", isDefault: Bool = true) -> PaymentApplicationBankOption {
        .init(id: "bank-\(vendor)-\(currency)", label: nil, beneficiaryName: vendor, bankName: "Bank",
            accountLast4: "1234", accountMasked: "****1234", currency: currency, isDefault: isDefault)
    }
}
