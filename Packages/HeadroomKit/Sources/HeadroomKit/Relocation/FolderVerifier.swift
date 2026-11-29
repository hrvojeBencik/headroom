import Foundation

/// A count that differs between a folder and its copy. `field` is "files", "links" or "bytes".
public struct VerificationMismatch: Error, Equatable {
    public let field: String
    public let source: Int64
    public let copy: Int64

    public init(field: String, source: Int64, copy: Int64) {
        self.field = field
        self.source = source
        self.copy = copy
    }
}

public enum FolderVerifier {
    /// Throws `VerificationMismatch` for the first of file count, link count and logical bytes that differs.
    public static func verify(source: URL, copy: URL) async throws {
        let sizes = SizeCalculator()
        let a = try await sizes.measure(source)
        let b = try await sizes.measure(copy)
        let fields: [(String, Int64, Int64)] = [
            ("files", Int64(a.fileCount), Int64(b.fileCount)),
            ("links", Int64(a.linkCount), Int64(b.linkCount)),
            ("bytes", a.logicalBytes, b.logicalBytes),
        ]
        for (field, s, c) in fields where s != c {
            throw VerificationMismatch(field: field, source: s, copy: c)
        }
    }
}
