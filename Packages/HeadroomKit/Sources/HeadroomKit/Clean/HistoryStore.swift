import Foundation

/// Keeps every clean run as one JSON line, newest last on disk, capped at `limit` lines.
public actor HistoryStore {
    private let fileURL: URL
    private let limit: Int

    public init(fileURL: URL, limit: Int = 500) {
        self.fileURL = fileURL
        self.limit = max(1, limit)
    }

    public func append(_ run: CleanRun) throws {
        let line = try Self.encode(run)
        let fm = FileManager.default
        try fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let current = try readData()
        let existing = Self.lines(in: current)
        if existing.count + 1 > limit {
            var kept = Array(existing.suffix(limit - 1))
            kept.append(line)
            var out = Data()
            for l in kept { out.append(l); out.append(0x0A) }
            try out.write(to: fileURL, options: .atomic)
        } else if fm.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            var out = Data()
            // Guard against a file whose last line lost its newline.
            if let last = current.last, last != 0x0A { out.append(0x0A) }
            out.append(line); out.append(0x0A)
            try handle.write(contentsOf: out)
        } else {
            var out = line
            out.append(0x0A)
            try out.write(to: fileURL, options: .atomic)
        }
    }

    /// Newest first. Blank or undecodable lines are skipped.
    public func all() throws -> [CleanRun] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return Self.lines(in: try readData()).compactMap { try? decoder.decode(CleanRun.self, from: $0) }.reversed()
    }

    public func deleteAll() throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try FileManager.default.removeItem(at: fileURL)
    }

    private func readData() throws -> Data {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return Data() }
        return try Data(contentsOf: fileURL)
    }

    private static func lines(in data: Data) -> [Data] {
        data.split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
            .filter { !$0.allSatisfy { $0 == 0x20 || $0 == 0x09 || $0 == 0x0D } }
    }

    private static func encode(_ run: CleanRun) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(run)
    }
}
