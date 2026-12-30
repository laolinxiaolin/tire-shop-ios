import XCTest
@testable import TireShop

final class AccountingParityTests: XCTestCase {
    func testCashBalanceSearchAndExportShareTrimmedCaseInsensitiveTerms() {
        let accounts = [
            CashAccount(id: "one", code: "1000", name: "Shop cash", type: "ASSET", balance: 91.35),
            CashAccount(id: "two", code: "1020", name: "A+B Bank", type: "ASSET", balance: -10.25)
        ]
        let filter = CashBalanceFilter("  A+b  ")
        XCTAssertEqual(filter.matching(accounts), [accounts[1]])
        XCTAssertEqual(WorkbookExport.cashBalances(filter).path, "/accounting/cash-accounts/export?search=a%2Bb")
        XCTAssertEqual(CashBalanceFilter("00").matching(accounts), [accounts[0]])
        XCTAssertEqual(CashBalanceFilter("  ").matching(accounts), accounts)
        XCTAssertEqual(CashBalanceFilter("  ").exportPath, WorkbookExport.cashAccounts.path)
        XCTAssertTrue(CashBalanceFilter("absent").matching(accounts).isEmpty)
        XCTAssertNil(CashBalanceFilter(String(repeating: "⭐️", count: 101)).exportPath)
        var expense = AccountingRecordFilter(kind: .expenses)
        expense.search = String(repeating: "a", count: 201)
        XCTAssertFalse(expense.valid)
    }

    func testAccountHistoryResolvesReversalAndQualifiedSourceReferences() {
        XCTAssertEqual(journalRefRoute(refType: "reversal:sale-payment", refId: "one:two"), .saleDetail("one"))
        XCTAssertEqual(journalRefRoute(refType: "Container", refId: "abc"), .containerDetail("abc"))
        XCTAssertEqual(journalRefRoute(refType: "inventory-count", refId: "aa"), .inventoryCountDetail("aa"))
        XCTAssertEqual(journalRefRoute(refType: "stock-transfer", refId: "bb"), .transferDetail("bb"))
        XCTAssertNil(journalRefRoute(refType: "sale", refId: ":missing"))
        XCTAssertNil(journalRefRoute(refType: "sale", refId: ""))
        XCTAssertNil(journalRefRoute(refType: "unknown", refId: "other"))
    }

    func testFETPaymentHistoryUsesSignedFilteredAmountAndPostingQuarter() throws {
        let json = """
        {"total":0,"rows":[],"reconciliation":{},"closedPeriods":[],
         "declarations":[{"id":"filing","createdAt":"2026-12-17","period":"2026-Q4","amount":"50.00",
           "selectedAmount":14.25,"attachments":[],"lines":[{"id":"a","amount":"14.25"}]}],
         "payments":[{"id":"payment","createdAt":"2026-12-20","period":"2026-Q4","amount":"42",
          "selectedAmount":9.25,"attachments":[],"currentlyReversed":true,
          "matches":[{"allocationId":"a","amount":"9.25"}],
          "events":[{"date":"2026-12-19","period":"2026-Q4","operation":"MATCH","sign":1},
          {"date":"2027-01-05","period":"2027-Q1","operation":"REVERSAL","sign":-1}]},
          {"id":"none","createdAt":"2026-12-15","period":"2026-Q4","amount":0,"attachments":[],"events":[]}]}
        """
        let report = try JSONDecoder().decode(FETLedger.self, from: Data(json.utf8))
        let events = report.history(payments: true)
        XCTAssertEqual(events.map(\.period), ["2027-Q1", "2026-Q4"])
        XCTAssertEqual(events.map(\.amount), [-9.25, 9.25])
        XCTAssertTrue(events[0].reversal)
        XCTAssertFalse(events[1].reversal)
        let match = try XCTUnwrap(events[0].entry.matches?.first)
        XCTAssertEqual(events[0].signed(match.amount), -9.25)
        XCTAssertEqual(events[0].entry.amount.decimal, 42)
        let filing = try XCTUnwrap(report.history(payments: false).first)
        XCTAssertEqual(filing.amount, 14.25)
        XCTAssertEqual(filing.entry.lines?.first?.id, "a")
    }

    func testFETInventoryExportExcludesFilingFilters() {
        let filters = ["location": "MAIN", "skuId": "s+1", "period": "2026-Q4", "status": "PAID", "saleId": "s"]
        XCTAssertEqual(FETLedger.exportPath(kind: "inventory-exceptions", filters: filters),
                       "/accounting/fet/ledger/export?kind=inventory-exceptions&location=MAIN&skuId=s%2B1")
        XCTAssertEqual(FETLedger.exportPath(kind: "payments", filters: filters),
                       "/accounting/fet/ledger/export?kind=payments&location=MAIN&period=2026-Q4&saleId=s&skuId=s%2B1&status=PAID")
    }

    func testFETSourceIncludesHistoricalPostingAndQuantityEvidence() throws {
        let json = """
        {"sku":"AT","skuId":"s","location":"MAIN","bookQty":2,"bookRevision":7,"remaining":1,
         "sourceCount":0,"pageSize":50,"unitCost":"34.1545","sources":[],"pooledReturns":[],"historicalReturns":[],
         "pendingMovements":[{"movementId":"m","delta":2,"remainingQty":1,
           "provenance":{"movementIds":["m1","m2"],"priorReviewIds":["r"],"bookMinusSources":1}}],
         "reviews":[{"id":"r","kind":"CLASSIFY","createdAt":"2026-12-10","userId":"user","quantity":1,
           "before":{"responsibility":"PENDING"},"after":{"costMode":"RECLASS_DEFERRED","responsibility":"EXEMPT",
             "impact":{"quantity":1,"stockDelta":"-1.25","soldDelta":0,"journalLines":[{"code":"1200","debit":0,"credit":"1.25"}]}}}]}
        """
        let position = try JSONDecoder().decode(FETPosition.self, from: Data(json.utf8))
        XCTAssertEqual(position.inventoryValue, Decimal(string: "68.309"))
        XCTAssertEqual(position.pendingMovements.first?.provenance?.priorReviewIds, ["r"])
        XCTAssertEqual(position.reviews.first?.before?.responsibility, "PENDING")
        XCTAssertEqual(position.reviews.first?.after?.costMode, "RECLASS_DEFERRED")
        XCTAssertEqual(position.reviews.first?.after?.impact?.journalLines.first?.credit.decimal, 1.25)
    }

    @MainActor func testInterruptedCostKeepsOriginalPayloadAndIsolatesAccounts() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func store(_ user: String = "operator", _ server: String = "shop", _ id: String = "container") throws -> ContainerCostJournal {
            try ContainerCostJournal(server: server, user: user, container: id, directory: root)
        }
        var body = ContainerCostSaveInput(category: "FREIGHT", amount: 135.25, vendorId: "vendor",
            occurredAt: "2026-12-28", attachmentId: "receipt", requestId: UUID().uuidString,
            costTreatment: "CAPITALIZE", costBearer: "BUSINESS", allocationMethod: "VALUE",
            reason: "Freight bill", approveSourceCostSplit: true, duplicateConfirmed: true)
        try store().stage(body, replaying: false)
        let original = try XCTUnwrap(store().read())
        XCTAssertEqual(original, body)
        try store().stage(original, replaying: true)
        XCTAssertNil(try store("other").read())
        XCTAssertNil(try store("operator", "other").read())
        XCTAssertNil(try store("operator", "shop", "other").read())
        body.amount += 1
        XCTAssertThrowsError(try store().stage(body, replaying: true))
        XCTAssertThrowsError(try store().stage(body, replaying: false))
        try store().resolve(body)
        XCTAssertEqual(try store().read(), original)
        try store().resolve(original)
        XCTAssertNil(try store().read())
        XCTAssertThrowsError(try store().stage(original, replaying: true))
    }

    func testContainerCostLookupAndSupplierPayload() throws {
        func confirmed(_ json: String) throws -> Bool {
            try JSONDecoder().decode(ContainerCostLookup.self, from: Data(json.utf8)).confirmed
        }
        XCTAssertFalse(try confirmed(#"{"status":"NOT_FOUND"}"#))
        XCTAssertFalse(try confirmed(#"{"status":"CONFIRMED"}"#))
        XCTAssertTrue(try confirmed(#"{"status":"CONFIRMED","costId":"bill"}"#))
        let supplier = ContainerCostSaveInput(category: "DOWN_PAYMENT", amount: 100)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(supplier)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["category", "amount"])
    }

    func testArrivalInstantsUseNewYorkCalendarDays() {
        XCTAssertEqual(ContainerSchedule.arrivalDay("2026-12-29T02:00:00.000Z"), "2026-12-28")
        XCTAssertEqual(ContainerSchedule.arrivalDay("2026-12-29T05:00:00Z"), "2026-12-29")
        XCTAssertEqual(ContainerSchedule.arrivalDay("2026-07-01T03:59:59Z"), "2026-06-30")
        XCTAssertEqual(ContainerSchedule.arrivalDay("2026-07-01T04:00:00Z"), "2026-07-01")
        XCTAssertEqual(ContainerSchedule.arrivalDay("2026-03-08"), "2026-03-08")
        XCTAssertEqual(ContainerSchedule.arrivalDay("2026-02-29"), "")
        XCTAssertEqual(ContainerSchedule.arrivalDay(nil), "")
    }

    private func savedLine() throws -> ContainerLine {
        let json = """
        {"id":"L1","skuId":"s1","qty":2,"unitCost":"100","fetPerUnit":"8",
         "fetQuoteBasis":"INCLUDED","fetResponsibility":"ACCRUE",
         "sku":{"id":"s1","sku":"A","brand":"Acme","model":"Test","size":"17","category":"TIRE","position":"ALL"}}
        """
        return try JSONDecoder().decode(ContainerLine.self, from: Data(json.utf8))
    }

    func testTaxReviewRequiresProofForChangingAConfirmedDecision() throws {
        let line = try savedLine()
        var review = ContainerFETReview(line: line)
        XCTAssertEqual(review.issue(for: line), .unchanged)
        review.responsibility = "PENDING"
        XCTAssertEqual(review.issue(for: line), .evidence)
        review.reason = "Supplier correction"
        review.proof = " "
        XCTAssertEqual(review.issue(for: line), .evidence)
        review.attachment = "document"
        XCTAssertNil(review.issue(for: line))
        review.responsibility = "NOT_APPLICABLE"
        XCTAssertEqual(review.issue(for: line), .invalidPrice)
        XCTAssertFalse(ContainerFETPrice(quoted: 10, rate: 11, basis: "INCLUDED", responsibility: "EXEMPT").valid)
        XCTAssertFalse(ContainerFETPrice(quoted: 10, rate: 0, basis: "EXCLUDED", responsibility: "ACCRUE").valid)
    }

    func testLandedEstimateSeparatesDeferredFETAndExcludesOperatingExpenses() throws {
        let first = try savedLine()
        var second = ContainerDraftLineEditor.empty(id: "L2")
        second.skuId = "s2"
        second.qty = "1"
        second.unitCost = "50"
        let json = """
        [{"id":"cost1","containerId":"C","category":"FREIGHT","amount":"30","amountPaid":"0",
          "costTreatment":"CAPITALIZE","allocationMethod":"QUANTITY","status":"DUE","createdAt":"2026-12-20"},
         {"id":"cost2","containerId":"C","category":"DUTY","amount":"75","amountPaid":"0",
          "costTreatment":"EXPENSE","status":"DUE","createdAt":"2026-12-20"}]
        """
        let costs = try JSONDecoder().decode([ContainerCost].self, from: Data(json.utf8))
        let result = ContainerLocalPreview.compute(isDDP: true, costSpread: "NONE", costs: costs,
            lines: [ContainerDraftLineEditor(line: first), second], savedLines: [first])
        XCTAssertEqual(result.supplierTotal, 234)
        XCTAssertEqual(result.deferredFet, 16)
        XCTAssertEqual(result.extrasTotal, 30)
        XCTAssertEqual(result.grandLanded, 280)
        XCTAssertEqual(result.lines.map(\.landedTotal), [220, 60])
        XCTAssertEqual(ContainerFETPrice(quoted: 100, rate: 8, basis: "EXCLUDED", responsibility: "EXEMPT").supplier, 108)
    }

    func testFrozenReceiptKeepsBookedCents() throws {
        var saved = try savedLine()
        saved.bookedReceipt = .init(qty: 2, landed: 199.99, supplierGoods: 183.99, deferred: 16)
        var second = ContainerDraftLineEditor.empty(id: "L2")
        second.qty = "1"
        second.unitCost = "10"
        let result = ContainerLocalPreview.compute(isDDP: false, costSpread: "VALUE", costs: [],
            lines: [ContainerDraftLineEditor(line: saved), second], savedLines: [saved])
        XCTAssertEqual(result.lines.map(\.landedTotal), [199.99, 10.01])
        XCTAssertEqual(result.grandLanded, 210)
    }

    func testOpaqueSegmentsAreEscapedOnceForGetAndPost() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AccountingURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let api = APIClient(session: session)
        let key = "name:Joe/Bob?x=1#%2F"
        let listing = AccountingDocumentSource.vendor(key).route
        let get: [String: String] = try await api.request(listing.path, pathSegments: listing.segments)
        XCTAssertEqual(get["route"], "GET /api/payables/name%3AJoe%2FBob%3Fx%3D1%23%252F/attachments")
        let post: [String: String] = try await api.request("/purchase-orders?t=A%2BB", pathSegments: [key, "contract-lines"], method: "POST", body: ["test": "fixture"])
        XCTAssertEqual(post["route"], "POST /api/purchase-orders/name%3AJoe%2FBob%3Fx%3D1%23%252F/contract-lines?t=A%2BB")
        for invalid in ["", ".", ".."] {
            do {
                let _: EmptyResponse = try await api.request("/payables", pathSegments: [invalid, "attachments"])
                XCTFail("Invalid path segment was allowed")
            } catch let error as APIError { XCTAssertEqual(error.status, 0) }
        }
    }

    func testSupplierPaymentDocumentRoutesAndRestrictedSubset() throws {
        let data = Data(#"{"files":[{"id":"f1","containerId":"c1","filename":"invoice.pdf"},{"id":"f2","applicationId":"pa","filename":"payment.pdf"}],"restricted":true}"#.utf8)
        let source = AccountingDocumentSource.payment("p")
        let response = try JSONDecoder().decode(AccountingDocumentSource.Listing.self, from: data)
        XCTAssertTrue(response.restricted)
        let invoice = source.download(try XCTUnwrap(response.files.first))
        XCTAssertEqual(invoice.path, "/containers")
        XCTAssertEqual(invoice.segments, ["c1", "attachments", "f1", "download"])
        let proof = source.download(try XCTUnwrap(response.files.last))
        XCTAssertEqual(proof.path, "/payment-applications")
        XCTAssertEqual(proof.segments, ["pa", "attachments", "f2"])
        let plain = try JSONDecoder().decode(AccountingDocumentSource.Listing.self, from: Data("[]".utf8))
        XCTAssertFalse(plain.restricted)
    }

    func testVendorDirectPaymentExcludesCommittedAmounts() throws {
        let data = Data(#"{"id":"line","category":"GOODS","amount":100,"amountPaid":30,"remaining":70,"createdAt":"2026-12-01","ageDays":27}"#.utf8)
        var item = try JSONDecoder().decode(PayableVendorDetail.Item.self, from: data)
        XCTAssertEqual(item.availableForDirectPayment, 70)
        item.committed = 25.89
        XCTAssertEqual(item.availableForDirectPayment, 44.11)
        item.committed = 90
        XCTAssertEqual(item.availableForDirectPayment, 0)
        item.available = 5.54
        XCTAssertEqual(item.availableForDirectPayment, 5.54)
    }

    func testFilteredWorkbooksUseTheSameQueryWithoutPagination() throws {
        var payments = AccountingRecordFilter(kind: .supplier)
        payments.search = " A+B "
        payments.status = "REVERSED"
        payments.sort = "createdAt"
        XCTAssertEqual(payments.pagePath(2, 50), "/payables/payments?page=2&pageSize=50&q=A%2BB&sort=createdAt&status=REVERSED")
        XCTAssertEqual(payments.exportPath, "/payables/payments/export?q=A%2BB&sort=createdAt&status=REVERSED")
        var expenses = AccountingRecordFilter(kind: .expenses)
        expenses.fromCode = "1000"
        expenses.toCode = "5000"
        expenses.from = try XCTUnwrap(ShopClock.date(fromDayString: "2026-12-28"))
        expenses.to = try XCTUnwrap(ShopClock.date(fromDayString: "2026-12-01"))
        XCTAssertFalse(expenses.valid)
        expenses.to = nil
        XCTAssertTrue(expenses.valid)
        XCTAssertEqual(expenses.exportPath, "/accounting/expenses/export?expenseCode=5000&from=2026-12-28&paidFromCode=1000")
        var transfers = AccountingRecordFilter(kind: .transfers)
        transfers.fromCode = "1000"
        transfers.toCode = "2000"
        XCTAssertEqual(transfers.exportPath, "/accounting/transfers/export?fromCode=1000&toCode=2000")
    }

    func testFETPaymentsUseOnlyUnallocatedLegacyBalance() throws {
        let data = Data(#"{"payable":150,"quarters":[],"payments":[],"paidPerQuarter":{}}"#.utf8)
        var status = try JSONDecoder().decode(FetStatus.self, from: data)
        XCTAssertTrue(status.allowsDirectPayment)
        XCTAssertEqual(status.directPaymentBalance, 150)
        status.hasSourceLedger = true
        XCTAssertFalse(status.allowsDirectPayment)
        XCTAssertEqual(status.directPaymentBalance, 0)
        status.legacyPayable = 12.34
        XCTAssertTrue(status.allowsDirectPayment)
        XCTAssertEqual(status.directPaymentBalance, 12.34)
    }

    func testWarehouseRollupExcludesUnassignedActivity() {
        let warehouse = WarehousePerformanceReport.Row(warehouseCode: "MAIN", warehouseName: "Atlanta",
            netSales: 10.31, costOfGoodsSold: 5.04, grossProfit: 5.27, containerCosts: 0.01)
        let other = WarehousePerformanceReport.Row(warehouseCode: nil, warehouseName: nil,
            netSales: 200, costOfGoodsSold: 150, grossProfit: 50, containerCosts: 10)
        let report = WarehousePerformanceReport(from: "2026-12-01", to: "2026-12-28", rows: [warehouse, other])
        XCTAssertEqual(report.warehouses.count, 1)
        XCTAssertEqual(report.total(\.netSales), 10.31)
        XCTAssertEqual(report.total(\.containerCosts), 0.01)
    }

    func testPeriodRetryPreservesOriginalVersionAndRequest() throws {
        let saved = ReceivingInstruction(periodID: "one/two", range: "2026-Q4",
            body: .init(requestId: "request", expectedVersion: 7, reason: "Correction", fromDate: nil, toDate: nil))
        XCTAssertEqual(saved.path, "/accounting/periods/one%2Ftwo/reopen")
        let encoded = try JSONEncoder().encode(saved)
        XCTAssertEqual(try JSONDecoder().decode(ReceivingInstruction.self, from: encoded), saved)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved.body)) as? [String: Any])
        XCTAssertEqual(payload["expectedVersion"] as? Int, 7)
        XCTAssertNil(payload["fromDate"])
        XCTAssertTrue(ReceivingInstruction.retain(URLError(.timedOut), retry: false))
        XCTAssertTrue(ReceivingInstruction.retain(APIError(status: 403, message: ""), retry: true))
        XCTAssertFalse(ReceivingInstruction.retain(APIError(status: 409, message: "", code: "ACCOUNTING_PERIOD_VERSION_CONFLICT"), retry: true))
    }

    func testFETOpeningsAndDecimalPrecision() throws {
        XCTAssertTrue(FETStockCommand.validOpening(book: 8, exempt: 3, accrue: 2, pending: 3, rate: 23, capitalized: true))
        XCTAssertFalse(FETStockCommand.validOpening(book: 8, exempt: 8, accrue: 0, pending: 0, rate: 0, capitalized: true))
        XCTAssertFalse(FETStockCommand.validOpening(book: 8, exempt: 0, accrue: 1, pending: 1, rate: 10, capitalized: false))
        XCTAssertNil(FETValue.parse("2.432"))
        XCTAssertNil(FETValue.parse("1.2abc"))
        XCTAssertEqual(FETValue.parse("0,0001", places: 4), Decimal(string: "0.0001"))
        XCTAssertEqual(try JSONDecoder().decode(FETValue.self, from: Data("\"-0.01\"".utf8)).decimal, -0.01)
    }

    func testPaymentLimitsShareOneSourceWithoutDoubleUsingCredit() throws {
        func row(_ id: String, _ value: String) throws -> FETLedger.Row {
            let json = """
            {"id":"\(id)","kind":"SALE","period":"2026-Q4","location":"MAIN","status":"FILED",
             "responsibility":"ACCRUE","postedAt":"2026-12-28","skuId":"sku","saleId":"sale",
             "sourceId":"src","sourceKey":"src","originalSaleAllocationId":"parent",
             "testInvalidEligible":false,"currentAllocationVoided":false,"quantity":1,"unitFet":5,
             "amount":5,"adjustment":0,"effectiveAmount":5,"filedAmount":5,"paid":0,"outstanding":5,
             "availableToFile":0,"availableToSettle":\(value),"correctionAmount":0,
             "currentSourceEffectiveAmount":10,"currentSourcePaid":8}
            """
            return try JSONDecoder().decode(FETLedger.Row.self, from: Data(json.utf8))
        }
        let rows = try [row("a", "1.01"), row("b", "-1"), row("c", "-1")]
        let amounts = FETMatchAllowance.forRows(rows)
        XCTAssertEqual(amounts["b"]?.suggested, -1)
        XCTAssertEqual(amounts["c"]?.suggested, -0.01)
        XCTAssertTrue(FETAction.offset.allows(rows))
        XCTAssertFalse(FETMatchAllowance.withinBalances(rows: rows, matches: [
            .init(allocationId: "a", amount: 1.01), .init(allocationId: "b", amount: -1),
            .init(allocationId: "c", amount: -1)
        ]))
        XCTAssertTrue(FETMatchAllowance.withinBalances(rows: rows, matches: [
            .init(allocationId: "a", amount: 1.01), .init(allocationId: "b", amount: -1),
            .init(allocationId: "c", amount: -0.01)
        ]))
        XCTAssertFalse(FETAction.declare.allows(rows))
        XCTAssertFalse(FETAction.offset.allows(Array(rows.dropFirst())))
    }

    func testFilterEncodingAndRedactedFETData() throws {
        XCTAssertEqual(AccountingRoute.query("/x", ["q": "A+B", "location": ""]), "/x?q=A%2BB")
        let text = """
        {"total":0,"rows":[],"reconciliation":{"glClosing":null,"closing":3.23},"declarations":[],
         "closedPeriods":[],"payments":[{"id":"p","period":"2026-Q4","createdAt":"2026-12-27",
         "evidence":null,"reference":null,"amount":"2.34","attachments":[]}]}
        """
        let report = try JSONDecoder().decode(FETLedger.self, from: Data(text.utf8))
        XCTAssertEqual(report.payments.first?.amount.decimal, 2.34)
        XCTAssertNil(report.payments.first?.reference)
    }
}

private final class AccountingURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let route = (request.httpMethod ?? "") + " " + parts.percentEncodedPath + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: (try? JSONEncoder().encode(["route": route])) ?? Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
