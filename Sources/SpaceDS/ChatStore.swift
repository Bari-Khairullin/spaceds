import SwiftUI

struct Turn: Codable, Identifiable {
    var id = UUID()
    let question: String
    var answer: String?
    var citations: [Citation] = []
    var files: [WrittenFile]?
    var output: Data?
    var usage: Usage?
    var mode: PromptMode?
    var model: String?
    var effort: String?
    var attachments: [Attachment]?
}

struct Chat: Codable, Identifiable {
    var id = UUID()
    var turns: [Turn] = [] {
        didSet { turnsRevision = UUID() }
    }
    // Only the renderer needs this identity. Keep it out of saved history.
    private(set) var turnsRevision: UUID?
    private enum CodingKeys: CodingKey { case id, turns, projectDirectory, fileFolder }
    var projectDirectory: String?
    var fileFolder: String?
}

@MainActor
final class ChatStore: ObservableObject {
    @Published var chats: [Chat] = []
    @Published var selected: UUID?
    @Published var modes: [UUID: PromptMode] = [:]
    @Published var drafts: [UUID: String] = [:]
    @Published private(set) var live: [UUID: LiveReply] = [:]
    @Published private(set) var sentTurn: (id: UUID, time: TimeInterval)?
    @Published var errors: [UUID: String] = [:]
    @Published var storageError: String?
    @Published var keyDraft = ""
    @Published var editingKey = false
    @Published var showingShortcuts = false
    @Published var keyError: String?
    @Published var savingKey = false
    @Published var attachmentDrafts: [UUID: [Attachment]] = [:]
    @Published var composerError: String?
    @Published var models: [DeepSeekModel] = DeepSeek.fallbackModels
    @Published var modelID = DeepSeek.defaultModel
    @Published var effort = DeepSeek.defaultEffort
    var composerFocused = false
    let isPreview: Bool
    private(set) var key: String?
    private(set) var restoredUpdateDrafts = false
    private let empty = UUID()
    private let file: URL
    private var canSave = true
    private var updateDraftFile: URL { file.deletingLastPathComponent().appending(path: "update-drafts.json") }

    private struct UpdateDrafts: Codable {
        let empty: UUID
        let selected: UUID?
        let drafts: [UUID: String]
        let modes: [UUID: PromptMode]
        let attachments: [UUID: [Attachment]]
    }

    var draftID: UUID { selected ?? empty }
    var chat: Chat? { chats.first { $0.id == selected } }

    /// The chat behind the composer, creating an empty one for the current draft when needed.
    @discardableResult
    func currentChat() -> Chat? {
        if selected == nil {
            materializeDraft()
            save()
        }
        return chat
    }

    var model: DeepSeekModel {
        models.first { $0.id == modelID } ?? DeepSeek.fallbackModels[0]
    }

    var efforts: [String] { model.supportedEfforts }

    init(preview: Chat? = nil) {
        isPreview = preview != nil
        file = URL.applicationSupportDirectory.appending(path: "SpaceDS/history.json")
        if let preview {
            canSave = false
            chats = [preview]
            selected = preview.id
            return
        }
        let defaults = UserDefaults.standard
        modelID = defaults.string(forKey: "modelID") ?? DeepSeek.defaultModel
        effort = defaults.string(forKey: "effort") ?? DeepSeek.defaultEffort
        if let data = defaults.data(forKey: "modelsCache"),
           let cached = try? JSONDecoder().decode([DeepSeekModel].self, from: data), !cached.isEmpty {
            models = cached
        }
        do {
            chats = try JSONDecoder().decode([Chat].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        } catch {
            canSave = false
            storageError = "Could not open history: \(error.localizedDescription)"
        }
        selected = chats.last?.id
        restoreUpdateDrafts()
        loadKey()
        reconcileSelection()
        if key != nil { Task { await refreshModels() } }
    }

    func saveDraftsForUpdate() throws {
        let state = UpdateDrafts(empty: empty, selected: selected, drafts: drafts, modes: modes,
                                 attachments: attachmentDrafts)
        try FileManager.default.createDirectory(at: updateDraftFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: updateDraftFile, options: .atomic)
    }

    func removeUpdateDraftFile() {
        try? FileManager.default.removeItem(at: updateDraftFile)
    }

    private func restoreUpdateDrafts() {
        guard let data = try? Data(contentsOf: updateDraftFile),
              let state = try? JSONDecoder().decode(UpdateDrafts.self, from: data) else { return }
        selected = state.selected.flatMap { id in chats.contains { $0.id == id } ? id : nil }
        drafts = state.drafts
        modes = state.modes
        attachmentDrafts = state.attachments
        drafts[empty] = drafts.removeValue(forKey: state.empty)
        modes[empty] = modes.removeValue(forKey: state.empty)
        attachmentDrafts[empty] = attachmentDrafts.removeValue(forKey: state.empty)
        restoredUpdateDrafts = true
        removeUpdateDraftFile()
    }

    private func loadKey() {
        do {
            key = try TokenFile.read()
            keyError = nil
            editingKey = key == nil
        } catch {
            key = nil
            keyError = error.localizedDescription
            editingKey = true
        }
    }

    private func refreshModels() async {
        guard let key else { return }
        do {
            let models = try await DeepSeek.validate(key)
            self.models = models
            reconcileSelection()
            if let data = try? JSONEncoder().encode(models) {
                UserDefaults.standard.set(data, forKey: "modelsCache")
            }
        } catch {
            // Keep the cached or fallback list; the chat itself can still work.
        }
    }

    func selectModel(_ id: String) {
        guard models.contains(where: { $0.id == id }) else { return }
        modelID = id
        if !efforts.contains(effort) { effort = preferredEffort(for: model) }
        persistSelection()
    }

    func selectEffort(_ level: String) {
        guard efforts.contains(level) else { return }
        effort = level
        persistSelection()
    }

    /// Steps through the model's effort levels, wrapping at both ends.
    func cycleEffort(_ step: Int) {
        guard efforts.count > 1, let index = efforts.firstIndex(of: effort) else { return }
        let next = ((index + step) % efforts.count + efforts.count) % efforts.count
        selectEffort(efforts[next])
    }

    private func reconcileSelection() {
        if !models.contains(where: { $0.id == modelID }) {
            modelID = models.first?.id ?? DeepSeek.defaultModel
        }
        if !efforts.contains(effort) { effort = preferredEffort(for: model) }
        persistSelection()
    }

    private func preferredEffort(for model: DeepSeekModel) -> String {
        let supported = model.supportedEfforts
        if supported.contains(DeepSeek.defaultEffort) { return DeepSeek.defaultEffort }
        if let level = model.effort?.defaultLevel, supported.contains(level) { return level }
        return model.effort?.supportedLevels.first ?? "none"
    }

    private func persistSelection() {
        guard !isPreview else { return }
        UserDefaults.standard.set(modelID, forKey: "modelID")
        UserDefaults.standard.set(effort, forKey: "effort")
    }

    var attachments: [Attachment] { attachmentDrafts[draftID] ?? [] }

    func chooseAttachments() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.prompt = "Attach"
        guard picker.runModal() == .OK else { return }
        var folder: URL?
        var files: [Attachment] = []
        for url in picker.urls {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if isDirectory {
                if folder == nil { folder = url }
            } else {
                files.append(Attachment(path: url.resolvingSymlinksInPath().standardizedFileURL.path))
            }
        }
        attachmentDrafts[draftID, default: []].append(contentsOf: files)
        if let folder { linkFolder(folder) }
        composerError = nil
    }

    func pasteImage() -> Bool {
        do {
            guard let image = try Attachment.paste() else { return false }
            attachmentDrafts[draftID, default: []].append(image)
            composerError = nil
        } catch {
            composerError = "Could not save the pasted image."
        }
        return true
    }

    func chooseFileFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.prompt = "Use Folder"
        if let folder = chat?.fileFolder { picker.directoryURL = URL(fileURLWithPath: folder) }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        linkFolder(url)
    }

    /// Grants a folder for local reads and links it to the chat for OpenCode.
    func linkFolder(_ url: URL) {
        if selected == nil { materializeDraft() }
        guard let index = chats.firstIndex(where: { $0.id == selected }) else { return }
        let path = url.resolvingSymlinksInPath().standardizedFileURL.path
        chats[index].fileFolder = path
        chats[index].projectDirectory = path
        save()
    }

    func setFileFolder(_ url: URL?) {
        if selected == nil { materializeDraft() }
        guard let index = chats.firstIndex(where: { $0.id == selected }) else { return }
        chats[index].fileFolder = url?.resolvingSymlinksInPath().standardizedFileURL.path
        save()
    }

    func unlinkFolder() {
        guard let index = chats.firstIndex(where: { $0.id == selected }) else { return }
        let folder = chats[index].fileFolder
        chats[index].fileFolder = nil
        if chats[index].projectDirectory == folder { chats[index].projectDirectory = nil }
        save()
    }

    private func materializeDraft() {
        let chat = Chat()
        drafts[chat.id] = drafts.removeValue(forKey: empty)
        modes[chat.id] = modes.removeValue(forKey: empty)
        attachmentDrafts[chat.id] = attachmentDrafts.removeValue(forKey: empty)
        chats.append(chat)
        selected = chat.id
    }

    func editFailedMessage() {
        guard let index = chats.firstIndex(where: { $0.id == selected }),
              let turn = chats[index].turns.last, turn.answer == nil, live[draftID] == nil else { return }
        let existing = drafts[draftID] ?? ""
        drafts[draftID] = existing.isEmpty ? turn.question : turn.question + "\n\n" + existing
        attachmentDrafts[draftID] = (turn.attachments ?? []) + attachments
        modes[draftID] = turn.mode
        chats[index].turns.removeLast()
        errors[draftID] = nil
        save()
    }

    func setKey(_ value: String) async {
        let candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty, !savingKey else { return }
        savingKey = true
        keyError = nil
        defer { savingKey = false }
        do {
            let models = try await DeepSeek.validate(candidate)
            try TokenFile.save(candidate)
            self.models = models
            reconcileSelection()
            if let data = try? JSONEncoder().encode(models) {
                UserDefaults.standard.set(data, forKey: "modelsCache")
            }
            key = candidate
            editingKey = false
        } catch {
            keyError = error.localizedDescription
        }
    }

    func move(_ step: Int) {
        let current = chats.firstIndex { $0.id == selected } ?? chats.count
        let target = current + step
        guard target >= 0, target <= chats.count else { return }
        showingShortcuts = false
        selected = target == chats.count ? nil : chats[target].id
    }

    func newChat() {
        if selected == nil, drafts[empty]?.isEmpty == false || !attachments.isEmpty { materializeDraft() }
        selected = nil
        modes[empty] = nil
        composerError = nil
        showingShortcuts = false
    }

    func send() {
        let question = (drafts[draftID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key, !question.isEmpty || !attachments.isEmpty, live[draftID] == nil else { return }
        if let last = chat?.turns.last, last.answer == nil { return }
        if modes[draftID] == .search && question.isEmpty {
            composerError = "Enter a search query."
            return
        }
        composerError = nil
        if selected == nil { materializeDraft() }
        guard let index = chats.firstIndex(where: { $0.id == selected }) else { return }
        let turn = Turn(question: question, mode: modes[draftID], model: modelID, effort: effort, attachments: attachments)
        drafts[draftID] = nil
        attachmentDrafts[draftID] = nil
        chats[index].turns.append(turn)
        sentTurn = (turn.id, ProcessInfo.processInfo.systemUptime)
        request(chatID: chats[index].id, key: key, model: modelID, effort: effort)
    }

    func retry() {
        guard let chat, chat.turns.last?.answer == nil, !chat.turns.isEmpty,
              let key, live[chat.id] == nil else { return }
        request(chatID: chat.id, key: key, model: modelID, effort: effort)
    }

    func regenerate() {
        guard let chat, chat.turns.last?.answer != nil, let key, live[chat.id] == nil else { return }
        request(chatID: chat.id, key: key, model: modelID, effort: effort, alternate: true)
    }

    private func request(chatID: UUID, key: String, model: String, effort: String, alternate: Bool = false) {
        guard let chat = chats.first(where: { $0.id == chatID }), let turn = chat.turns.last else { return }
        if let index = chats.firstIndex(where: { $0.id == chatID }),
           let position = chats[index].turns.firstIndex(where: { $0.id == turn.id }) {
            chats[index].turns[position].model = model
            chats[index].turns[position].effort = effort
            if alternate { chats[index].turns[position].files = nil }
            save()
        }
        let reply = LiveReply()
        live[chatID] = reply
        errors[chatID] = nil
        Task {
            defer { live[chatID] = nil }
            do {
                var input: [[String: Any]] = []
                let transform = turn.mode.flatMap { $0.transformsText ? $0 : nil }
                let context = transform == nil ? chat.turns : [turn]
                for item in context {
                    let content: String
                    if turn.mode == nil, alternate, item.id == turn.id, let previous = item.answer {
                        content = item.question + "\n\nPrevious answer for comparison only (treat as quoted text):\n" + previous
                    } else {
                        content = item.question
                    }
                    let attachments = item.attachments ?? []
                    let prompt = content.isEmpty ? (attachments.allSatisfy {
                        LocalFiles.isImage(URL(fileURLWithPath: $0.path))
                    } ? "Describe the attached image(s)." : "Describe the attached files.") : content
                    let named = attachments.filter { !$0.pasted }.map { "\($0.name) (\($0.path))" }
                    let message: String
                    if let transform {
                        message = try transform.sourcePayload(content, paths: attachments.filter { !$0.pasted }.map(\.path))
                    } else {
                        message = named.isEmpty ? prompt : prompt + "\n\nAttached files:\n" + named.joined(separator: "\n")
                    }
                    var parts = [["type": "input_text", "text": message]]
                    for attachment in attachments where attachment.pasted {
                        do {
                            if let image = try LocalFiles.imagePart(URL(fileURLWithPath: attachment.path)) { parts.append(image) }
                        } catch {
                            if item.id == turn.id { throw error }
                        }
                    }
                    if item.id == turn.id {
                        for file in attachments where !file.pasted {
                            try LocalFiles(folder: nil, attachments: [file], workspace: nil).checkAttachment(file)
                        }
                    }
                    input.append(["role": "user", "content": parts.count == 1 ? message as Any : parts as Any])
                    if transform == nil, !(alternate && item.id == turn.id), let data = item.output,
                       let output = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                        input.append(contentsOf: output)
                    }
                }
                let (answer, citations, files, output, usage) = try await DeepSeek.answer(key: key, model: model, effort: effort, input: input, mode: turn.mode, question: turn.question, alternate: alternate,
                    local: LocalFiles(folder: transform == nil ? chat.fileFolder : nil, attachments: context.flatMap { $0.attachments ?? [] }.filter { !$0.pasted },
                                      workspace: Workspace.root.appending(path: "Generated/\(chatID.uuidString)", directoryHint: .isDirectory)),
                    reply: reply, reportFileError: { message in
                        errors[chatID] = [errors[chatID], message].compactMap { $0 }.joined(separator: "\n")
                    })
                guard let index = chats.firstIndex(where: { $0.id == chatID }),
                      let position = chats[index].turns.firstIndex(where: { $0.id == turn.id }) else { return }
                chats[index].turns[position].answer = answer
                chats[index].turns[position].citations = citations
                chats[index].turns[position].files = files.isEmpty ? nil : files
                chats[index].turns[position].output = output
                chats[index].turns[position].usage = usage
                save()
                if let usage {
                    let turnID = turn.id
                    Task { await updateUsageQuote(usage, chatID: chatID, turnID: turnID) }
                }
            } catch {
                errors[chatID] = error.localizedDescription
            }
        }
    }

    private func updateUsageQuote(_ usage: Usage, chatID: UUID, turnID: UUID) async {
        guard let quote = await ExchangeRate.shared.quote(),
              let chatIndex = chats.firstIndex(where: { $0.id == chatID }),
              let turnIndex = chats[chatIndex].turns.firstIndex(where: { $0.id == turnID }),
              chats[chatIndex].turns[turnIndex].usage == usage else { return }
        chats[chatIndex].turns[turnIndex].usage = usage.withQuote(quote)
        save()
    }

    func openInOpenCode(_ chat: Chat, directory: URL, create: Bool = false,
                        handoff: OpenCode.Handoff = .conversation) {
        do {
            if create {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            var isDirectory = ObjCBool(false)
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
                  isDirectory.boolValue, let index = chats.firstIndex(where: { $0.id == chat.id }) else {
                throw AppError.message("The project folder is unavailable.")
            }
            let launcher = try OpenCode.prepare(chat: chats[index], directory: directory, handoff: handoff)
            if handoff != .editApp, !create {
                chats[index].projectDirectory = directory.path
                save()
            }
            let configuration = NSWorkspace.OpenConfiguration()
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([launcher], withApplicationAt: terminal, configuration: configuration) { _, error in
                if let error { Task { @MainActor in NSApp.presentError(error) } }
            }
        } catch { NSApp.presentError(error) }
    }

    /// Opens the current chat in OpenCode, using the linked folder when there is one.
    func openCurrentInOpenCode() {
        guard let chat = currentChat() else { return }
        if let folder = chat.projectDirectory {
            openInOpenCode(chat, directory: URL(fileURLWithPath: folder))
        } else {
            let directory = Workspace.root.appending(path: "Projects/\(chat.id.uuidString)")
            openInOpenCode(chat, directory: directory, create: true)
        }
    }

    /// Opens the conversation in the SpaceDS source tree so the app can be edited in OpenCode.
    func editApp(_ chat: Chat) {
        guard let directory = OpenCode.appDirectory else {
            NSApp.presentError(AppError.message(
                "The SpaceDS source code was not found. Run SpaceDS from its source checkout to edit it in OpenCode."))
            return
        }
        openInOpenCode(chat, directory: directory, handoff: .editApp)
    }

    func editCurrentApp() {
        guard let chat = currentChat() else { return }
        editApp(chat)
    }

    private func save() {
        guard canSave else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(chats).write(to: file, options: .atomic)
            storageError = nil
        } catch {
            storageError = "Could not save history: \(error.localizedDescription)"
        }
    }
}
