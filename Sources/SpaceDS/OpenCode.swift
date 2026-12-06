import AppKit

enum OpenCode {
    static func prepare(chat: Chat, directory: URL) throws -> URL {
        let session = id("ses")
        let handoff = Workspace.root.deletingLastPathComponent()
            .appending(path: "OpenCode/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: handoff, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let data = handoff.appending(path: "session.json")
        try export(chat: chat, session: session, directory: directory).write(to: data, options: .atomic)
        let script = handoff.appending(path: "Open in OpenCode.command")
        let launcher = """
        #!/bin/zsh -l
        cd \(quote(directory.path)) || exit 1
        if ! command -v opencode >/dev/null 2>&1; then
          for candidate in "$HOME"/.opencode/bin/opencode /opt/homebrew/bin/opencode /usr/local/bin/opencode "$HOME"/.nvm/versions/node/*/bin/opencode(N); do
            if [[ -x "$candidate" ]]; then
              export PATH="${candidate:h}:$PATH"
              break
            fi
          done
        fi
        if ! command -v opencode >/dev/null 2>&1; then
          print -u2 'OpenCode was not found. Install the CLI and try opening it from SpaceDS again.'
          exit 127
        fi
        opencode session import \(quote(data.path)) --directory "$PWD" || exit $?
        exec opencode "$PWD" --session \(quote(session))
        """
        try Data(launcher.utf8).write(to: script, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        return script
    }

    static func export(chat: Chat, session: String, directory: URL) throws -> Data {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        var messages: [[String: Any]] = []
        func append(_ text: String, role: String, model: String? = nil) {
            let timestamp = now - chat.turns.count * 2 + messages.count
            var message: [String: Any] = ["id": id("msg", milliseconds: timestamp),
                                          "type": role, "time": ["created": timestamp]]
            if role == "assistant" {
                message["time"] = ["created": timestamp, "completed": timestamp]
                message["agent"] = "build"
                message["model"] = ["providerID": "deepseek", "id": model ?? DeepSeek.defaultModel]
                message["content"] = [["type": "text", "text": text]]
                message["finish"] = "stop"
            } else {
                message["text"] = text
            }
            messages.append(message)
        }
        for turn in chat.turns {
            append(turn.question, role: "user")
            if let answer = turn.answer { append(answer, role: "assistant", model: turn.model) }
        }
        return try JSONSerialization.data(withJSONObject: [
            "info": ["id": session, "projectID": "global", "location": ["directory": directory.path],
                     "title": String(chat.turns.first?.question.prefix(72) ?? "SpaceDS"), "cost": 0,
                     "tokens": ["input": 0, "output": 0, "reasoning": 0, "cache": ["read": 0, "write": 0]],
                     "time": ["created": now, "updated": now]],
            "messages": messages
        ])
    }

    private static func id(_ prefix: String, milliseconds: Int = Int(Date().timeIntervalSince1970 * 1000)) -> String {
        let timestamp = String(format: "%012llx", UInt64(milliseconds) << 4)
        return prefix + "_" + timestamp + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(14)
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
