import XCTest
@testable import TireShop

final class APIClientTests: XCTestCase {
    private func responseClient() -> APIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ResponseProtocol.self]
        return APIClient(session: URLSession(configuration: configuration))
    }

    func testCancellationDuringDecodeDiscardsReadsButKeepsConfirmedWrites() async throws {
        let client = responseClient()
        let read = Task<CancellingResponse, Error> { try await client.request("/fixture") }
        do {
            _ = try await read.value
            XCTFail("A cancelled search must not return a stale result.")
        } catch is CancellationError {}

        let write = Task<CancellingResponse, Error> { try await client.request("/fixture", method: "POST") }
        _ = try await write.value
        XCTAssertTrue(write.isCancelled)
    }

    func testJSONAndRawDataPreserveValidationMessagesAndCode() async throws {
        let client = responseClient()
        for raw in [true, false] {
            do {
                if raw {
                    _ = try await client.data("/invalid")
                } else {
                    let _: EmptyResponse = try await client.request("/invalid")
                }
                XCTFail("Validation failures must throw even for empty responses.")
            } catch let error as APIError {
                XCTAssertEqual(error.status, 422)
                XCTAssertEqual(error.message, "Invalid size, Missing quantity")
                XCTAssertEqual(error.code, "INVALID_INPUT")
            }
        }
    }

    func testUnauthorizedHandlingRespectsNoAuthBounceAndDownloadFailure() async throws {
        let client = responseClient()
        client.token = "fixture"
        do {
            _ = try await client.data("/expired", noAuthBounce: true)
            XCTFail("Expected server rejection.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 401)
            XCTAssertEqual(error.message, "Rejected")
            XCTAssertEqual(error.code, "EXPIRED")
        }
        XCTAssertEqual(client.token, "fixture")

        do {
            _ = try await client.download("/expired", fileName: "receipt.pdf")
            XCTFail("An error body must not become a download.")
        } catch let error as APIError {
            XCTAssertEqual(error.status, 401)
            XCTAssertEqual(error.message, "Session expired. Please sign in again.")
            XCTAssertNil(error.code)
        }
        XCTAssertNil(client.token)
    }

    func testSaleSalespersonAssignmentUsesPostAndReturnsUpdatedSale() async throws {
        let api = makeSalespersonAPI(expectedSalesperson: "employee-2")
        let sale = try await api.assignSalesperson(
            id: "sale-contract", body: SaleSalespersonPatch(salespersonId: "employee-2")
        )
        XCTAssertEqual(sale.id, "sale-contract")
        XCTAssertEqual(sale.salespersonId, "employee-2")
    }

    func testSaleSalespersonClearingPostsExplicitNull() async throws {
        let api = makeSalespersonAPI(expectedSalesperson: "null")
        let sale = try await api.assignSalesperson(
            id: "sale-contract", body: SaleSalespersonPatch(salespersonId: nil)
        )
        XCTAssertNil(sale.salespersonId)
    }

    private func makeSalespersonAPI(expectedSalesperson: String) -> SalesAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SaleSalespersonProtocol.self]
        configuration.httpAdditionalHeaders = ["X-Expected-Salesperson": expectedSalesperson]
        return SalesAPI(client: APIClient(session: URLSession(configuration: configuration)))
    }

    func testInvoicePDFUsesShortFilename() async throws {
        let api = makeInvoicesAPI()
        let cases: [(invoiceRef: String?, saleRef: String?, filename: String)] = [
            (" InV-123456789 ", "SALE-42", "inv-123456789.pdf"),
            ("123456789", "SALE-42", "inv-123456789.pdf"),
            ("INV-2026/123", nil, "inv-2026-123.pdf"),
            (" ", "INV-987654321", "inv-987654321.pdf"),
            ("INV-", "INV-987654321", "inv-987654321.pdf"),
            ("INV-", "inv-", "inv.pdf"),
            (nil, nil, "inv.pdf")
        ]

        for (invoiceRef, saleRef, filename) in cases {
            let invoice = SaleInvoice(id: "invoice-file-test", ref: invoiceRef, amountDue: "100.00", paidTotal: "0.00")
            let url = try await api.downloadPDF(invoice: invoice, saleRef: saleRef)
            defer { TemporaryDownloadStore.remove(url) }

            XCTAssertEqual(url.lastPathComponent, filename)
            XCTAssertEqual(try Data(contentsOf: url), InvoicePDFProtocol.pdfData)
        }
    }

    func testInvoicePDFDownloadsWithSameNameStayIndependent() async throws {
        let api = makeInvoicesAPI()
        let invoice = SaleInvoice(id: "invoice-file-test", ref: "INV-123", amountDue: "100.00", paidTotal: "0.00")
        let first = try await api.downloadPDF(invoice: invoice, saleRef: nil)
        defer { TemporaryDownloadStore.remove(first) }
        let second = try await api.downloadPDF(invoice: invoice, saleRef: nil)
        defer { TemporaryDownloadStore.remove(second) }

        XCTAssertEqual(first.lastPathComponent, "inv-123.pdf")
        XCTAssertEqual(first.lastPathComponent, second.lastPathComponent)
        XCTAssertNotEqual(first, second)
        TemporaryDownloadStore.remove(first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: second), InvoicePDFProtocol.pdfData)
    }

    func testStaleInvoicePDFCleanupRemovesExpiredDownloadDirectory() async throws {
        let api = makeInvoicesAPI()
        let invoice = SaleInvoice(id: "invoice-file-test", ref: "INV-123", amountDue: "100.00", paidTotal: "0.00")
        let expired = try await api.downloadPDF(invoice: invoice, saleRef: nil)
        defer { TemporaryDownloadStore.remove(expired) }
        let current = try await api.downloadPDF(invoice: invoice, saleRef: nil)
        defer { TemporaryDownloadStore.remove(current) }

        let expiredDirectory = expired.deletingLastPathComponent()
        try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: expiredDirectory.path)
        TemporaryDownloadStore.removeStaleFiles()

        XCTAssertFalse(FileManager.default.fileExists(atPath: expiredDirectory.path))
        XCTAssertEqual(try Data(contentsOf: current), InvoicePDFProtocol.pdfData)
    }

    private func makeInvoicesAPI() -> InvoicesAPI {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [InvoicePDFProtocol.self]
        return InvoicesAPI(client: APIClient(session: URLSession(configuration: configuration)))
    }

    func testPaymentRegistrationValidatesCentsBeforePreparingProof() async throws {
        var preparedFields: [[String: String]] = []
        let client = APIClient(multipartBodyPreparation: { _, _, _, _, _, fields, _ in
            preparedFields.append(fields)
            throw CancellationError()
        })
        let api = PaymentApplicationsAPI(client: client)

        for amount in [12.345, 0.001, 0, -1, .nan, .infinity, 288.58000000000004] {
            do {
                _ = try await api.registerPayment(
                    id: "application", proofURL: URL(fileURLWithPath: "/unused-proof"),
                    fileName: "proof.pdf", mimeType: "application/pdf", idempotencyKey: "key",
                    amount: amount, paidAt: "2026-10-11", accountId: "bank",
                    method: nil, reference: nil, note: nil
                )
                XCTFail("Invalid amounts must be rejected before preparing the proof.")
            } catch let error as APIError {
                XCTAssertEqual(error.status, 400)
            }
        }
        XCTAssertTrue(preparedFields.isEmpty)

        for (amount, expected) in [(288.58, "288.58"), (0.07, "0.07"), (100, "100.00")] {
            do {
                _ = try await api.registerPayment(
                    id: "application", proofURL: URL(fileURLWithPath: "/unused-proof"),
                    fileName: "proof.pdf", mimeType: "application/pdf", idempotencyKey: "key",
                    amount: amount, paidAt: "2026-10-11", accountId: "bank",
                    method: nil, reference: nil, note: nil
                )
                XCTFail("The proof preparation stub must stop the request.")
            } catch is CancellationError {
                XCTAssertEqual(preparedFields.last?["amount"], expected)
            }
        }
        XCTAssertEqual(preparedFields.count, 3)
    }

    func testPayableKeysRemainOneExactlyEncodedRequestSegment() async throws {
        for (vendorKey, encodedKey) in [
            ("v:vendor_1", "v%3Avendor_1"),
            ("road tire", "road%20tire"),
            ("A/B", "A%2FB"),
            ("literal%2Fkey", "literal%252Fkey"),
            ("vendor?#name", "vendor%3F%23name")
        ] {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [PayablePathProtocol.self]
            configuration.httpAdditionalHeaders = ["X-Expected-Path": "/api/payables/\(encodedKey)"]
            let api = MoneyAPI(client: APIClient(session: URLSession(configuration: configuration)))
            let result = try await api.payable(vendorKey: vendorKey)
            XCTAssertEqual(result.totalDue, 25)
        }
    }
}

/// Reproduce a task being cancelled during synchronous decoding without a timed race.
private struct CancellingResponse: Decodable {
    init(from decoder: Decoder) throws {
        withUnsafeCurrentTask { $0?.cancel() }
    }
}

private final class ResponseProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, body): (Int, String)
        switch request.url?.path {
        case "/api/fixture":
            (status, body) = (200, "{}")
        case "/api/invalid":
            (status, body) = (422, #"{"message":["Invalid size","Missing quantity"],"code":" INVALID_INPUT "}"#)
        case "/api/expired":
            (status, body) = (401, #"{"message":"Rejected","code":"EXPIRED"}"#)
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class InvoicePDFProtocol: URLProtocol {
    static let pdfData = Data("%PDF-1.4\n%%EOF\n".utf8)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              url.path == "/api/invoices/invoice-file-test/pdf",
              request.httpMethod == "GET",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/pdf"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.pdfData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private final class SaleSalespersonProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/api/sales/sale-contract/salesperson")
            XCTAssertEqual(request.httpMethod, "POST")
            let data: Data
            if let body = request.httpBody {
                data = body
            } else {
                let stream = try XCTUnwrap(request.httpBodyStream)
                stream.open()
                defer { stream.close() }
                var body = Data()
                var buffer = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    guard count >= 0 else { throw URLError(.cannotDecodeRawData) }
                    if count == 0 { break }
                    body.append(contentsOf: buffer.prefix(count))
                }
                data = body
            }
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(body.count, 1)
            let expectedSalesperson = try XCTUnwrap(request.value(forHTTPHeaderField: "X-Expected-Salesperson"))
            if expectedSalesperson == "null" {
                XCTAssertTrue(body["salespersonId"] is NSNull, "Clearing must send an explicit null, not omit the field.")
            } else {
                XCTAssertEqual(body["salespersonId"] as? String, expectedSalesperson)
            }
            let routeMatches = request.httpMethod == "POST" && url.path == "/api/sales/sale-contract/salesperson"
            let salespersonJSON = expectedSalesperson == "null" ? "null" : "\"employee-2\""
            let json = routeMatches ? """
            {"id":"sale-contract","status":"INVOICED","location":"MAIN",
             "customer":{"id":"customer","name":"Customer"},"customerId":"customer",
             "subtotal":"100.00","taxRate":"0.00","taxAmount":"0.00","total":"100.00",
             "createdAt":"2026-10-11T12:00:00Z","lines":[],"salespersonId":\(salespersonJSON)}
            """ : #"{"message":"Cannot PATCH /api/sales/sale-contract/salesperson"}"#
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: routeMatches ? 201 : 404, httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class PayablePathProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let expectedPath = request.value(forHTTPHeaderField: "X-Expected-Path")
        XCTAssertEqual(components.percentEncodedPath, expectedPath,
                       "The actual URL sent to the backend must encode the vendor key once")
        XCTAssertNil(components.query)
        XCTAssertNil(components.fragment)
        let matches = components.percentEncodedPath == expectedPath
        let body = matches
            ? "{\"vendorKey\":\"fixture\",\"totalDue\":25,\"items\":[]}"
            : "{\"message\":\"No payable exists at this request path\"}"
        guard let response = HTTPURLResponse(url: url, statusCode: matches ? 200 : 404,
                                             httpVersion: nil, headerFields: ["Content-Type": "application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
