import Foundation
import Testing
@testable import HeadroomKit

@Suite struct SizeCalculatorTests {
    @Test func sumsFilesAndCountsLinksWithoutFollowing() async throws {
        let home = TempHome(); defer { home.remove() }
        let outside = home.file("outside/big.bin", bytes: 50_000_000)
        let a = home.dir("a")
        home.file("a/one.bin", bytes: 3_000_000)
        home.file("a/sub/two.bin", bytes: 3_000_000)
        home.link("a/link", to: outside)
        home.link("a/dirlink", to: home.dir("outside"))
        let m = try await SizeCalculator().measure(a)
        #expect(m.fileCount == 2)
        #expect(m.linkCount == 2)
        #expect(m.logicalBytes == 6_000_000)
        #expect(m.allocatedBytes >= 6_000_000 && m.allocatedBytes < 7_000_000)
    }

    @Test func followsRootLinkOnce() async throws {
        let home = TempHome(); defer { home.remove() }
        let target = home.dir("drive/npm")
        home.file("drive/npm/x.bin", bytes: 1000)
        home.file("drive/npm/y/z.bin", bytes: 2000)
        let root = home.link(".npm", to: target)
        let m = try await SizeCalculator().measure(root)
        #expect(m.fileCount == 2)
        #expect(m.logicalBytes == 3000)
        #expect(m.linkCount == 0)
    }

    @Test func reportsNewestModification() async throws {
        let home = TempHome(); defer { home.remove() }
        let older = Date(timeIntervalSince1970: 1_767_225_600)  // 2026-01-01
        let newer = Date(timeIntervalSince1970: 1_772_323_200)  // 2026-03-01
        home.file("d/a.bin", bytes: 10, modified: older)
        home.file("d/sub/b.bin", bytes: 10, modified: newer)
        let m = try await SizeCalculator().measure(home.root.appending(path: "d"))
        #expect(m.newestModification == newer)
    }

    @Test func countsFoldersInsideRoot() async throws {
        let home = TempHome(); defer { home.remove() }
        home.file("d/sub/deep/x.bin", bytes: 10)
        home.dir("d/empty")
        home.dir("d/.hidden")
        home.link("d/dirlink", to: home.dir("outside"))
        let m = try await SizeCalculator().measure(home.root.appending(path: "d"))
        #expect(m.directoryCount == 4)  // sub, sub/deep, empty, .hidden; not the root, not the link
        #expect(m.linkCount == 1)
    }

    @Test func emptyFolderHasNoModification() async throws {
        let home = TempHome(); defer { home.remove() }
        let m = try await SizeCalculator().measure(home.dir("empty"))
        #expect(m.fileCount == 0 && m.logicalBytes == 0 && m.newestModification == nil)
    }

    @Test func missingRootThrows() async {
        let home = TempHome(); defer { home.remove() }
        let path = home.root.appending(path: "nope")
        await #expect(throws: MeasureError.missing(path.path(percentEncoded: false))) {
            try await SizeCalculator().measure(path)
        }
    }

    @Test func danglingLinkRootThrowsMissing() async {
        let home = TempHome(); defer { home.remove() }
        let link = home.link("dangling", to: home.root.appending(path: "gone"))
        await #expect(throws: MeasureError.missing(link.path(percentEncoded: false))) {
            try await SizeCalculator().measure(link)
        }
    }

    @Test func fileRootIsMeasuredAsSingleFile() async throws {
        let home = TempHome(); defer { home.remove() }
        let f = home.file("one.bin", bytes: 1234)
        let m = try await SizeCalculator().measure(f)
        #expect(m.fileCount == 1 && m.logicalBytes == 1234 && m.newestModification != nil)
    }

    @Test func unreadableRootThrows() async {
        let home = TempHome()
        let d = home.dir("locked")
        home.file("locked/f.bin", bytes: 10)
        chmod(d.path, 0o000)
        defer { chmod(d.path, 0o755); home.remove() }
        await #expect(throws: MeasureError.unreadable(d.path)) {
            try await SizeCalculator().measure(d)
        }
    }

    @Test func unreadableChildrenAreSkipped() async throws {
        let home = TempHome()
        home.file("r/ok.bin", bytes: 100)
        let locked = home.dir("r/locked")
        home.file("r/locked/hidden.bin", bytes: 100)
        chmod(locked.path, 0o000)
        defer { chmod(locked.path, 0o755); home.remove() }
        let m = try await SizeCalculator().measure(home.root.appending(path: "r"))
        #expect(m.fileCount == 1 && m.logicalBytes == 100)
    }

    @Test func largeTreeIsFastAndCancellable() async throws {
        let home = TempHome(); defer { home.remove() }
        let fm = FileManager.default
        let payload = Data(repeating: 1, count: 10)
        for d in 0..<200 {
            let dir = home.dir("big/d\(d)")
            for f in 0..<100 { fm.createFile(atPath: dir.appending(path: "f\(f)").path, contents: payload) }
        }
        let big = home.root.appending(path: "big")
        let clock = ContinuousClock()
        var count = 0
        let elapsed = try await clock.measure { count = try await SizeCalculator().measure(big).fileCount }
        #expect(count == 20_000)
        #expect(elapsed < .seconds(3))
    }

    @Test func preCancelledTaskThrowsCancellation() async throws {
        let home = TempHome(); defer { home.remove() }
        for f in 0..<10 { home.file("big/f\(f)", bytes: 10) }
        let big = home.root.appending(path: "big")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SizeCalculator().measure(big)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func cancelsMidWalk() async throws {
        let home = TempHome(); defer { home.remove() }
        for d in 0..<5 {
            for f in 0..<400 { home.file("big/d\(d)/f\(f)", bytes: 10) }
        }
        let big = home.root.appending(path: "big")
        let calls = Counter()
        let calculator = SizeCalculator(onEntriesVisited: { _ in
            calls.increment()
            withUnsafeCurrentTask { $0?.cancel() }
        })
        let task = Task { try await calculator.measure(big) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(calls.value == 1)
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
