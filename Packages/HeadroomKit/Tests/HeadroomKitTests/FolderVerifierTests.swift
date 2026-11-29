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
    t.file("a/x.txt", bytes: 10); t.file("a/y.txt", bytes: 20)
    t.file("b/x.txt", bytes: 10); t.file("b/y.txt", bytes: 21)
    await #expect(throws: VerificationMismatch(field: "bytes", source: 30, copy: 31)) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))
    }
}

@Test func folderVerifierDetectsFileAndLinkMismatch() async throws {
    let t = TempHome(); defer { t.remove() }
    t.file("a/x.txt", bytes: 10); t.file("a/y.txt", bytes: 0)
    t.file("b/x.txt", bytes: 10)
    await #expect(throws: VerificationMismatch(field: "files", source: 2, copy: 1)) {
        try await FolderVerifier.verify(source: t.root.appending(path: "a"), copy: t.root.appending(path: "b"))
    }
    t.file("c/x.txt", bytes: 10); t.link("c/l", to: URL(filePath: "x.txt"))
    t.file("d/x.txt", bytes: 10)
    await #expect(throws: VerificationMismatch(field: "links", source: 1, copy: 0)) {
        try await FolderVerifier.verify(source: t.root.appending(path: "c"), copy: t.root.appending(path: "d"))
    }
}
