import Foundation

public struct ProcessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum ProcessError: Error, Equatable {
    case notFound(String)
    case timedOut(seconds: Int)
    case launchFailed(String)
}

public protocol ProcessRunning: Sendable {
    func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult
}

public struct ProcessRunner: ProcessRunning {
    private let environment: ShellEnvironment

    public init(environment: ShellEnvironment) {
        self.environment = environment
    }

    public func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> ProcessResult {
        let url: URL
        if executable.contains("/") {
            guard FileManager.default.isExecutableFile(atPath: executable) else {
                throw ProcessError.notFound(executable)
            }
            url = URL(filePath: executable)
        } else {
            guard let resolved = environment.resolve(executable) else {
                throw ProcessError.notFound(executable)
            }
            url = resolved
        }

        let process = Process()
        process.executableURL = url
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = environment.pathVariable
        process.environment = env
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let job = Job(process: process, outPipe: outPipe, errPipe: errPipe)
        let seconds = Int(timeout.components.seconds)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: job.execute(timeout: timeout, seconds: seconds))
                }
            }
        } onCancel: {
            job.cancel()
        }
    }
}

/// One process execution. Blocking work runs on a dispatch thread, never on the cooperative pool.
private final class Job: @unchecked Sendable {
    private let process: Process
    private let outPipe: Pipe
    private let errPipe: Pipe
    private let lock = NSLock()
    private var started = false
    private var cancelled = false
    private var timedOut = false

    /// How long to wait for pipe readers after a timeout or cancellation,
    /// because a descendant of the child may still hold the pipes open.
    private static let readerGrace: DispatchTimeInterval = .seconds(2)

    init(process: Process, outPipe: Pipe, errPipe: Pipe) {
        self.process = process
        self.outPipe = outPipe
        self.errPipe = errPipe
    }

    /// Cancellation entry point; safe to call before, during or after launch.
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        cancelled = true
        if started { stopLocked() }
    }

    private func stopLocked() {
        guard process.isRunning else { return }
        process.terminate()
        // A process that ignores SIGTERM is killed after a short grace period.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            lock.lock()
            defer { lock.unlock() }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func timerFired() {
        lock.lock()
        defer { lock.unlock() }
        guard process.isRunning else { return }
        timedOut = true
        stopLocked()
    }

    func execute(timeout: Duration, seconds: Int) -> Result<ProcessResult, Error> {
        lock.lock()
        if cancelled {
            lock.unlock()
            return .failure(CancellationError())
        }
        do {
            try process.run()
        } catch {
            lock.unlock()
            return .failure(ProcessError.launchFailed(error.localizedDescription))
        }
        started = true
        lock.unlock()

        let group = DispatchGroup()
        let box = OutputBox()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            group.enter()
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                box.set(data, isOut: isOut)
                group.leave()
            }
        }

        let c = timeout.components
        let nanos = Int(c.seconds) * 1_000_000_000 + Int(c.attoseconds / 1_000_000_000)
        let timer = DispatchWorkItem { [self] in timerFired() }
        DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(max(nanos, 0)), execute: timer)

        process.waitUntilExit()
        timer.cancel()

        lock.lock()
        let didTimeOut = timedOut
        let wasCancelled = cancelled
        lock.unlock()

        if didTimeOut || wasCancelled {
            _ = group.wait(timeout: .now() + Self.readerGrace)
            return .failure(wasCancelled && !didTimeOut ? CancellationError() : ProcessError.timedOut(seconds: seconds))
        }
        group.wait()

        let (out, err) = box.get()
        return .success(ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self)
        ))
    }
}

private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var out = Data()
    private var err = Data()

    func set(_ data: Data, isOut: Bool) {
        lock.lock()
        if isOut { out = data } else { err = data }
        lock.unlock()
    }

    func get() -> (Data, Data) {
        lock.lock()
        defer { lock.unlock() }
        return (out, err)
    }
}
