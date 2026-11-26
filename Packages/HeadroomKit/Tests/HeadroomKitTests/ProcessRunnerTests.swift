import Foundation
import Testing
@testable import HeadroomKit

struct ProcessRunnerTests {
    private func makeRunner() -> ProcessRunner {
        let tmp = TempHome()
        defer { tmp.remove() }
        return ProcessRunner(environment: .merged(loginPath: nil, home: tmp.root))
    }

    @Test func capturesOutputAndExitCode() async throws {
        let r = try await makeRunner().run("/bin/echo", ["héllo world"], timeout: .seconds(5))
        #expect(r.exitCode == 0)
        #expect(r.stdout == "héllo world\n")
    }

    @Test func reportsNonZeroExitAndStderr() async throws {
        let r = try await makeRunner().run("/bin/sh", ["-c", "echo oops >&2; exit 3"], timeout: .seconds(5))
        #expect(r.exitCode == 3)
        #expect(r.stderr == "oops\n")
    }

    @Test func resolvesBareNames() async throws {
        let r = try await makeRunner().run("echo", ["hi"], timeout: .seconds(5))
        #expect(r.stdout == "hi\n")
    }

    @Test func timesOut() async {
        let runner = makeRunner()
        await #expect(throws: ProcessError.timedOut(seconds: 1)) {
            try await runner.run("/bin/sleep", ["5"], timeout: .seconds(1))
        }
    }

    @Test func missingToolThrowsNotFound() async {
        let runner = makeRunner()
        await #expect(throws: ProcessError.notFound("definitely-not-a-tool")) {
            try await runner.run("definitely-not-a-tool", [], timeout: .seconds(1))
        }
    }

    @Test func missingAbsolutePathThrowsNotFound() async {
        let runner = makeRunner()
        await #expect(throws: ProcessError.notFound("/no/such/tool")) {
            try await runner.run("/no/such/tool", [], timeout: .seconds(1))
        }
    }

    @Test func childSeesMergedPath() async throws {
        let r = try await makeRunner().run("/bin/sh", ["-c", "printf %s \"$PATH\""], timeout: .seconds(5))
        #expect(r.stdout.contains("/usr/local/go/bin"))
    }

    @Test func largeOutputDoesNotDeadlock() async throws {
        let r = try await makeRunner().run("/bin/sh", ["-c", "head -c 2000000 /dev/zero | tr '\\0' a; head -c 2000000 /dev/zero | tr '\\0' b >&2"], timeout: .seconds(20))
        #expect(r.stdout.utf8.count == 2_000_000)
        #expect(r.stderr.utf8.count == 2_000_000)
    }

    @Test func timeoutIsEnforcedWhenDescendantHoldsPipes() async {
        let runner = makeRunner()
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: ProcessError.timedOut(seconds: 1)) {
            try await runner.run("/bin/sh", ["-c", "sleep 30 & sleep 30"], timeout: .seconds(1))
        }
        #expect(clock.now - start < .seconds(5))
    }

    @Test func cancellingTheTaskEndsTheCommand() async {
        let runner = makeRunner()
        let clock = ContinuousClock()
        let start = clock.now
        let task = Task { try await runner.run("/bin/sleep", ["30"], timeout: .seconds(60)) }
        try? await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - start < .seconds(2))
    }

    @Test func alreadyCancelledTaskDoesNotRunTheCommand() async {
        let runner = makeRunner()
        let marker = FileManager.default.temporaryDirectory.appending(path: "headroom-cancel-\(UUID().uuidString)")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await runner.run("/usr/bin/touch", [marker.path], timeout: .seconds(5))
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}
