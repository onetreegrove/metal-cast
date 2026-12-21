import Darwin
import Foundation

public final class ADBProcessRunner: @unchecked Sendable {
    public static let shared = ADBProcessRunner()

    private let lock = NSLock()
    private var customAdbPath: String?
    private var cachedDefaultAdbURL: URL?
    private let usesCustomEnvironmentProvider: Bool
    private let sharedIOQueue = DispatchQueue(label: "com.metalcast.adb.process.io")
    private let explicitEndpoint: ADBServerEndpoint?
    private let environmentProvider: @Sendable () -> [String: String]

    public init(
        customAdbPath: String? = nil,
        explicitEndpoint: ADBServerEndpoint? = nil,
        environmentProvider: (@Sendable () -> [String: String])? = nil
    ) {
        self.customAdbPath = customAdbPath
        self.explicitEndpoint = explicitEndpoint
        self.usesCustomEnvironmentProvider = (environmentProvider != nil)
        self.environmentProvider = environmentProvider ?? { ProcessInfo.processInfo.environment }
    }

    public func setCustomAdbPath(_ path: String?) {
        lock.lock()
        defer { lock.unlock() }
        self.customAdbPath = path
        self.cachedDefaultAdbURL = nil
    }

    /// Resolves the most appropriate ADB executable path (falls back to `"adb"` for display/legacy callers).
    public func resolveAdbPath() -> String {
        (try? resolveExecutableAdbURL(environment: environmentProvider()).path) ?? "adb"
    }

    /// Resolves an executable `adb` URL or throws `ADBFileError.adbServerStartFailed`.
    public func resolveExecutableAdbURL(
        environment: [String: String]? = nil
    ) throws -> URL {
        let canUseCache = (environment == nil && !usesCustomEnvironmentProvider)
        lock.lock()
        let custom = customAdbPath
        let cached = canUseCache ? cachedDefaultAdbURL : nil
        lock.unlock()

        if let custom {
            guard FileManager.default.isExecutableFile(atPath: custom) else {
                throw ADBFileError.adbServerStartFailed("指定的 adb 不可执行，已停止操作")
            }
            return URL(fileURLWithPath: custom)
        }
        guard ProcessInfo.processInfo.environment["METALCAST_OFFLINE_TESTS"] != "1" else {
            throw ADBFileError.adbServerStartFailed("离线测试只允许显式注入模拟 ADB")
        }
        if let cached, FileManager.default.isExecutableFile(atPath: cached.path) {
            return cached
        }

        let resolvedEnv = environment ?? ProcessInfo.processInfo.environment

        // 1. Check local Resources directory relative to executable or current bundle
        let possibleLocalPaths = [
            Bundle.main.resourcePath.map { "\($0)/adb" },
            Bundle.module?.resourcePath.map { "\($0)/adb" },
            URL(fileURLWithPath: #file)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Resources/adb").path
        ].compactMap { $0 }

        for path in possibleLocalPaths where FileManager.default.isExecutableFile(atPath: path) {
            let url = URL(fileURLWithPath: path)
            if canUseCache {
                lock.lock(); cachedDefaultAdbURL = url; lock.unlock()
            }
            return url
        }

        // 2. Common macOS installation paths
        let systemCandidates = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Android/sdk/platform-tools/adb").path
        ]

        for path in systemCandidates where FileManager.default.isExecutableFile(atPath: path) {
            let url = URL(fileURLWithPath: path)
            if canUseCache {
                lock.lock(); cachedDefaultAdbURL = url; lock.unlock()
            }
            return url
        }

        // 3. Search PATH entries explicitly so we never pass bare "adb" to URL(fileURLWithPath:)
        if let pathEnv = resolvedEnv["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(dir)).appendingPathComponent("adb").path
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    let url = URL(fileURLWithPath: candidate)
                    if canUseCache {
                        lock.lock(); cachedDefaultAdbURL = url; lock.unlock()
                    }
                    return url
                }
            }
        }

        throw ADBFileError.adbServerStartFailed("未在应用内置资源、系统目录或 PATH 中找到可执行 adb")
    }

    /// Builds sanitized process arguments (`-L tcp:<host>:<port>` prepended) and cleaned environment.
    public func prepareProcessConfiguration(
        args: [String],
        endpoint: ADBServerEndpoint? = nil
    ) throws -> (executableURL: URL, arguments: [String], environment: [String: String]) {
        let env = environmentProvider()
        let resolvedEndpoint = try ADBServerEndpoint.resolve(explicit: endpoint ?? explicitEndpoint, environment: env)
        let executableURL = try resolveExecutableAdbURL(environment: usesCustomEnvironmentProvider ? env : nil)
        let finalArgs = resolvedEndpoint.cliArguments(prependedTo: args)
        let cleanedEnv = ADBServerEndpoint.sanitizedEnvironment(from: env)
        return (executableURL, finalArgs, cleanedEnv)
    }

    private final class BufferBox: @unchecked Sendable {
        private var data = Data()
        private let lock = NSLock()
        private let maxBytes: Int?

        init(maxBytes: Int? = nil) {
            self.maxBytes = maxBytes
        }

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            if let maxBytes {
                let remaining = maxBytes - data.count
                guard remaining > 0 else { return }
                data.append(chunk.prefix(remaining))
            } else {
                data.append(chunk)
            }
        }

        func extract() -> Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<(exitCode: Int32, stdout: Data, stderr: Data), Error>?
        private var didFinish = false
        private var isCancelled = false
        private var hasLaunched = false
        private var pendingTerminate = false
        private var pipesCleaned = false
        private var timeoutTimer: DispatchSourceTimer?
        private var readSources: [DispatchSourceRead] = []

        var isFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return didFinish || isCancelled
        }

        func attach(
            continuation: CheckedContinuation<(exitCode: Int32, stdout: Data, stderr: Data), Error>
        ) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if isCancelled || didFinish {
                didFinish = true
                return false
            }
            self.continuation = continuation
            return true
        }

        func markLaunched() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            hasLaunched = true
            return pendingTerminate || isCancelled || didFinish
        }

        func requestTerminate() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if hasLaunched {
                return true
            }
            pendingTerminate = true
            return false
        }

        func setTimer(_ timer: DispatchSourceTimer) {
            lock.lock()
            if didFinish {
                lock.unlock()
                timer.cancel()
                timer.resume()
                return
            }
            self.timeoutTimer = timer
            lock.unlock()
            timer.resume()
        }

        func setReadSources(_ sources: [DispatchSourceRead]) {
            lock.lock()
            defer { lock.unlock() }
            if didFinish {
                for s in sources where !s.isCancelled {
                    s.cancel()
                }
            } else {
                self.readSources = sources
            }
        }

        func complete() -> CheckedContinuation<(exitCode: Int32, stdout: Data, stderr: Data), Error>? {
            lock.lock()
            defer { lock.unlock() }
            guard !didFinish else { return nil }
            didFinish = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            let cont = continuation
            continuation = nil
            return cont
        }

        func markCancelled() -> CheckedContinuation<(exitCode: Int32, stdout: Data, stderr: Data), Error>? {
            lock.lock()
            defer { lock.unlock() }
            isCancelled = true
            guard !didFinish else { return nil }
            didFinish = true
            timeoutTimer?.cancel()
            timeoutTimer = nil
            let cont = continuation
            continuation = nil
            return cont
        }

        func cancelReadSources() {
            lock.lock()
            let shouldCancel = !pipesCleaned
            pipesCleaned = true
            let sources = readSources
            readSources = []
            lock.unlock()
            if shouldCancel {
                for s in sources where !s.isCancelled {
                    s.cancel()
                }
            }
        }
    }

    /// Executes an ADB command asynchronously without blocking Swift concurrency threads.
    @discardableResult
    public func run(args: [String]) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        try await run(args: args, endpoint: nil, timeout: nil, maxOutputBytes: nil)
    }

    /// Executes an ADB command asynchronously with unified endpoint `-L`, env sanitization, timeout, and cancellation.
    @discardableResult
    public func run(
        args: [String],
        endpoint: ADBServerEndpoint? = nil,
        timeout: TimeInterval? = nil,
        maxOutputBytes: Int? = nil
    ) async throws -> (exitCode: Int32, stdout: String, stderr: String) {
        let result = try await runBinary(args: args, endpoint: endpoint, timeout: timeout, maxOutputBytes: maxOutputBytes)
        return (result.exitCode, String(decoding: result.stdout, as: UTF8.self), String(decoding: result.stderr, as: UTF8.self))
    }

    func runBinary(args: [String], endpoint: ADBServerEndpoint? = nil, timeout: TimeInterval?,
                   maxOutputBytes: Int?) async throws -> (exitCode: Int32, stdout: Data, stderr: Data) {
        try Task.checkCancellation()

        let config = try prepareProcessConfiguration(args: args, endpoint: endpoint)
        let process = Process()
        process.executableURL = config.executableURL
        process.arguments = config.arguments
        process.environment = config.environment

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = BufferBox(maxBytes: maxOutputBytes)
        let errBox = BufferBox(maxBytes: maxOutputBytes)

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        let ioQueue = sharedIOQueue
        let state = RunState()

        Self.configureNonBlocking(outHandle)
        Self.configureNonBlocking(errHandle)

        let outSource = DispatchSource.makeReadSource(fileDescriptor: outHandle.fileDescriptor, queue: ioQueue)
        let errSource = DispatchSource.makeReadSource(fileDescriptor: errHandle.fileDescriptor, queue: ioQueue)

        outSource.setEventHandler {
            let eof = Self.drainNonBlocking(outHandle, into: outBox)
            if eof && !outSource.isCancelled {
                outSource.cancel()
            }
        }
        errSource.setEventHandler {
            let eof = Self.drainNonBlocking(errHandle, into: errBox)
            if eof && !errSource.isCancelled {
                errSource.cancel()
            }
        }
        // Keep Pipe objects alive until DispatchSource cancels so fd remains valid.
        outSource.setCancelHandler { _ = outPipe }
        errSource.setCancelHandler { _ = errPipe }

        @Sendable func detachSourcesOnIOQueue() {
            ioQueue.async {
                state.cancelReadSources()
            }
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.attach(continuation: continuation) else {
                    if !outSource.isCancelled { outSource.cancel() }
                    if !errSource.isCancelled { errSource.cancel() }
                    outSource.resume()
                    errSource.resume()
                    continuation.resume(throwing: CancellationError())
                    return
                }

                state.setReadSources([outSource, errSource])
                outSource.resume()
                errSource.resume()

                process.terminationHandler = { terminatedProcess in
                    ioQueue.async {
                        _ = Self.drainNonBlocking(outHandle, into: outBox)
                        _ = Self.drainNonBlocking(errHandle, into: errBox)
                        state.cancelReadSources()

                        guard let cont = state.complete() else { return }
                        cont.resume(returning: (terminatedProcess.terminationStatus, outBox.extract(), errBox.extract()))
                    }
                }

                guard !state.isFinished else {
                    detachSourcesOnIOQueue()
                    return
                }

                do {
                    try process.run()
                } catch {
                    detachSourcesOnIOQueue()
                    if let cont = state.complete() {
                        cont.resume(throwing: error)
                    }
                    return
                }

                if state.markLaunched() {
                    if process.isRunning {
                        process.terminate()
                    }
                    detachSourcesOnIOQueue()
                    return
                }

                if let timeout, timeout > 0 {
                    let timer = DispatchSource.makeTimerSource(queue: ioQueue)
                    timer.schedule(deadline: .now() + timeout)
                    timer.setEventHandler {
                        guard let cont = state.complete() else { return }
                        if state.requestTerminate(), process.isRunning {
                            process.terminate()
                        }
                        state.cancelReadSources()
                        let formatted = String(format: "%.2g", timeout)
                        cont.resume(throwing: ADBFileError.adbServerStartFailed("adb 命令执行超时（\(formatted) 秒）"))
                    }
                    state.setTimer(timer)
                }
            }
        } onCancel: {
            if let cont = state.markCancelled() {
                if state.requestTerminate(), process.isRunning {
                    process.terminate()
                }
                detachSourcesOnIOQueue()
                cont.resume(throwing: CancellationError())
            } else if state.requestTerminate(), process.isRunning {
                process.terminate()
            }
        }
    }

    /// Spawns a long-running ADB background process (e.g. scrcpy-server) with unified endpoint & sanitized environment.
    public func spawn(
        args: [String],
        endpoint: ADBServerEndpoint? = nil,
        onExit: (@Sendable (Int32) -> Void)? = nil,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) throws -> Process {
        let config = try prepareProcessConfiguration(args: args, endpoint: endpoint)
        let process = Process()
        process.executableURL = config.executableURL
        process.arguments = config.arguments
        process.environment = config.environment

        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = outPipe

        // A short-lived encoder can exit before the last readability callback. Drain its
        // diagnostics and report termination in order, without waiting for an inherited fd.
        let handle = outPipe.fileHandleForReading
        Self.configureNonBlocking(handle)
        let queue = sharedIOQueue
        let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
        @Sendable func drain() {
            let box = BufferBox(maxBytes: nil)
            let eof = Self.drainNonBlocking(handle, into: box)
            let bytes = box.extract()
            if !bytes.isEmpty { onOutput?(String(decoding: bytes, as: UTF8.self)) }
            if eof { source.cancel() }
        }
        source.setEventHandler { drain() }
        source.setCancelHandler { _ = outPipe }
        process.terminationHandler = { terminated in
            queue.async {
                drain()
                source.cancel()
                onExit?(terminated.terminationStatus)
            }
        }
        source.resume()
        do {
            try process.run()
        } catch {
            source.cancel()
            throw error
        }
        return process
    }

    private static func configureNonBlocking(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return }
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    /// Reads all available bytes without blocking; returns `true` when EOF or fatal read error occurs.
    @discardableResult
    private static func drainNonBlocking(_ handle: FileHandle, into box: BufferBox) -> Bool {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return true }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let bytesRead = Darwin.read(fd, &buffer, buffer.count)
            if bytesRead > 0 {
                box.append(Data(buffer[0..<bytesRead]))
            } else if bytesRead == 0 {
                return true
            } else {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EAGAIN || err == EWOULDBLOCK {
                    return false
                }
                return true
            }
        }
    }
}

private extension Bundle {
    static var module: Bundle? {
        Bundle(for: ADBProcessRunnerBox.self)
    }
}

private class ADBProcessRunnerBox {}
