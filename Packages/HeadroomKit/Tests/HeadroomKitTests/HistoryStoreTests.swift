import Foundation
import Testing
@testable import HeadroomKit

private func makeRun(_ n: Int) -> CleanRun {
    CleanRun(
        startedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(n) * 60),
        finishedAt: Date(timeIntervalSince1970: 1_700_000_030 + Double(n) * 60),
        items: [CleanRunItem(ruleId: "r\(n)", path: "/p/\(n)", sizeBytes: Int64(n), action: .delete, result: .removed, error: nil)],
        freedBytes: Int64(n))
}

@Test func historyNewestFirstAndCapped() async throws {
    let home = TempHome(); defer { home.remove() }
    let store = HistoryStore(fileURL: home.root.appending(path: "Library/Application Support/Headroom/history.jsonl"), limit: 3)
    let runs = (1...5).map(makeRun)
    for r in runs { try await store.append(r) }
    let all = try await store.all()
    #expect(all.count == 3)
    #expect(all.map(\.id) == [runs[4].id, runs[3].id, runs[2].id])
    #expect(all.first == runs[4])
}

@Test func historyDeleteAll() async throws {
    let home = TempHome(); defer { home.remove() }
    let url = home.root.appending(path: "h/history.jsonl")
    let store = HistoryStore(fileURL: url)
    try await store.append(makeRun(1))
    try await store.deleteAll()
    #expect(try await store.all().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: url.path))
    try await store.deleteAll()
}

@Test func historySkipsBadLinesAndWritesJSONLines() async throws {
    let home = TempHome(); defer { home.remove() }
    let url = home.root.appending(path: "history.jsonl")
    let store = HistoryStore(fileURL: url)
    try await store.append(makeRun(1))
    let good = try String(contentsOf: url, encoding: .utf8)
    #expect(good.hasSuffix("\n"))
    #expect(good.split(separator: "\n").count == 1)
    #expect(good.contains("\"2023-"))
    try ("garbage\n\n" + good).write(to: url, atomically: true, encoding: .utf8)
    try await store.append(makeRun(2))
    let all = try await store.all()
    #expect(all.count == 2)
    #expect(all.first?.items.first?.ruleId == "r2")
}
