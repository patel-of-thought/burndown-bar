import Foundation
import Darwin

final class AntigravityACPClient {
    static func resolveBinary(environment: [String: String] = ProcessInfo.processInfo.environment,
                              homeDirectory: String = NSHomeDirectory(),
                              fileManager: FileManager = .default) -> String? {
        var candidates: [String] = []
        if let path = environment["PATH"] {
            for entry in path.split(separator: ":") where !entry.isEmpty {
                candidates.append(URL(fileURLWithPath: String(entry)).appendingPathComponent("agy").path)
            }
        }
        candidates.append(contentsOf: [
            URL(fileURLWithPath: homeDirectory).appendingPathComponent(".local/bin/agy").path,
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ])
        var seen = Set<String>()
        for candidate in candidates where seen.insert(candidate).inserted {
            if fileManager.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    func fetch() async throws -> Account {
        guard let binary = Self.resolveBinary() else {
            throw SubscriptionError.message("Antigravity CLI (agy) was not found. Install agy and sign in with `agy acp --login`, then click Refresh.")
        }
        let clientVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return try await Task.detached(priority: .utility) {
            try Self.runACP(binary: binary, clientVersion: clientVersion)
        }.value
    }

    private static func runACP(binary: String, clientVersion: String) throws -> Account {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("burndownbar-acp-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let process = Process()
            let inputPipe = Pipe()
            let outputPipe = Pipe()
            process.executableURL = URL(fileURLWithPath: binary)
            process.arguments = ["acp", "--disable-telemetry"]
            process.currentDirectoryURL = tempDir
            process.standardInput = inputPipe
            process.standardOutput = outputPipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            try? inputPipe.fileHandleForReading.close()
            try? outputPipe.fileHandleForWriting.close()

            defer {
                try? inputPipe.fileHandleForWriting.close()
                try? outputPipe.fileHandleForReading.close()
                if process.isRunning {
                    process.terminate()
                    let stopDeadline = Date().addingTimeInterval(2)
                    while process.isRunning && Date() < stopDeadline {
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    if process.isRunning {
                        kill(process.processIdentifier, SIGKILL)
                    }
                }
                process.waitUntilExit()
            }

            let writer = inputPipe.fileHandleForWriting
            let readerFD = outputPipe.fileHandleForReading.fileDescriptor
            var buffer = Data()
            let deadline = Date().addingTimeInterval(45)

            func send(_ object: JSON) throws {
                var data = try JSONSerialization.data(withJSONObject: object)
                data.append(0x0A)
                try writer.write(contentsOf: data)
            }

            func readLine() throws -> Data {
                while true {
                    if let newline = buffer.firstIndex(of: 0x0A) {
                        let line = buffer[..<newline]
                        buffer.removeSubrange(...newline)
                        return Data(line)
                    }
                    let remaining = deadline.timeIntervalSinceNow
                    guard remaining > 0 else {
                        throw SubscriptionError.message("Antigravity ACP timed out. Check your connection or run `agy acp --login`, then refresh.")
                    }
                    var pollFD = pollfd(fd: readerFD, events: Int16(POLLIN), revents: 0)
                    let timeoutMs = Int32(min(max(remaining * 1000, 50), 1000))
                    let ready = poll(&pollFD, 1, timeoutMs)
                    if ready == 0 { continue }
                    if ready < 0 {
                        if errno == EINTR { continue }
                        throw SubscriptionError.message("Antigravity ACP stream closed unexpectedly.")
                    }
                    var chunk = [UInt8](repeating: 0, count: 65536)
                    let count = read(readerFD, &chunk, chunk.count)
                    if count <= 0 {
                        throw SubscriptionError.message("Antigravity ACP exited before responding. Sign in with `agy acp --login` and refresh.")
                    }
                    buffer.append(contentsOf: chunk.prefix(count))
                    if buffer.count > 4_000_000 {
                        throw SubscriptionError.message("Antigravity ACP response was too large.")
                    }
                }
            }

            func receive(requestID: Int) throws -> JSON {
                while true {
                    let line = try readLine()
                    guard !line.isEmpty,
                          let message = try? JSONSerialization.jsonObject(with: line) as? JSON else {
                        continue
                    }
                    if message["method"] != nil, let incomingID = message["id"] {
                        try send([
                            "jsonrpc": "2.0",
                            "id": incomingID,
                            "error": ["code": -32601, "message": "Unsupported client method"],
                        ])
                        continue
                    }
                    if let id = message["id"] as? Int, id == requestID, message["method"] == nil {
                        if let error = message["error"] as? JSON {
                            let code = string(error["code"]) ?? "unknown"
                            throw SubscriptionError.message("Antigravity ACP sign-in required or unavailable (code \(code)). Run `agy acp --login` in Terminal, then click Refresh.")
                        }
                        guard let result = message["result"] as? JSON else {
                            throw SubscriptionError.message("Antigravity ACP returned an unexpected response.")
                        }
                        return result
                    }
                }
            }

            try send([
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": [
                    "protocolVersion": 1,
                    "clientCapabilities": [:],
                    "clientInfo": ["name": "burndownbar", "version": clientVersion],
                ],
            ])
            let initialization = try receive(requestID: 1)

            try send([
                "jsonrpc": "2.0",
                "id": 2,
                "method": "session/new",
                "params": [
                    "cwd": tempDir.path,
                    "mcpServers": [],
                ],
            ])
            let session = try receive(requestID: 2)

            return try AdditionalParsers.antigravityACP(initialization: initialization, session: session)
    }
}
