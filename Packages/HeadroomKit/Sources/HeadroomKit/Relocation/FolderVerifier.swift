import Foundation

/// Every count that differs between a folder and its copy.
public struct VerificationMismatch: Error, Equatable {
    public struct Difference: Sendable, Equatable {
        /// "files", "links", "directories", "bytes" or "modified" (newest file modification, whole seconds since
        /// 1970; 0 when there are no files).
        public let field: String
        public let source: Int64
        public let copy: Int64

        public init(field: String, source: Int64, copy: Int64) {
            self.field = field
            self.source = source
            self.copy = copy
        }
    }

    public let differences: [Difference]

    public init(_ differences: [Difference]) { self.differences = differences }

    public var fields: [String] { differences.map(\.field) }
}

public enum FolderVerifier {
    /// Finder view metadata, written into a folder just by opening it in Finder. Ignored on both sides.
    static let ignoredFileNames: Set<String> = [".DS_Store"]

    /// Compares file, link and folder counts, logical bytes and the newest file modification (to the whole second,
    /// which every drive format keeps), and throws `VerificationMismatch` listing all that differ. Files named
    /// `.DS_Store` (any letter case) are left out of every field; nothing else is.
    public static func verify(source: URL, copy: URL) async throws {
        let sizes = SizeCalculator(ignoringFileNames: ignoredFileNames)
        let a = try await sizes.measure(source)
        let b = try await sizes.measure(copy)
        let seconds = { (m: FolderMeasurement) in m.newestModification.map { Int64($0.timeIntervalSince1970.rounded(.down)) } ?? 0 }
        let differences = [
            VerificationMismatch.Difference(field: "files", source: Int64(a.fileCount), copy: Int64(b.fileCount)),
            .init(field: "links", source: Int64(a.linkCount), copy: Int64(b.linkCount)),
            .init(field: "directories", source: Int64(a.directoryCount), copy: Int64(b.directoryCount)),
            .init(field: "bytes", source: a.logicalBytes, copy: b.logicalBytes),
            .init(field: "modified", source: seconds(a), copy: seconds(b)),
        ].filter { $0.source != $0.copy }
        if !differences.isEmpty { throw VerificationMismatch(differences) }
    }
}
