import CryptoKit
import Foundation

struct ContainerCostLookup: Decodable {
    let status: String
    let costId: String?

    var confirmed: Bool {
        status == "CONFIRMED" && costId?.nilIfBlank != nil
    }
}

/// A posted cost may commit before the connection drops. Preserve the exact business
/// fields and request ID across launches. Never overwrite a different unresolved bill.
struct ContainerCostJournal {
    private let file: URL

    init(server: String, user: String, container: String, directory: URL? = nil) throws {
        let base = try directory ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                             appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("ContainerCostSubmissions", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let scope = try JSONEncoder().encode([server, user, container])
        let digest = SHA256.hash(data: scope).map { String(format: "%02x", $0) }.joined()
        file = folder.appendingPathComponent(digest)
    }

    func read() throws -> ContainerCostSaveInput? {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        let body = try JSONDecoder().decode(ContainerCostSaveInput.self, from: data)
        guard body.requestId?.nilIfBlank != nil else { throw CocoaError(.fileReadCorruptFile) }
        return body
    }

    @MainActor func stage(_ request: ContainerCostSaveInput, replaying: Bool) throws {
        guard request.requestId?.nilIfBlank != nil, !request.encodeNulls else { throw CocoaError(.fileWriteUnknown) }
        if replaying {
            guard try read() == request else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        guard try read() == nil else { throw CocoaError(.fileWriteFileExists) }
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try JSONEncoder().encode(request).write(to: file, options: options)
    }

    @MainActor func resolve(_ request: ContainerCostSaveInput) throws {
        guard try read() == request else { return }
        try FileManager.default.removeItem(at: file)
    }
}
