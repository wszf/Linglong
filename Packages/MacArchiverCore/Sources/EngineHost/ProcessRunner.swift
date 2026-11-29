import Foundation
import Domain

public struct ProcessExecutionResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let wasCancelled: Bool

    public var stdoutString: String {
        String(decoding: stdout, as: UTF8.self)
    }

    public var stderrString: String {
        String(decoding: stderr, as: UTF8.self)
    }

    public init(exitCode: Int32, stdout: Data, stderr: Data, wasCancelled: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.wasCancelled = wasCancelled
    }
}

public struct PipelineExecutionResult: Sendable {
    public let producerExitCode: Int32
    public let consumerExitCode: Int32
    public let producerStderr: Data
    public let consumerStdout: Data
    public let consumerStderr: Data
    public let wasCancelled: Bool

    public var consumerStdoutString: String {
        String(decoding: consumerStdout, as: UTF8.self)
    }

    public var combinedStderrString: String {
        let p = String(decoding: producerStderr, as: UTF8.self)
        let c = String(decoding: consumerStderr, as: UTF8.self)
        if p.isEmpty { return c }
        if c.isEmpty { return p }
        return p + "\n" + c
    }

    public init(
        producerExitCode: Int32,
        consumerExitCode: Int32,
        producerStderr: Data,
        consumerStdout: Data,
        consumerStderr: Data,
        wasCancelled: Bool = false
    ) {
        self.producerExitCode = producerExitCode
        self.consumerExitCode = consumerExitCode
        self.producerStderr = producerStderr
        self.consumerStdout = consumerStdout
        self.consumerStderr = consumerStderr
        self.wasCancelled = wasCancelled
    }
}

/// Thread-safe holder for cancellation & active process handles.
private final class ActiveProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: [pid_t] = []
    private var cancelled = false

    func setPIDs(_ newPIDs: [pid_t]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        pids = newPIDs
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = pids
        lock.unlock()
        for pid in current {
            ProcessRegistry.terminatePID(pid)
        }
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

public struct ProcessRunner: Sendable {
    public init() {}

    /// Redacts password switches (`-p...`) before logging argv arrays.
    public static func redactedCommandDescription(executableURL: URL, arguments: [String]) -> String {
        let safeArgs = arguments.map { arg -> String in
            if arg.hasPrefix("-p") && arg.count > 2 {
                return "-p***"
            }
            return arg
        }
        return ([executableURL.lastPathComponent] + safeArgs).joined(separator: " ")
    }

    /// Execute a single child process with concurrent stdout/stderr draining,
    /// optional stdin data (written & closed before launch), and cooperative Swift task cancellation.
    public func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        stdinData: Data? = nil,
        preventSleepReason: String? = nil,
        onStdoutChunk: (@Sendable (Data) -> Void)? = nil,
        onStderrChunk: (@Sendable (Data) -> Void)? = nil
    ) async throws -> ProcessExecutionResult {
        try Task.checkCancellation()

        let box = ActiveProcessBox()

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()

            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if Task.isCancelled || box.isCancelled {
                        continuation.resume(throwing: ArchiveError.cancelled)
                        return
                    }

                    let activity: NSObjectProtocol? = preventSleepReason.map { reason in
                        ProcessInfo.processInfo.beginActivity(
                            options: [.userInitiated, .idleSystemSleepDisabled],
                            reason: reason
                        )
                    }
                    defer {
                        if let activity {
                            ProcessInfo.processInfo.endActivity(activity)
                        }
                    }

                    let process = Process()
                    process.executableURL = executableURL
                    process.arguments = arguments
                    if let currentDirectoryURL {
                        process.currentDirectoryURL = currentDirectoryURL
                    }

                    var stdinPipe: Pipe?
                    if stdinData != nil {
                        let pipe = Pipe()
                        process.standardInput = pipe
                        stdinPipe = pipe
                    } else {
                        process.standardInput = FileHandle.nullDevice
                    }

                    let stdoutPipe = Pipe()
                    let stderrPipe = Pipe()
                    process.standardOutput = stdoutPipe
                    process.standardError = stderrPipe

                    // Pre-fill stdin pipe buffer before launch so small inputs (passwords) are available immediately
                    // and EOF is cleanly delivered without blocking or SIGPIPE races.
                    if let stdinPipe, let stdinData {
                        do {
                            try stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                            try stdinPipe.fileHandleForWriting.close()
                        } catch {
                            try? stdinPipe.fileHandleForWriting.close()
                        }
                    }

                    if Task.isCancelled || box.isCancelled {
                        continuation.resume(throwing: ArchiveError.cancelled)
                        return
                    }

                    do {
                        try process.run()
                    } catch {
                        continuation.resume(throwing: ArchiveError.ioError("无法启动进程：\(error.localizedDescription)"))
                        return
                    }

                    let pid = process.processIdentifier
                    ProcessRegistry.shared.register(pid)
                    defer { ProcessRegistry.shared.unregister(pid) }

                    // Close parent copies of child write ends so readers observe EOF on exit.
                    try? stdoutPipe.fileHandleForWriting.close()
                    try? stderrPipe.fileHandleForWriting.close()
                    if let stdinPipe {
                        try? stdinPipe.fileHandleForReading.close()
                    }

                    let alreadyCancelled = box.setPIDs([pid])
                    if alreadyCancelled {
                        ProcessRegistry.terminatePID(pid)
                    }

                    let ioGroup = DispatchGroup()
                    let dataLock = NSLock()
                    nonisolated(unsafe) var stdoutBuffer = Data()
                    nonisolated(unsafe) var stderrBuffer = Data()

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let handle = stdoutPipe.fileHandleForReading
                        while true {
                            let chunk = handle.availableData
                            if chunk.isEmpty { break }
                            dataLock.lock()
                            stdoutBuffer.append(chunk)
                            dataLock.unlock()
                            onStdoutChunk?(chunk)
                        }
                        try? handle.close()
                        ioGroup.leave()
                    }

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let handle = stderrPipe.fileHandleForReading
                        while true {
                            let chunk = handle.availableData
                            if chunk.isEmpty { break }
                            dataLock.lock()
                            stderrBuffer.append(chunk)
                            dataLock.unlock()
                            onStderrChunk?(chunk)
                        }
                        try? handle.close()
                        ioGroup.leave()
                    }

                    process.waitUntilExit()
                    ioGroup.wait()

                    let cancelled = box.isCancelled || Task.isCancelled
                    if cancelled {
                        continuation.resume(throwing: ArchiveError.cancelled)
                        return
                    }

                    continuation.resume(returning: ProcessExecutionResult(
                        exitCode: process.terminationStatus,
                        stdout: stdoutBuffer,
                        stderr: stderrBuffer,
                        wasCancelled: false
                    ))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }

    /// Execute a two-stage streaming pipeline: `producer | consumer` (used for compressed tar `.tar.gz`/`.tar.bz2`/`.tar.xz`).
    /// Both PIDs are tracked in `ProcessRegistry` and terminated together on cancellation.
    public func runPipeline(
        producerURL: URL,
        producerArguments: [String],
        consumerURL: URL,
        consumerArguments: [String],
        consumerDirectoryURL: URL? = nil,
        preventSleepReason: String? = nil,
        onProducerStderrChunk: (@Sendable (Data) -> Void)? = nil,
        onConsumerStdoutChunk: (@Sendable (Data) -> Void)? = nil,
        onConsumerStderrChunk: (@Sendable (Data) -> Void)? = nil
    ) async throws -> PipelineExecutionResult {
        try Task.checkCancellation()

        let box = ActiveProcessBox()

        return try await withTaskCancellationHandler {
            try Task.checkCancellation()

            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if Task.isCancelled || box.isCancelled {
                        continuation.resume(throwing: ArchiveError.cancelled)
                        return
                    }

                    let activity: NSObjectProtocol? = preventSleepReason.map { reason in
                        ProcessInfo.processInfo.beginActivity(
                            options: [.userInitiated, .idleSystemSleepDisabled],
                            reason: reason
                        )
                    }
                    defer {
                        if let activity {
                            ProcessInfo.processInfo.endActivity(activity)
                        }
                    }

                    let bridgePipe = Pipe()
                    let producerErrPipe = Pipe()
                    let consumerOutPipe = Pipe()
                    let consumerErrPipe = Pipe()

                    let producer = Process()
                    producer.executableURL = producerURL
                    producer.arguments = producerArguments
                    producer.standardInput = FileHandle.nullDevice
                    producer.standardOutput = bridgePipe
                    producer.standardError = producerErrPipe

                    let consumer = Process()
                    consumer.executableURL = consumerURL
                    consumer.arguments = consumerArguments
                    if let consumerDirectoryURL {
                        consumer.currentDirectoryURL = consumerDirectoryURL
                    }
                    consumer.standardInput = bridgePipe
                    consumer.standardOutput = consumerOutPipe
                    consumer.standardError = consumerErrPipe

                    if Task.isCancelled || box.isCancelled {
                        continuation.resume(throwing: ArchiveError.cancelled)
                        return
                    }

                    do {
                        try producer.run()
                    } catch {
                        continuation.resume(throwing: ArchiveError.ioError("无法启动管道第一段进程：\(error.localizedDescription)"))
                        return
                    }

                    let producerPID = producer.processIdentifier
                    ProcessRegistry.shared.register(producerPID)

                    do {
                        try consumer.run()
                    } catch {
                        ProcessRegistry.terminatePID(producerPID)
                        producer.waitUntilExit()
                        ProcessRegistry.shared.unregister(producerPID)
                        continuation.resume(throwing: ArchiveError.ioError("无法启动管道第二段进程：\(error.localizedDescription)"))
                        return
                    }

                    let consumerPID = consumer.processIdentifier
                    ProcessRegistry.shared.register(consumerPID)
                    defer {
                        ProcessRegistry.shared.unregister(producerPID)
                        ProcessRegistry.shared.unregister(consumerPID)
                    }

                    // Close parent's references to bridge pipe & child write handles so EOF propagates properly.
                    try? bridgePipe.fileHandleForReading.close()
                    try? bridgePipe.fileHandleForWriting.close()
                    try? producerErrPipe.fileHandleForWriting.close()
                    try? consumerOutPipe.fileHandleForWriting.close()
                    try? consumerErrPipe.fileHandleForWriting.close()

                    let alreadyCancelled = box.setPIDs([producerPID, consumerPID])
                    if alreadyCancelled {
                        ProcessRegistry.terminatePID(producerPID)
                        ProcessRegistry.terminatePID(consumerPID)
                    }

                    let ioGroup = DispatchGroup()
                    let dataLock = NSLock()
                    nonisolated(unsafe) var prodErrBuf = Data()
                    nonisolated(unsafe) var consOutBuf = Data()
                    nonisolated(unsafe) var consErrBuf = Data()

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let h = producerErrPipe.fileHandleForReading
                        while true {
                            let chunk = h.availableData
                            if chunk.isEmpty { break }
                            dataLock.lock()
                            prodErrBuf.append(chunk)
                            dataLock.unlock()
                            onProducerStderrChunk?(chunk)
                        }
                        try? h.close()
                        ioGroup.leave()
                    }

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let h = consumerOutPipe.fileHandleForReading
                        while true {
                            let chunk = h.availableData
                            if chunk.isEmpty { break }
                            dataLock.lock()
                            consOutBuf.append(chunk)
                            dataLock.unlock()
                            onConsumerStdoutChunk?(chunk)
                        }
                        try? h.close()
                        ioGroup.leave()
                    }

                    ioGroup.enter()
                    DispatchQueue.global(qos: .userInitiated).async {
                        let h = consumerErrPipe.fileHandleForReading
                        while true {
                            let chunk = h.availableData
                            if chunk.isEmpty { break }
                            dataLock.lock()
                            consErrBuf.append(chunk)
                            dataLock.unlock()
                            onConsumerStderrChunk?(chunk)
                        }
                        try? h.close()
                        ioGroup.leave()
                    }

                    // Wait for consumer first; if consumer exits early, terminate producer so it doesn't hang.
                    consumer.waitUntilExit()
                    if producer.isRunning {
                        // Give producer a brief moment to finish cleanly after EOF/SIGPIPE, otherwise terminate.
                        let deadline = Date().addingTimeInterval(0.3)
                        while producer.isRunning && Date() < deadline {
                            Thread.sleep(forTimeInterval: 0.02)
                        }
                        if producer.isRunning {
                            ProcessRegistry.terminatePID(producerPID)
                        }
                    }
                    producer.waitUntilExit()
                    ioGroup.wait()

                    let cancelled = box.isCancelled || Task.isCancelled
                    if cancelled {
                        continuation.resume(throwing: ArchiveError.cancelled)
                        return
                    }

                    continuation.resume(returning: PipelineExecutionResult(
                        producerExitCode: producer.terminationStatus,
                        consumerExitCode: consumer.terminationStatus,
                        producerStderr: prodErrBuf,
                        consumerStdout: consOutBuf,
                        consumerStderr: consErrBuf,
                        wasCancelled: false
                    ))
                }
            }
        } onCancel: {
            box.cancel()
        }
    }
}
