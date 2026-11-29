import Foundation
import Testing
@testable import HeadroomKit

@Test func folderVerifierAcceptsIdenticalTrees() async throws {
    let t = TempHome(); defer { t.remove() }
    t.file("a/x.txt", bytes: 10); t.file("a/sub/y.txt", bytes: 20); t.link("a/l", to: URL(filePath: "x.txt"))
    t.file("b/x.txt", bytes: 10); t.file("b/sub/y.txt", bytes: 20); t.link("b/l", to: URL(filePath: "x.txt"))
    try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))
}

@Test func folderVerifierDetectsByteMismatch() async throws {
    let t = TempHome(); defer { t.remove() }
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    t.file("a/x.txt", bytes: 10, modified: day); t.file("a/y.txt", bytes: 20, modified: day)
    t.file("b/x.txt", bytes: 10, modified: day); t.file("b/y.txt", bytes: 21, modified: day)
    await #expect(throws: VerificationMismatch([.init(field: "bytes", source: 30, copy: 31)])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))
    }
}

@Test func folderVerifierDetectsFileAndLinkMismatch() async throws {
    let t = TempHome(); defer { t.remove() }
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    t.file("a/x.txt", bytes: 10, modified: day); t.file("a/y.txt", bytes: 0, modified: day)
    t.file("b/x.txt", bytes: 10, modified: day)
    await #expect(throws: VerificationMismatch([.init(field: "files", source: 2, copy: 1)])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))
    }
    t.file("c/x.txt", bytes: 10, modified: day); t.link("c/l", to: URL(filePath: "x.txt"))
    t.file("d/x.txt", bytes: 10, modified: day)
    await #expect(throws: VerificationMismatch([.init(field: "links", source: 1, copy: 0)])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "c"), copy: t.root.appending(path: "d"))
    }
}

@Test func folderVerifierDetectsMissingHiddenFileAndEmptyFolder() async throws {
    let t = TempHome(); defer { t.remove() }
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    t.file("a/.hidden", bytes: 5, modified: day); t.file("a/x.txt", bytes: 10, modified: day)
    t.file("b/x.txt", bytes: 10, modified: day)
    await #expect(throws: VerificationMismatch([.init(field: "files", source: 2, copy: 1), .init(field: "bytes", source: 15, copy: 10)])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))
    }
    t.dir("c/empty"); t.file("c/x.txt", bytes: 10, modified: day)
    t.file("d/x.txt", bytes: 10, modified: day)
    await #expect(throws: VerificationMismatch([.init(field: "directories", source: 1, copy: 0)])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "c"), copy: t.root.appending(path: "d"))
    }
}

@Test func folderVerifierReportsEveryDifferenceIncludingModification() async throws {
    let t = TempHome(); defer { t.remove() }
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    t.file("a/x.txt", bytes: 10, modified: day)
    t.file("b/x.txt", bytes: 10, modified: day.addingTimeInterval(0.4))  // same whole second: equal
    try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))

    t.file("c/x.txt", bytes: 10, modified: day.addingTimeInterval(60)); t.dir("c/sub"); t.link("c/l", to: URL(filePath: "x.txt"))
    await #expect(throws: VerificationMismatch([
        .init(field: "links", source: 0, copy: 1), .init(field: "directories", source: 0, copy: 1),
        .init(field: "modified", source: 1_767_225_600, copy: 1_767_225_660),
    ])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "c"))
    }
}

@Test func folderVerifierIgnoresFinderDSStoreOnly() async throws {
    let t = TempHome(); defer { t.remove() }
    let day = Date(timeIntervalSince1970: 1_767_225_600)
    t.file("a/x.txt", bytes: 10, modified: day)
    t.file("b/x.txt", bytes: 10, modified: day)
    t.file("b/.DS_Store", bytes: 6_148, modified: day.addingTimeInterval(600))      // Finder opened the copy
    t.file("b/sub/.ds_store", bytes: 100, modified: day.addingTimeInterval(600)); t.dir("a/sub")
    try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))

    t.file("c/x.txt", bytes: 10, modified: day)
    t.file("c/.DS_Store.bak", bytes: 5, modified: day); t.dir("c/sub")
    await #expect(throws: VerificationMismatch([.init(field: "files", source: 1, copy: 2), .init(field: "bytes", source: 10, copy: 15)])) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "c"))
    }
}
