import AppKit

enum Workspace {
    static let root = URL.applicationSupportDirectory.appending(path: "SpaceDS/Workspace", directoryHint: .isDirectory)

    static func open() {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            NSWorkspace.shared.open(root)
        } catch { NSApp.presentError(error) }
    }

    @MainActor static func save(_ source: String, language: String, in window: NSWindow?) {
        guard ["python", "py", "latex", "tex"].contains(language),
              !source.isEmpty, source.utf8.count <= 256_000,
              let window else { return }
        let python = ["python", "py"].contains(language)
        let folder = root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let script = folder.appending(path: python ? "script.py" : "document.tex")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(source.utf8).write(to: script, options: .atomic)
        } catch { NSApp.presentError(error); return }

        let preview = NSAlert()
        preview.messageText = script.lastPathComponent
        preview.informativeText = "Script saved. Review the code before running it."
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 190))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = source
        scroll.documentView = text
        preview.accessoryView = scroll
        preview.addButton(withTitle: "Open Folder")
        preview.addButton(withTitle: "Run")
        preview.addButton(withTitle: "Close")
        preview.beginSheetModal(for: window) { response in
            if response == .alertFirstButtonReturn { NSWorkspace.shared.open(folder) }
            guard response == .alertSecondButtonReturn else { return }
            Task {
                // Execute the reviewed bytes even if the saved file was edited while the sheet was open.
                let execution = folder.appending(path: "run-\(UUID())", directoryHint: .isDirectory)
                do {
                    try FileManager.default.createDirectory(at: execution, withIntermediateDirectories: false)
                    let reviewed = execution.appending(path: script.lastPathComponent)
                    try Data(source.utf8).write(to: reviewed, options: .atomic)
                    let result = try await Task.detached { try run(reviewed, python: python) }.value
                    showResult(result, directory: execution, window: window)
                } catch { showResult(error.localizedDescription, directory: folder, window: window) }
            }
        }
    }

    @MainActor private static func showResult(_ message: String, directory: URL, window: NSWindow) {
        let alert = NSAlert()
        alert.messageText = "Local Run"
        alert.informativeText = message
        alert.addButton(withTitle: "Open Folder")
        alert.addButton(withTitle: "Close")
        alert.beginSheetModal(for: window) {
            if $0 == .alertFirstButtonReturn { NSWorkspace.shared.open(directory) }
        }
    }

    private static func run(_ script: URL, python: Bool) throws -> String {
        let candidates = python ? ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"]
            : ["/Library/TeX/texbin/xelatex", "/usr/local/bin/xelatex"]
        guard let command = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }),
              FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec") else {
            throw AppError.message("The interpreter or sandbox is unavailable.")
        }
        let launcher = URL(fileURLWithPath: command).resolvingSymlinksInPath()
        let embeddedPython = launcher.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/Python.app/Contents/MacOS/Python")
        let tool = python && FileManager.default.isExecutableFile(atPath: embeddedPython.path) ? embeddedPython : launcher
        let folder = script.deletingLastPathComponent()
        let miktex = tool.lastPathComponent == "miktex-xetex"
        let compileArgs = miktex
            ? ["--alias=xelatex", "--disable-installer", "--disable-write18", "--undump=xelatex", "-no-pdf"]
            : ["-no-shell-escape", "-no-pdf"]
        let args = python ? ["-I", "-B", script.path]
            : compileArgs + ["-interaction=nonstopmode", "-halt-on-error", script.path]
        let (success, summary, compilationLog) = try isolated(tool: tool, args: args, folder: folder, miktex: miktex)
        var log = compilationLog
        var result = summary
        if success && !python {
            let converter = URL(fileURLWithPath: command).deletingLastPathComponent().appending(path: "xdvipdfmx").resolvingSymlinksInPath()
            let stem = script.deletingPathExtension().lastPathComponent
            let (_, summary, converterLog) = try isolated(tool: converter, args: ["-o", stem + ".pdf", stem + ".xdv"], folder: folder, miktex: miktex)
            result = summary
            log += "\n" + converterLog
        }
        try Data(log.utf8).write(to: folder.appending(path: "run-output.txt"), options: .atomic)
        return result
    }

    private static func isolated(tool: URL, args: [String], folder: URL, miktex: Bool) throws -> (Bool, String, String) {
        func literal(_ path: String) -> String {
            "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let directory = folder.path.withCString { path -> String in
            guard let resolved = realpath(path, nil) else { return literal(folder.path) }
            defer { free(resolved) }
            return literal(String(cString: resolved))
        }
        let miktexRoot = URL.homeDirectory.appending(path: "Library/Application Support/MiKTeX/texmfs")
        let runtime = ["/System", "/usr/lib", "/usr/share", "/Library/Developer/CommandLineTools", "/Library/Frameworks/Python.framework", "/opt/homebrew/Cellar", "/usr/local/Cellar", "/usr/local/texlive", "/Library/Apple/usr/libexec/oah", "/Applications/MiKTeX Console.app/Contents"]
            + (miktex ? ["/Library/Application Support/MiKTeX/texmfs"] + ["install", "config", "data"].map { miktexRoot.appending(path: $0).path } : [])
        let readRules = runtime.map { "(subpath \(literal($0)))" }.joined(separator: " ")
        let profile = """
        (version 1)
        (deny default)
        (import "/System/Library/Sandbox/Profiles/dyld-support.sb")
        (allow file-read-metadata)
        (allow file-map-executable \(readRules))
        (allow file-read-data (subpath \(directory)) \(readRules) (literal "/dev/null") (literal "/dev/urandom") (literal "/private/etc/localtime") (literal "/private/etc/passwd") (literal "/Library/Preferences/.GlobalPreferences.plist"))
        (allow file-write* (subpath \(directory)) (literal "/dev/null"))
        (allow process-exec (literal \(literal(tool.path))))
        (allow sysctl-read)
        (allow system-info)
        (allow mach-lookup (global-name "com.apple.system.logger" "com.apple.logd" "com.apple.system.opendirectoryd.libinfo" "com.apple.system.notification_center" "com.apple.FSEvents"))
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", profile, tool.path] + args
        process.currentDirectoryURL = folder
        process.environment = ["HOME": folder.path, "TMPDIR": folder.path, "PATH": "/usr/bin:/bin", "TEXMFVAR": folder.path, "TEXMFCACHE": folder.path]
        if miktex {
            process.environment?["MIKTEX_USERINSTALL"] = miktexRoot.appending(path: "install").path
            process.environment?["MIKTEX_USERCONFIG"] = miktexRoot.appending(path: "config").path
            process.environment?["MIKTEX_USERDATA"] = miktexRoot.appending(path: "data").path
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        var log = Data()
        while let chunk = try pipe.fileHandleForReading.read(upToCount: 4096), !chunk.isEmpty {
            log.append(chunk.prefix(max(0, 8192 - log.count)))
        }
        process.waitUntilExit()
        timeout.cancel()
        let details = String(decoding: log, as: UTF8.self)
        if process.terminationReason == .uncaughtSignal { return (false, "Execution was interrupted. Check the log in the folder.", details) }
        return process.terminationStatus == 0 ? (true, "Done. Files were saved in the task folder.", details)
            : (false, "Exit code: \(process.terminationStatus).\n" + String(details.suffix(600)), details)
    }
}
