import XCTest
@testable import TireShop

final class WarehouseFinanceTests: XCTestCase {
    private let sites = [LedgerSite(id: "n", code: "N"), LedgerSite(id: "s", code: "S")]

    func testCommissionFundingOnlyAppliesToTheReviewedLines() throws {
        func input(_ lines: [String]) -> CommissionPayoutCreateInput {
            CommissionPayoutCreateInput(entryIds: lines, paymentMethodId: "cash", expectedAmount: 75,
                                        from: "2026-12-01", to: "2026-12-29")
        }
        let first = input(["a", "b"])
        let review = CommissionFundingReview(selection: first, account: .init(id: "acct", code: "1000", name: "Cash"))
        XCTAssertNil(review.confirmed(input(["a", "c"])))
        XCTAssertEqual(review.confirmed(first)?.expectedFundingAccountId, "acct")
        let preview = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
        XCTAssertNil(preview["expectedFundingAccountId"])
    }

    func testOpeningRequiresAvailableFundsAndReview() {
        var row = WarehouseOpening(sourceCode: "1000", targetCode: "1000-W", available: 105, allocated: 0)
        XCTAssertNil(row.input(amount: "105.01", reference: "finance"))
        XCTAssertNil(row.input(amount: "105.001", reference: "finance"))
        XCTAssertNil(row.input(amount: "105", reference: "   "))
        XCTAssertNil(row.input(amount: "1e1", reference: "finance"))
        XCTAssertEqual(row.input(amount: "105.00", reference: " finance ")?.reference, "finance")
        row = .init(sourceCode: row.sourceCode, targetCode: row.targetCode, available: 105, allocated: 1)
        XCTAssertNil(row.input(amount: "1", reference: "finance"))
    }

    func testPayoutMatchesExactCentsAndRetainsPreviousAllocation() throws {
        let payout = UnallocatedPayout(ref: "po", date: "d", net: 90, fees: 10, priorAllocationId: "previous", unmatched: nil)
        var charges: [String: LedgerSplit.Charges] = [
            "n": .init(gross: "110.20", fees: "9.90"), "s": .init(gross: "-10.20", fees: "0.10")
        ]
        let body = try XCTUnwrap(payout.input(charges, sites: sites))
        XCTAssertEqual(body.priorAllocationId, "previous")
        XCTAssertEqual(body.allocations.map(\.warehouseId), ["n", "s"])
        XCTAssertNil(payout.input(charges, sites: [sites[0]]))
        charges["n"]?.gross = "110.21"
        XCTAssertNil(payout.input(charges, sites: sites))
        charges["n"]?.gross = "100"
        charges["s"]?.gross = ""
        XCTAssertEqual(payout.input(charges, sites: sites)?.allocations.count, 2)
        let unmatched = UnallocatedPayout(ref: "po", date: "d", net: 90, fees: 10, priorAllocationId: nil, unmatched: "unknown")
        XCTAssertNil(unmatched.input(charges, sites: sites))
        charges["n"]?.fees = "9.91"
        XCTAssertNil(payout.input(charges, sites: sites))
    }

    func testConfigurationLocksExistingRoutesAndStripeClearing() {
        let assets: [WarehouseChart.Asset] = [
            .init(id: "c", code: "1000", name: "Cash", shareable: true),
            .init(id: "s", code: "1031", name: "Stripe", shareable: true)
        ]
        let site = WarehouseChart.Site(id: "n", code: "N", name: "North", accountRoutes: [
            .init(sourceAccountId: "c", shared: false, account: .init(code: "1000-N", name: "North cash"))
        ])
        let chart = WarehouseChart(sites: [site], assets: assets, settlementSites: nil)
        XCTAssertEqual(chart.configuration(site, shared: ["1031"])?.sourceCodes, ["1000", "1031"])
        XCTAssertNil(chart.configuration(site, shared: ["1000", "1031"]))
        XCTAssertNil(chart.configuration(site, shared: []))
    }

    func testPaymentAssignmentsPreserveOriginalSnapshotAndSourceType() {
        let setup = ReceiptAccountSettings(configured: false, methods: [
            .init(id: "cash", name: "Cash", sourceCode: "1000", accountId: "drawer"),
            .init(id: "card", name: "Card", sourceCode: "1030", accountId: nil)
        ], accounts: [
            .init(id: "drawer", code: "1040", name: "Drawer", canFundPayouts: true),
            .init(id: "clearing", code: "1030", name: "Clearing", canFundPayouts: false)
        ])
        XCTAssertNil(setup.patch(["card": "drawer"]))
        XCTAssertNil(setup.patch(["cash": "clearing"]))
        XCTAssertNil(setup.patch([:]))
        let change = setup.patch(["cash": "", "card": "clearing"])
        XCTAssertEqual(change?.previous, [.init(methodId: "cash", accountId: "drawer")])
        XCTAssertEqual(change?.assignments, [.init(methodId: "card", accountId: "clearing")])
    }

    func testAccessRequiresPreservingLockedSites() {
        let rows: [CashSiteAccess] = [
            .init(id: "n", code: "N", name: "North", active: true, enabled: true, locked: true, optionalDrawer: nil, routedCode: nil),
            .init(id: "s", code: "S", name: "South", active: true, enabled: false, locked: nil, optionalDrawer: nil, routedCode: nil)
        ]
        XCTAssertNil(CashSiteAccess.patch(rows, enabled: ["s"]))
        XCTAssertNil(CashSiteAccess.patch(rows, enabled: ["n", "x"]))
        XCTAssertEqual(CashSiteAccess.patch(rows, enabled: ["n", "s"])?.previousWarehouseIds, ["n"])
    }

    func testReportsKeepWarehouseAndSearchTogether() {
        let ledger = LedgerFilter(sites: sites, site: sites[0])
        XCTAssertEqual(ledger.exportPath(.trialBalance), "/accounting/export?warehouseId=n")
        XCTAssertEqual(ledger.exportPath(.cashBalances(CashBalanceFilter("Cash + 1"))),
                       "/accounting/cash-accounts/export?search=cash%20%2B%201&warehouseId=n")
        XCTAssertEqual(ledger.exportPath(.eod("2026-12-01")), "/accounting/reports/eod/export?date=2026-12-01&warehouseId=n")
        XCTAssertNil(ledger.exportPath(.eod("bad")))
        let local = LedgerFilter(sites: sites, site: sites[0], local: true)
        XCTAssertFalse(local.company)
        XCTAssertNil(local.warehouseID)
        XCTAssertEqual(local.exportPath(.trialBalance), "/accounting/export")
    }

    func testAccountRulesUseSourceAndPreventCrossWarehouseChecks() {
        var account = CashAccount(id: "d", code: "1042-N", name: "Drawer", type: "ASSET", balance: 10,
                                  warehouseId: "n", sourceCode: "1010", warehouseAccess: [sites[0]], canFundPayouts: true)
        XCTAssertTrue(account.isCheckDrawer)
        XCTAssertFalse(account.allowsExpense(local: false))
        XCTAssertFalse(account.allowsExpense(local: true))
        account.sourceCode = "1000"
        XCTAssertTrue(account.allowsExpense(local: true))
        XCTAssertTrue(account.acceptsChecks(owner: "n", location: "N"))
        XCTAssertFalse(account.acceptsChecks(owner: "s", location: "S"))
        XCTAssertEqual(account.postingWarehouse, "n")
        account.warehouseAccess = sites
        XCTAssertTrue(account.needsWarehouse)
        XCTAssertNil(account.postingWarehouse)
        account.cashReadOnly = true
        XCTAssertFalse(account.allowsExpense(local: true))
        XCTAssertFalse(account.acceptsChecks(owner: "n", location: "N"))
    }

    func testUnknownWarehouseSelectionNeverReusesCompanyAccounts() {
        let account = CashAccount(id: "d", code: "1000", name: "Cash", type: "ASSET", balance: 0)
        var choice = CashWarehouseChoice(selection: "s", loadedID: "n", loaded: [account])
        let company = LedgerFilter(sites: sites)
        XCTAssertEqual(choice.accounts(in: company, initial: [account]), [])
        choice.selection = "n"
        XCTAssertEqual(choice.accounts(in: company, initial: []), [account])
    }

    func testReceiptCannotSpendAnotherWarehouseCreditOrPostMixedInvoices() throws {
        let rows: [ReceivableCustomerDetail.OpenInvoice] = sites.map { site in
            .init(id: site.id, ref: nil, amountDue: 120, paidTotal: 20, balance: 100, createdAt: "d", ageDays: 1,
                  sale: .init(id: site.id, ref: nil, status: "OPEN", location: site.code))
        }
        let statement = ReceivableCustomerDetail(
            customer: .init(id: "c", name: "Customer", company: nil, phone: nil, email: nil),
            totalBalance: 200, openInvoices: rows, storeCredit: 75, storeCreditByLocation: ["N": 25]
        )
        let line = ReceivableApplication(invoiceId: "n", amount: 50)
        let north = statement.receipt(at: "N")
        let south = statement.receipt(at: "S")
        XCTAssertEqual(north.storeCredit, 25)
        XCTAssertEqual(north.totalBalance, 100)
        XCTAssertEqual(south.storeCredit, 0)
        XCTAssertThrowsError(try statement.reviewedApplications([line], methodCode: "1030", feeRate: "0.03"))
        XCTAssertThrowsError(try south.reviewedApplications([line], methodCode: "1030", feeRate: "0.03"))
        let reviewed = try north.reviewedApplications([line], methodCode: "1030", feeRate: "0.03")
        XCTAssertEqual(reviewed.first?.expectedBalance, 100)
        XCTAssertEqual(reviewed.first?.expectedPaidTotal, 20)
        XCTAssertEqual(reviewed.first?.expectedSurcharge, Decimal(15) / 10)
    }

    func testJournalOnlyFollowsResolvedSales() {
        XCTAssertNil(journalRefRoute(refType: "sale-payment", refId: "invoice:payment", saleId: nil))
        XCTAssertEqual(journalRefRoute(refType: "sale-payment", refId: "invoice:payment", saleId: "saleID"), .saleDetail("saleID"))
        XCTAssertNil(journalRefRoute(refType: "sale", refId: "invoice", saleId: "../saleID"))
    }

    func testFundingRequiresEveryBillAndHonorsAnExplicitRevocation() {
        var account = PaymentFundingAccount(id: "d", code: "1042", name: "Drawer", type: "ASSET",
                                            warehouseId: "n", warehouseCode: "N")
        XCTAssertTrue(account.funds(["N"]))
        XCTAssertFalse(account.funds(["N", "S"]))
        XCTAssertFalse(account.funds([nil]))
        account.payoutSites = ["N", "S"]
        XCTAssertTrue(account.funds(["N", "S"]))
        account.payoutSites = []
        XCTAssertFalse(account.funds(["N"]))
        XCTAssertFalse(account.funds([]))
        let company = PaymentFundingAccount(id: "b", code: "1020", name: "Bank", type: "ASSET")
        XCTAssertTrue(company.funds(["N", "S", nil]))
    }

    func testInstallmentUsesOldestBillsAndTransferDestination() {
        func line(_ id: String, day: String, transfer: Bool = false, paid: Double = 0) -> PaymentApplicationLine {
            let cost = PaymentApplicationLine.Cost(
                amount: 100, amountPaid: paid, status: "OPEN", description: nil, reference: nil,
                container: transfer ? nil : .init(id: "c", ref: nil, location: "N"),
                transfer: transfer ? .init(id: "t", ref: nil, toLocation: "S") : nil, createdAt: day
            )
            return .init(id: id, containerCostId: id, amount: 100, paidAmount: paid, billAmount: 100, category: "FREIGHT",
                         companyRef: nil, poReference: nil, vendorRef: nil, description: nil, note: nil, cost: cost)
        }
        let earlier = "2026-11-15T05:00:00.000Z", later = "2026-11-20T05:00:00.000Z"
        let rows = [line("a", day: later), line("b", day: earlier, transfer: true, paid: 90)]
        XCTAssertEqual(PaymentApplicationLine.installmentSites(rows, amount: 10), ["S"])
        XCTAssertEqual(PaymentApplicationLine.installmentSites(rows, amount: 10.01), ["S", "N"])
        let sameDay = [line("b", day: earlier, transfer: true), line("a", day: earlier)]
        XCTAssertEqual(PaymentApplicationLine.installmentSites(sameDay, amount: 1), ["N"])
    }

    func testUnvaluedSalesDoNotDecodeAsZeroCost() throws {
        let data = Data(#"""
        {"from":"2026-11-01","to":"2026-11-30","rows":[
          {"date":"2026-11-15","itemCode":"T","productCode":"T","invoiceNo":"1","brand":"B",
           "pattern":"","size":"","pr":"","loadIndex":"","salesPrice":50,"qty":1,"amount":50,"taxRate":0,
           "salesTax":0,"unitCost":null,"totalCost":null,"paymentMethod":"Cash","unitFet":0,"totalFet":0}],
         "summary":{"lineCount":1,"qty":1,"amount":50,"salesTax":0,"totalCost":null,"totalFet":0,"unvaluedLineCount":1}}
        """#.utf8)
        let report = try JSONDecoder().decode(MonthlySalesReport.self, from: data)
        XCTAssertNil(report.summary.totalCost)
        XCTAssertEqual(report.summary.unvaluedLineCount, 1)
        XCTAssertEqual(MonthlySalesColumnKey.unitCost.value(report.rows[0]), "Unavailable")
    }
}
