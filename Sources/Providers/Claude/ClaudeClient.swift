import Foundation

struct ClaudeStatusLineClient {
    static var home: URL { FileManager.default.homeDirectoryForCurrentUser }
    static var defaultSnapshotURL: URL {
        home.appendingPathComponent("Library/Caches/local.burndownbar/claude-status.json")
    }
    static var defaultHookScriptURL: URL {
        home.appendingPathComponent("Library/Application Support/BurndownBar/claude-statusline-hook.sh")
    }
    static var defaultUpstreamURL: URL {
        home.appendingPathComponent("Library/Application Support/BurndownBar/claude-statusline-upstream.txt")
    }
    static var defaultSettingsURL: URL {
        home.appendingPathComponent(".claude/settings.json")
    }

    let snapshotURL: URL
    let hookScriptURL: URL
    let upstreamURL: URL
    let settingsURL: URL

    init(
        snapshotURL: URL = defaultSnapshotURL,
        hookScriptURL: URL = defaultHookScriptURL,
        upstreamURL: URL = defaultUpstreamURL,
        settingsURL: URL = defaultSettingsURL
    ) {
        self.snapshotURL = snapshotURL
        self.hookScriptURL = hookScriptURL
        self.upstreamURL = upstreamURL
        self.settingsURL = settingsURL
    }

    static func hookScriptContents(snapshotURL: URL, upstreamURL: URL) -> String {
        let escapedSnapshot = shellSingleQuoted(snapshotURL.path)
        let escapedUpstream = shellSingleQuoted(upstreamURL.path)
        return """
        #!/bin/sh
        # BurndownBar Claude Code statusLine hook
        # Captures Claude Code's native statusLine JSON payload locally (no network calls, no credentials).
        umask 077
        snapshot_path=\(escapedSnapshot)
        upstream_file=\(escapedUpstream)
        mkdir -p "$(dirname "$snapshot_path")" 2>/dev/null || true
        tmp="$snapshot_path.$$.tmp"
        payload="$(cat)"
        if [ -n "$payload" ]; then
          if printf '%s' "$payload" > "$tmp" 2>/dev/null; then
            mv -f "$tmp" "$snapshot_path" 2>/dev/null || rm -f "$tmp" 2>/dev/null
          else
            rm -f "$tmp" 2>/dev/null
          fi
        fi
        if [ -s "$upstream_file" ]; then
          upstream_cmd="$(cat "$upstream_file")"
          printf '%s' "$payload" | /bin/sh -c "$upstream_cmd"
        fi
        """
    }

    static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func manualSettingsSnippet(hookScriptURL: URL = defaultHookScriptURL) -> String {
        let settings: JSON = ["statusLine": ["type": "command", "command": shellSingleQuoted(hookScriptURL.path)]]
        let data = try! JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private var hookCommand: String { Self.shellSingleQuoted(hookScriptURL.path) }

    // Recognize the old unquoted command when reinstalling or removing the hook,
    // so it cannot become its own upstream command.
    private func isOwnCommand(_ command: String) -> Bool {
        command == hookCommand || command == hookScriptURL.path
    }

    func isHookInstalled() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: hookScriptURL.path),
              let data = try? Data(contentsOf: settingsURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? JSON,
              let statusLine = root["statusLine"] as? JSON,
              let command = statusLine["command"] as? String else { return false }
        return command == hookCommand
    }

    @discardableResult
    func repairLegacyHookCommand() throws -> Bool {
        guard let data = try? Data(contentsOf: settingsURL),
              var settings = try? JSONSerialization.jsonObject(with: data) as? JSON,
              var statusLine = settings["statusLine"] as? JSON,
              statusLine["command"] as? String == hookScriptURL.path else { return false }
        statusLine["command"] = hookCommand
        settings["statusLine"] = statusLine
        let encoded = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: settingsURL, options: .atomic)
        return true
    }

    func hasSnapshot() -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: snapshotURL.path),
              let size = attrs[.size] as? NSNumber else { return false }
        return size.intValue > 0
    }

    @discardableResult
    func installHook() throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: hookScriptURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: snapshotURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var settings: JSON = [:]
        if fm.fileExists(atPath: settingsURL.path) {
            let data = try Data(contentsOf: settingsURL)
            if !data.isEmpty {
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? JSON else {
                    throw SubscriptionError.message("Existing ~/.claude/settings.json is not a JSON object. Update it manually instead.")
                }
                settings = parsed
            }
        }

        var chainedExisting = false
        if let existing = settings["statusLine"] as? JSON,
           let existingCommand = existing["command"] as? String,
           !existingCommand.isEmpty,
           !isOwnCommand(existingCommand) {
            try existingCommand.write(to: upstreamURL, atomically: true, encoding: .utf8)
            chainedExisting = true
        }

        let script = Self.hookScriptContents(snapshotURL: snapshotURL, upstreamURL: upstreamURL)
        try script.write(to: hookScriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hookScriptURL.path)

        settings["statusLine"] = [
            "type": "command",
            "command": hookCommand,
        ]
        let encoded = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
        try encoded.write(to: settingsURL, options: .atomic)

        if chainedExisting {
            return "Installed the Claude Code statusLine hook in ~/.claude/settings.json and preserved your existing statusLine command. Restart Claude Code, then send a prompt to capture usage."
        }
        return "Installed the Claude Code statusLine hook in ~/.claude/settings.json. Restart Claude Code, then send a prompt to capture usage."
    }

    @discardableResult
    func removeHook() throws -> String {
        let fm = FileManager.default
        var restoredPrevious = false
        if fm.fileExists(atPath: settingsURL.path) {
            let data = try Data(contentsOf: settingsURL)
            if !data.isEmpty, var settings = try JSONSerialization.jsonObject(with: data) as? JSON,
               let statusLine = settings["statusLine"] as? JSON,
               let command = statusLine["command"] as? String, isOwnCommand(command) {
                if let previous = try? String(contentsOf: upstreamURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                   !previous.isEmpty {
                    settings["statusLine"] = ["type": "command", "command": previous]
                    restoredPrevious = true
                } else {
                    settings.removeValue(forKey: "statusLine")
                }
                let encoded = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
                try encoded.write(to: settingsURL, options: .atomic)
            }
        }
        try? fm.removeItem(at: hookScriptURL)
        try? fm.removeItem(at: upstreamURL)
        if restoredPrevious {
            return "Removed the BurndownBar statusLine hook and restored your previous Claude Code statusLine command."
        }
        return "Removed the BurndownBar statusLine hook from ~/.claude/settings.json."
    }

    func fetch(now: Date = Date()) throws -> Account {
        let repaired = try repairLegacyHookCommand()
        guard FileManager.default.fileExists(atPath: snapshotURL.path),
              let data = try? Data(contentsOf: snapshotURL), !data.isEmpty else {
            if isHookInstalled() {
                let prefix = repaired ? "Repaired the Claude Code statusLine hook command." : "Claude Code statusLine hook is installed."
                throw SubscriptionError.message("\(prefix) Restart Claude Code, then send a prompt to capture rate limits.")
            }
            throw SubscriptionError.message("Install the Claude Code statusLine hook in Connections to read local rate limits without OAuth tokens or cookies.")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? JSON else {
            throw SubscriptionError.message("The Claude Code statusLine snapshot could not be parsed.")
        }
        let capturedAt = (try? FileManager.default.attributesOfItem(atPath: snapshotURL.path)[.modificationDate]) as? Date
        return try AdditionalParsers.claudeStatusLine(json, capturedAt: capturedAt, now: now)
    }
}

extension SubscriptionClient {
    func fetchClaude() throws -> Account {
        try ClaudeStatusLineClient().fetch()
    }
}
