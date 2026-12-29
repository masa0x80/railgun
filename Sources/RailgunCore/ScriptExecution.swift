import Foundation

/// スクリプトの 1 回の実行。
public final class ScriptExecution: @unchecked Sendable {
    public struct Result: Sendable {
        public let exitCode: Int32
        public let output: String
        public var succeeded: Bool { exitCode == 0 }

        public var firstLine: String? { lines.first }
        public var lastLine: String? { lines.last }
        private var lines: [String] {
            output.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
    }

    private static let maxOutputBytes = 2 * 1024 * 1024

    private let command: ScriptCommand
    private let process = Process()
    private let lock = NSLock()
    private var data = Data()
    private var isCancelled = false

    public init(command: ScriptCommand, arguments: [String]) {
        self.command = command
        let values = zip(command.arguments, arguments).map { definition, value in
            definition.percentEncoded
                ? value.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? value
                : value
        }
        let path = command.file.path
        if FileManager.default.isExecutableFile(atPath: path) {
            process.executableURL = command.file
            process.arguments = values
        } else {
            // 実行権限がなくても shebang に従って起動する
            let interpreter = Self.interpreter(of: command.file)
            process.executableURL = URL(fileURLWithPath: interpreter[0])
            process.arguments = interpreter.dropFirst() + [path] + values
        }
        process.currentDirectoryURL = command.workingDirectory
        process.standardInput = FileHandle.nullDevice

        var environment = ProcessInfo.processInfo.environment
        // GUI アプリの PATH には Homebrew などが含まれない
        let inherited = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let extra = ["/opt/homebrew/bin", "/usr/local/bin"]
            .filter { !inherited.split(separator: ":").map(String.init).contains($0) }
        environment["PATH"] = (extra + [inherited]).joined(separator: ":")
        environment["LANG"] = environment["LANG"] ?? "en_US.UTF-8"
        process.environment = environment
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func interpreter(of file: URL) -> [String] {
        guard let handle = try? FileHandle(forReadingFrom: file),
              let head = try? handle.read(upToCount: 1024),
              let line = String(decoding: head, as: UTF8.self).split(whereSeparator: \.isNewline).first,
              line.hasPrefix("#!") else { return ["/bin/bash"] }
        let parts = line.dropFirst(2).split(separator: " ").map(String.init)
        return parts.isEmpty ? ["/bin/bash"] : parts
    }

    /// これまでの出力（標準出力と標準エラー出力）。
    public var output: String {
        lock.withLock { Self.stripANSI(String(decoding: data, as: UTF8.self)) }
    }

    public func run() async -> Result {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let reader = pipe.fileHandleForReading

        let exitCode: Int32 = await withCheckedContinuation { continuation in
            reader.readabilityHandler = { [self] handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                } else {
                    lock.withLock {
                        if data.count < Self.maxOutputBytes { data.append(chunk) }
                    }
                }
            }
            process.terminationHandler = { process in
                // バックグラウンドの子プロセスがパイプを握ったままでも終わるよう、
                // EOF を待たず、残りの出力を読む猶予だけを置く
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
                    reader.readabilityHandler = nil
                    continuation.resume(returning: process.terminationStatus)
                }
            }
            do {
                try lock.withLock {
                    if isCancelled { throw CancellationError() }
                    try process.run()
                }
            } catch {
                process.terminationHandler = nil
                reader.readabilityHandler = nil
                lock.withLock { data = Data("実行できませんでした: \(error.localizedDescription)".utf8) }
                continuation.resume(returning: -1)
            }
        }
        return Result(exitCode: exitCode, output: output)
    }

    public func cancel() {
        lock.withLock {
            isCancelled = true
            if process.isRunning { process.terminate() }
        }
    }

    static func stripANSI(_ text: String) -> String {
        text.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
    }
}
