import AppKit
import PDFKit
import UniformTypeIdentifiers
import ImageIO

struct Attachment: Codable, Identifiable {
    var id = UUID()
    let path: String
    var pasted = false
    var name: String { pasted ? "Pasted image" : URL(fileURLWithPath: path).lastPathComponent }

    func thumbnail(maxPixels: Int) -> NSImage? {
        guard let image = LocalFiles.imageThumbnail(URL(fileURLWithPath: path), maxPixels: maxPixels) else {
            return nil
        }
        return NSImage(cgImage: image, size: .zero)
    }

    static func clipboardPNG(_ board: NSPasteboard) -> Data? {
        let rasterTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("org.webmproject.webp")]
        let image = rasterTypes.lazy.compactMap { board.data(forType: $0).flatMap(NSImage.init(data:)) }.first
            ?? NSImage(pasteboard: board)
        let fileImage = {
            (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?
                .first(where: LocalFiles.isImage).flatMap(NSImage.init(contentsOf:))
        }
        guard let image = image ?? fileImage(), let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
    }

    static func paste() throws -> Attachment? {
        guard let png = clipboardPNG(.general) else { return nil }
        let folder = URL.applicationSupportDirectory.appending(path: "SpaceDS/Images")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: UUID().uuidString + ".png")
        try png.write(to: url, options: .atomic)
        return Attachment(path: url.path, pasted: true)
    }
}

/// A file the model wrote with the `write_file` tool.
struct WrittenFile: Codable, Identifiable, Hashable {
    var id = UUID()
    let path: String
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

struct LocalFiles {
    let folder: String?
    let attachments: [Attachment]
    /// Fallback folder for generated files when the chat has no linked folder.
    let workspace: URL?
    private static let limit = 64_000
    private static let writeLimit = 1_000_000

    /// Generated files are turned off for now. Set to true to offer `write_file` again.
    static let writingEnabled = false

    static let tools: [[String: Any]] = ["list_files", "read_file"].map { name in
        ["type": "function", "name": name,
         "description": name == "list_files" ? "List granted attachments and immediate children of a granted folder. Use an empty path for the root." : "Read a granted local file. Use a path returned by list_files.",
         "parameters": ["type": "object", "properties": ["path": ["type": "string"]], "required": ["path"], "additionalProperties": false]]
    }

    static let writeTools: [[String: Any]] = [[
        "type": "function", "name": "write_file",
        "description": "Save a generated file in the chat's working folder. Pass the complete content and a relative path such as notes.md or src/main.py. An existing file is replaced only when overwrite is true.",
        "parameters": [
            "type": "object",
            "properties": [
                "path": ["type": "string"],
                "content": ["type": "string"],
                "overwrite": ["type": "boolean"]
            ],
            "required": ["path", "content"],
            "additionalProperties": false
        ]
    ]]

    private func resolve(_ path: String, directory: Bool) throws -> URL {
        let root = folder.map { URL(fileURLWithPath: $0) }
        if let root, root.resolvingSymlinksInPath().standardizedFileURL.path != root.path {
            throw AppError.message("The granted folder has moved. Choose it again.")
        }
        let original: URL
        if path.hasPrefix("/") { original = URL(fileURLWithPath: path) }
        else if let root { original = root.appending(path: path) }
        else if let workspace { original = workspace.appending(path: path) }
        else { throw AppError.message("Use an attached file path.") }
        let url = original.resolvingSymlinksInPath().standardizedFileURL
        let explicitlyAttached = attachments.contains {
            $0.path == original.path && URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().standardizedFileURL.path == $0.path
        }
        let inFolder = root.map { url.path == $0.path || url.path.hasPrefix($0.path == "/" ? "/" : $0.path + "/") } ?? false
        let inWorkspace = workspace.map { Self.contains(url, in: $0) } ?? false
        guard inFolder || inWorkspace || (!directory && explicitlyAttached) else {
            throw AppError.message("This path is outside the granted file scope.")
        }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
        guard directory ? values?.isDirectory == true : values?.isRegularFile == true,
              FileManager.default.isReadableFile(atPath: url.path) else {
            throw AppError.message("“\(url.lastPathComponent)” is unavailable. Attach it again or choose another folder.")
        }
        return url
    }

    func run(name: String, arguments: String) throws -> (parts: [[String: String]], file: WrittenFile?) {
        guard let args = try JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any] else {
            throw AppError.message("The file request was not valid JSON.")
        }
        if name == "write_file" {
            let file = try write(args)
            return ([["type": "input_text", "text": "Saved “\(file.name)” at \(file.path)."]], file)
        }
        guard let path = args["path"] as? String else { throw AppError.message("A file path is required.") }
        if name == "list_files" {
            var names = path.isEmpty ? attachments.map(\.path) : []
            if folder != nil || !path.isEmpty {
                let url = try resolve(path, directory: true)
                var listingError: Error?
                if let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil,
                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles], errorHandler: { _, error in
                        listingError = error
                        return false
                    }) {
                    names += entries.prefix(200).compactMap { item in
                        guard let entry = item as? URL,
                              (try? resolve(entry.path, directory: false)) != nil
                                || (try? resolve(entry.path, directory: true)) != nil else { return nil }
                        return entry.path
                    }
                }
                if let listingError { throw listingError }
            }
            return ([["type": "input_text", "text": String(names.joined(separator: "\n").prefix(Self.limit))]], nil)
        }
        guard name == "read_file" else { throw AppError.message("Unknown local tool.") }
        let url = try resolve(path, directory: false)
        if let image = try Self.imagePart(url) { return ([image], nil) }
        return ([["type": "input_text", "text": try Self.extract(url)]], nil)
    }

    /// The linked folder when there is one, otherwise the app-owned workspace folder.
    private func writeRoot() throws -> URL {
        if let folder {
            let root = URL(fileURLWithPath: folder)
            guard FileManager.default.fileExists(atPath: root.path) else {
                throw AppError.message("The granted folder has moved. Choose it again.")
            }
            return root
        }
        guard let workspace else { throw AppError.message("No working folder is available for saving files.") }
        return workspace
    }

    private func destination(_ path: String, in root: URL) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !path.hasPrefix("/"), !parts.isEmpty, parts.count <= 4,
              parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.hasPrefix(".") && !$0.contains(":") }) else {
            throw AppError.message("Use a relative path without “..”, hidden folders, or a leading “/”.")
        }
        return parts.reduce(root) { $0.appending(path: $1) }
    }

    private static func contains(_ url: URL, in root: URL) -> Bool {
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        let base = root.resolvingSymlinksInPath().standardizedFileURL.path
        return path == base || path.hasPrefix(base == "/" ? "/" : base + "/")
    }

    private func write(_ args: [String: Any]) throws -> WrittenFile {
        guard let path = args["path"] as? String, let content = args["content"] as? String else {
            throw AppError.message("A file path and content are required.")
        }
        guard !content.isEmpty else { throw AppError.message("The file content is empty.") }
        guard content.utf8.count <= Self.writeLimit else {
            throw AppError.message("The file is larger than 1 MB. Save it in smaller parts.")
        }
        let root = try writeRoot()
        let url = try destination(path, in: root)
        let manager = FileManager.default
        var isDirectory: ObjCBool = false
        let exists = manager.fileExists(atPath: url.path, isDirectory: &isDirectory)
        if exists {
            guard !isDirectory.boolValue else { throw AppError.message("“\(url.lastPathComponent)” is a folder.") }
            guard Self.contains(url, in: root) else {
                throw AppError.message("The file path leaves the working folder.")
            }
            guard args["overwrite"] as? Bool == true else {
                throw AppError.message("“\(url.lastPathComponent)” already exists in the working folder. Choose another name or pass overwrite.")
            }
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard Self.contains(url.deletingLastPathComponent(), in: root) else {
            throw AppError.message("The file path leaves the working folder.")
        }
        try Data(content.utf8).write(to: url, options: .atomic)
        try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        return WrittenFile(path: url.path)
    }

    func checkAttachment(_ file: Attachment) throws {
        do { _ = try resolve(file.path, directory: false) }
        catch { throw AppError.message("“\(file.name)” is unavailable. Attach it again.") }
    }

    static func isImage(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "avif", "ico"].contains(ext)
            || UTType(filenameExtension: ext)?.conforms(to: .image) == true
    }

    static func imagePart(_ url: URL) throws -> [String: String]? {
        guard isImage(url) else { return nil }
        guard let image = imageThumbnail(url, maxPixels: 1600),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw AppError.message("Could not read “\(url.lastPathComponent)”. Attach it again.")
        }
        return ["type": "input_image", "image_url": "data:image/png;base64," + data.base64EncodedString()]
    }

    static func imageThumbnail(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
                                                       [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary)
    }

    static func extract(_ url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            guard let pdf = PDFDocument(url: url), !pdf.isLocked else { break }
            var text = ""
            for index in 0..<min(pdf.pageCount, 200) {
                text += (pdf.page(at: index)?.string ?? "") + "\n"
                if text.count >= limit { break }
            }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(text.prefix(limit)) }
            throw AppError.message("“\(url.lastPathComponent)” has no extractable PDF text.")
        case "docx", "xlsx", "pptx":
            return try office(url, kind: ext)
        case "doc", "xls", "ppt":
            return try legacy(url, kind: ext)
        default:
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: limit) ?? Data()
            if !data.contains(0) {
                if let text = String(data: data, encoding: .utf8) { return text }
                if data.count == limit {
                    for count in 1...3 {
                        if let text = String(data: data.dropLast(count), encoding: .utf8) { return text }
                    }
                }
            }
            if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]),
               let text = String(data: data, encoding: .utf16) { return text }
        }
        throw AppError.message("“\(url.lastPathComponent)” is unsupported or unreadable.")
    }

    private static func command(_ executable: String, _ arguments: [String], limit: Int) throws -> Data {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let pid = process.processIdentifier
        let timeout = DispatchWorkItem { kill(pid, SIGKILL) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: timeout)
        defer { timeout.cancel() }
        var result = Data()
        while result.count <= limit {
            guard let chunk = try pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty else { break }
            result.append(chunk)
        }
        if result.count > limit { kill(pid, SIGKILL) }
        process.waitUntilExit()
        guard process.terminationStatus == 0, result.count <= limit else {
            throw AppError.message("The document could not be extracted within the local reader limits.")
        }
        return result
    }

    private static func office(_ url: URL, kind: String) throws -> String {
        let listing = try command("/usr/bin/unzip", ["-Z", "-1", url.path], limit: 500_000)
        let names = String(decoding: listing, as: UTF8.self).split(separator: "\n").map(String.init)
        func nodes(_ name: String, _ xpath: String) throws -> [XMLNode] {
            let data = try command("/usr/bin/unzip", ["-p", url.path, name], limit: 4_000_000)
            let xml = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
            return try xml.nodes(forXPath: xpath)
        }
        func values(_ node: XMLNode, _ name: String) throws -> String {
            try node.nodes(forXPath: ".//*[local-name()='\(name)']").compactMap(\.stringValue).joined()
        }
        let pattern = switch kind {
        case "docx": "^word/document\\.xml$"
        case "xlsx": "^xl/worksheets/sheet[0-9]+\\.xml$"
        default: "^ppt/slides/slide[0-9]+\\.xml$"
        }
        var shared: [String] = []
        if kind == "xlsx", names.contains("xl/sharedStrings.xml") {
            shared = try nodes("xl/sharedStrings.xml", "//*[local-name()='si']").map { try values($0, "t") }
        }
        var output = ""
        for name in names.filter({ $0.range(of: pattern, options: .regularExpression) != nil })
            .sorted(by: { $0.compare($1, options: .numeric) == .orderedAscending }).prefix(100) {
            output += name + "\n"
            let element = kind == "xlsx" ? "row" : "p"
            for node in try nodes(name, "//*[local-name()='\(element)']") {
                if kind == "xlsx" {
                    let cells = node.children?.compactMap { $0 as? XMLElement } ?? []
                    output += try cells.map { cell in
                        let value = try values(cell, "v")
                        let type = cell.attribute(forName: "t")?.stringValue
                        let address = cell.attribute(forName: "r")?.stringValue ?? ""
                        if type == "s", let index = Int(value), shared.indices.contains(index) {
                            return address + "=" + shared[index]
                        }
                        return address + "=" + (type == "inlineStr" ? try values(cell, "t") : value)
                    }.joined(separator: "\t")
                } else {
                    output += try values(node, "t")
                }
                output += "\n"
                if output.count >= limit { return String(output.prefix(limit)) }
            }
        }
        if output.isEmpty { throw AppError.message("No Office content could be extracted.") }
        return output
    }

    private static func legacy(_ url: URL, kind: String) throws -> String {
        let executable = "/Applications/LibreOffice.app/Contents/MacOS/soffice"
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw AppError.message("Convert “\(url.lastPathComponent)” to DOCX, XLSX, or PPTX and attach it again, or install LibreOffice.")
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = ["doc": "docx", "xls": "xlsx", "ppt": "pptx"][kind]!
        _ = try command(executable, ["-env:UserInstallation=" + folder.appending(path: "profile").absoluteString,
            "--headless", "--convert-to", format, "--outdir", folder.path, url.path], limit: 8192)
        return try office(folder.appending(path: url.deletingPathExtension().lastPathComponent + "." + format), kind: format)
    }
}
