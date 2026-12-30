import XCTest
import UniformTypeIdentifiers
@testable import TireShop

final class PhoneUploadTests: XCTestCase {
    private let token = String(repeating: "a", count: 41) + "_-"

    func testOnlyConfiguredHTTPSOriginAndExactHandoffPathAccepted() throws {
        let base = try XCTUnwrap(URL(string: "https://shop.example"))
        let valid = "https://shop.example/m/upload#\(token)"
        XCTAssertNotNil(PhoneUploadLink(valid, configured: base))
        let invalid = [
            "http://shop.example/m/upload#\(token)", "https://shop.example:8443/m/upload#\(token)",
            "https://shop.example.evil.invalid/m/upload#\(token)", "https://user@shop.example/m/upload#\(token)",
            "https://shop.example/m/upload?secret=x#\(token)", "https://shop.example/m/upload#short",
            "https://shop.example/other#\(token)", "https://shop.example/m/upload#\(token)%0D",
            "https://shop.example/m/upload/\u{23}\(token)"
        ]
        for text in invalid { XCTAssertNil(PhoneUploadLink(text, configured: base)) }
        XCTAssertNil(PhoneUploadLink(valid, configured: try XCTUnwrap(URL(string: "http://shop.example"))))
    }

    func testFragmentIsOnlySentInUploadHeader() throws {
        let base = try XCTUnwrap(URL(string: "https://shop.example"))
        let link = try XCTUnwrap(PhoneUploadLink("https://shop.example/m/upload#\(token)", configured: base))
        for action in [PhoneUploadLink.Action.session, .files, .done] {
            let request = link.request(action, language: "zh-CN")
            XCTAssertEqual(request.url?.absoluteString, "https://shop.example/api/phone-upload/\(action.rawValue)")
            XCTAssertEqual(request.httpMethod, action == .session ? "GET" : "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Upload-Token"), token)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept-Language"), "zh-CN")
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        }
    }

    func testTargetContentTypesAndMultipartSafety() throws {
        let word = try XCTUnwrap(UTType(filenameExtension: "docx"))
        XCTAssertTrue(PhoneUploadSession.Target.proof.types.contains(word))
        XCTAssertFalse(PhoneUploadSession.Target.receipt.types.contains(word))
        XCTAssertTrue(PhoneUploadSession.Target.receipt.types.contains(.webP))
        XCTAssertFalse(PhoneUploadSession.Target.customer.types.contains(.webP))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("bytes".utf8).write(to: url)
        let file = DocumentUploadDraft(url: url, filename: "file.pdf", mimeType: "application/pdf")
        let body = try PhoneUploadTransport.multipart(file, target: .customer, boundary: "b")
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"file\"; filename=\"file.pdf\""))
        XCTAssertTrue(text.contains("Content-Type: application/pdf\r\n\r\nbytes\r\n--b--"))
        let malicious = DocumentUploadDraft(url: url, filename: "x\r\nheader.pdf", mimeType: "application/pdf")
        XCTAssertThrowsError(try PhoneUploadTransport.multipart(malicious, target: .customer, boundary: "b"))
    }
}

extension PhoneUploadTests {
    func testRemoteUploadRoutesProofToPaymentFormOnly() throws {
        let proof = RemoteUploadRequest(target: .proof, recordID: "app", metadata: [:])
        let attachment = RemoteUploadRequest(target: .application, recordID: "app", metadata: [:])
        let decoded = try JSONDecoder().decode(RemoteUploadState.self, from: Data("""
         {"id":"ticket","targetId":"app","target":"PAYMENT_APPLICATION_PROOF","mode":"STAGE","status":"CLOSED",
          "files":[{"id":"f","filename":"proof.pdf","sizeBytes":100,"mimeType":"application/pdf","resultId":null}]}
         """.utf8))
        XCTAssertTrue(proof.accepts(decoded, sessionID: "ticket"))
        XCTAssertFalse(attachment.accepts(decoded, sessionID: "ticket"))
        XCTAssertFalse(proof.accepts(decoded, sessionID: "old-ticket"))
        XCTAssertFalse(RemoteUploadRequest(target: .proof, recordID: "unrelated", metadata: [:])
            .accepts(decoded, sessionID: "ticket"))
        XCTAssertTrue(try XCTUnwrap(decoded.files.first).validProof)
        XCTAssertNil(proof.meta)
        XCTAssertEqual(attachment.mode, .attach)
    }

    func testRemoteUploadUsesRecordMetadataAndRejectsUnsafeProofNamesAndSizes() throws {
        let request = RemoteUploadRequest(target: .purchase, recordID: "po", metadata: ["kind": "OTHER", "note": "  "])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(object["targetId"] as? String, "po")
        XCTAssertEqual(object["target"] as? String, "PURCHASE_ORDER_ATTACHMENT")
        XCTAssertEqual(object["meta"] as? [String: String], ["kind": "OTHER"])
        for mime in ["application/pdf\r\n", "image/\u{0}jpeg", "image/png\n"] {
            XCTAssertFalse(RemoteUploadState.File(id: "f", filename: "valid.pdf", mimeType: mime,
                                                  sizeBytes: 200, resultId: nil).validProof)
        }
        for (name, size) in [("../receipt.pdf", 3), ("app.exe", 10), ("blank.jpg", 0),
                             ("file.png", UploadFilePreparation.maximumBytes + 1), ("header\r\n.pdf", 5)] {
            XCTAssertFalse(RemoteUploadState.File(id: "f", filename: name, mimeType: "image/png",
                                                  sizeBytes: size, resultId: nil).validProof)
        }
    }
}
