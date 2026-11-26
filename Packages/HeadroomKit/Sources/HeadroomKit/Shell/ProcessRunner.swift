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
            job.terminate()
        }
    }
}

/// One process execution. Blocking work runs on a dispatch thread, never on the cooperative pool.
private final class Job: @unchecked Sendable {
    private let process: Process
    private let outPipe: Pipe
    private let errPipe: Pipe
    private let lock = NSLock()
    private var timedOut = false

    init(process: Process, outPipe: Pipe, errPipe: Pipe) {
        self.process = process
        self.outPipe = outPipe
        self.errPipe = errPipe
    }

    func terminate() {
        lock.lock()
        defer { lock.unlock() }
        if process.isRunning { process.terminate() }
    }

    private func markTimedOut() {
        lock.lock()
        timedOut = true
        lock.unlock()
        terminate()
        // A process that ignores SIGTERM is killed after a short grace period.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func execute(timeout: Duration, seconds: Int) -> Result<ProcessResult, Error> {
        do {
            try process.run()
        } catch {
            return .failure(ProcessError.launchFailed(error.localizedDescription))
        }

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
        let timer = DispatchWorkItem { [self] in markTimedOut() }
        DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(max(nanos, 0)), execute: timer)

        process.waitUntilExit()
        timer.cancel()
        group.wait()

        lock.lock()
        let didTimeOut = timedOut
        lock.unlock()
        if didTimeOut { return .failure(ProcessError.timedOut(seconds: seconds)) }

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
