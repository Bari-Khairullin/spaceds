import AppKit
import Carbon
import QuartzCore
import SwiftUI
import ServiceManagement

@main
enum SpaceDS {
    @MainActor static func main() {
        let app = NSApplication.shared
        let controller = AppController()
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(controller) {}
    }

}

private final class ChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

@MainActor
private final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = ChatStore()
    private var panel: ChatPanel!
    private var statusItem: NSStatusItem?
    private var shortcuts: Any?
    private var finderActivation: NSObjectProtocol?
    private var finderHotKey: EventHotKeyRef?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var lastOpened: ContinuousClock.Instant?
    private var modifiers = UInt32(optionKey)
    private var isHiding = false
    private var animationGeneration = 0

    private static let showDuration: TimeInterval = 0.18
    private static let hideDuration: TimeInterval = 0.14
    private static let slideDistance: CGFloat = 8
    private static let modeKeys: [UInt16: PromptMode] = [
        UInt16(kVK_ANSI_1): .style,
        UInt16(kVK_ANSI_2): .translate,
        UInt16(kVK_ANSI_3): .explain,
        UInt16(kVK_ANSI_4): .search,
    ]

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        panel = ChatPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(type)?.isHidden = true
        }
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: ChatView(store: store, settings: { [weak self] in
            self?.chooseShortcut()
        }))
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, pointer in
            guard let pointer else { return OSStatus(eventNotHandledErr) }
            let controller = Unmanaged<AppController>.fromOpaque(pointer).takeUnretainedValue()
            var id = EventHotKeyID()
            guard GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                    nil, MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            let isFinderShortcut = id.id == 2
            DispatchQueue.main.async {
                if isFinderShortcut { controller.openFinderChat() }
                else { controller.toggle() }
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        let saved = UserDefaults.standard.integer(forKey: "shortcutModifiers")
        if saved != 0 { modifiers = UInt32(saved) }
        let registered = status == noErr && registerShortcut(modifiers)
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidResignActive(_:)),
            name: NSApplication.didResignActiveNotification, object: NSApp
        )
        if status == noErr {
            finderActivation = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateFinderShortcut() }
            }
            updateFinderShortcut()
        }
        shortcuts = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let keyFlags = event.modifierFlags.intersection([.option, .command, .control, .shift])
            if keyFlags == .command, event.charactersIgnoringModifiers == "n", self.panel.isKeyWindow || NSApp.keyWindow == nil {
                self.newFromMenu()
                return nil
            }
            guard self.panel.isKeyWindow else { return event }
            let flags = event.modifierFlags.intersection([.option, .command, .control, .shift])
            if event.keyCode == UInt16(kVK_Escape), flags.isEmpty {
                if self.store.editingKey && self.store.key != nil && !self.store.savingKey {
                    self.store.editingKey = false
                } else {
                    self.hide()
                }
                return nil
            }
            guard !self.store.editingKey else { return event }
            if flags == .command, !event.isARepeat, let mode = Self.modeKeys[event.keyCode] {
                let selected = self.store.modes[self.store.draftID]
                self.store.modes[self.store.draftID] = selected == mode ? nil : mode
                return nil
            }
            if flags == .option {
                if event.keyCode == UInt16(kVK_LeftArrow) { self.store.move(-1); return nil }
                if event.keyCode == UInt16(kVK_RightArrow) { self.store.move(1); return nil }
            }
            if flags == .command, event.keyCode == UInt16(kVK_ANSI_V), self.pasteComposerImage() { return nil }
            if flags == .command, event.charactersIgnoringModifiers == "r" {
                self.store.regenerate()
                return nil
            }
            return event
        }
        if !UserDefaults.standard.bool(forKey: "loginRegistrationAttempted") {
            UserDefaults.standard.set(true, forKey: "loginRegistrationAttempted")
            if SMAppService.mainApp.status == .notRegistered { try? SMAppService.mainApp.register() }
        }
        installStatusMenu()
        if store.editingKey || !registered { show() }
        if !registered { chooseShortcut(conflict: true) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return false
    }

    private func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "SpaceDS")
        item.button?.toolTip = "SpaceDS"
        let menu = NSMenu(title: "SpaceDS")
        func add(_ title: String, _ action: Selector, shortcut: String = "") {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: shortcut)
            item.target = self
        }
        add("Open SpaceDS", #selector(openFromMenu))
        add("New Chat", #selector(newFromMenu))
        menu.addItem(.separator())
        add("Open Workspace", #selector(openWorkspaceFromMenu))
        add("Keyboard Shortcut…", #selector(shortcutFromMenu))
        menu.addItem(.separator())
        add("Restart SpaceDS", #selector(relaunchFromMenu))
        add("Quit SpaceDS", #selector(quitFromMenu), shortcut: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func openFromMenu() { show() }

    @objc private func newFromMenu() {
        store.newChat()
        show(startFreshIfIdle: false)
    }

    @objc private func openWorkspaceFromMenu() { Workspace.open() }

    @objc private func shortcutFromMenu() { chooseShortcut() }

    @objc private func quitFromMenu() { NSApp.terminate(nil) }

    @objc private func relaunchFromMenu() {
        // Wait for this instance to release its shortcut before opening the bundle again.
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/bin/sh")
        launch.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.1; done; exec /usr/bin/open -n -g \"$2\"",
            "SpaceDS-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path
        ]
        do {
            try launch.run()
            NSApp.terminate(nil)
        } catch { NSApp.presentError(error) }
    }

    private func installEditMenu() {
        let menu = NSMenu()
        let chat = NSMenu(title: "Chat")
        let chatItem = menu.addItem(withTitle: "Chat", action: nil, keyEquivalent: "")
        chatItem.submenu = chat
        let newChat = chat.addItem(withTitle: "New Chat", action: #selector(newFromMenu), keyEquivalent: "n")
        newChat.target = self
        let item = menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
        let edit = NSMenu(title: item.title)
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let paste = edit.addItem(withTitle: "Paste", action: #selector(pasteFromMenu(_:)), keyEquivalent: "v")
        paste.target = self
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        item.submenu = edit
        NSApp.mainMenu = menu
    }

    private func pasteComposerImage() -> Bool {
        guard panel.isKeyWindow, !store.editingKey,
              store.composerFocused || panel.firstResponder is NSTextView else { return false }
        return store.pasteImage()
    }

    @objc private func pasteFromMenu(_ sender: Any?) {
        if pasteComposerImage() { return }
        NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
    }

    private func updateFinderShortcut() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
            if let finderHotKey { UnregisterEventHotKey(finderHotKey) }
            finderHotKey = nil
            return
        }
        guard finderHotKey == nil else { return }
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(shiftKey | optionKey),
            EventHotKeyID(signature: 0x53504453, id: 2), GetApplicationEventTarget(), 0, &finderHotKey)
        if status != noErr { store.composerError = "The Finder shortcut (⇧⌥Space) could not be registered." }
    }

    private func openFinderChat() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else { return }
        var error: NSDictionary?
        let script = NSAppleScript(source: """
            tell application "Finder"
                if (count of Finder windows) is 0 then return ""
                return POSIX path of ((target of front Finder window) as alias)
            end tell
            """)
        let path = script?.executeAndReturnError(&error).stringValue
        store.newChat()
        show(startFreshIfIdle: false)
        if error == nil, let path, !path.isEmpty {
            let url = URL(fileURLWithPath: path)
            if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .volumeIsLocalKey]),
               values.isDirectory == true, values.volumeIsLocal == true {
                store.setFileFolder(url)
                return
            }
        }
        store.chooseFileFolder()
    }

    private func registerShortcut(_ flags: UInt32) -> Bool {
        let id = EventHotKeyID(signature: 0x53504453, id: 1)
        var newKey: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(kVK_Space), flags, id, GetApplicationEventTarget(), 0, &newKey) == noErr else {
            return false
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = newKey
        modifiers = flags
        UserDefaults.standard.set(Int(flags), forKey: "shortcutModifiers")
        return true
    }

    private func chooseShortcut(conflict: Bool = false) {
        show()
        let alert = NSAlert()
        alert.messageText = conflict ? "Keyboard Shortcut Unavailable" : "Keyboard Shortcut"
        let choices: [(String, UInt32)] = [
            ("⌥ Space", UInt32(optionKey)),
            ("⌃ ⌥ Space", UInt32(controlKey | optionKey)),
            ("⌃ ⇧ Space", UInt32(controlKey | shiftKey))
        ]
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 190, height: 28))
        picker.addItems(withTitles: choices.map { $0.0 })
        picker.selectItem(at: choices.firstIndex { $0.1 == modifiers } ?? 0)
        alert.accessoryView = picker
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let flags = choices[picker.indexOfSelectedItem].1
        if hotKey != nil && flags == modifiers { return }
        if !registerShortcut(flags) { chooseShortcut(conflict: true) }
    }

    private func toggle() {
        if isHiding || !panel.isVisible || !panel.isKeyWindow { show() }
        else { hide() }
    }

    private func show(startFreshIfIdle: Bool = true) {
        let needsFrame = !panel.isVisible || !panel.isKeyWindow
        let wasHiding = isHiding
        if needsFrame {
            let now = ContinuousClock.now
            if startFreshIfIdle, lastOpened.map({ $0.duration(to: now) > .seconds(300) }) ?? true {
                store.newChat()
            }
            lastOpened = now
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) {
                let area = screen.visibleFrame
                let side = min(520, area.width, max(1, area.height - 32))
                panel.setFrame(NSRect(x: area.midX - side / 2, y: area.minY + 32, width: side, height: side), display: true)
            }
        }
        NSApp.activate()
        animationGeneration += 1
        guard !panel.isVisible || wasHiding else {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        isHiding = false
        guard !reduceMotion else {
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
            return
        }
        let target = panel.frame
        let reopening = panel.isVisible
        if !reopening {
            panel.alphaValue = 0
            panel.setFrame(target.offsetBy(dx: 0, dy: -Self.slideDistance), display: false)
        }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reopening ? Self.showDuration * 0.66 : Self.showDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    private func hide() {
        guard panel.isVisible, !isHiding else { return }
        animationGeneration += 1
        guard !reduceMotion else {
            panel.alphaValue = 1
            panel.orderOut(nil)
            return
        }
        let generation = animationGeneration
        isHiding = true
        let target = panel.frame.offsetBy(dx: 0, dy: -Self.slideDistance)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.hideDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            panel.animator().setFrame(target, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationGeneration == generation else { return }
                self.isHiding = false
                self.panel.alphaValue = 1
                self.panel.orderOut(nil)
            }
        }
    }

    @objc private func appDidResignActive(_ notification: Notification) {
        hide()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        if let shortcuts { NSEvent.removeMonitor(shortcuts) }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let finderActivation { NSWorkspace.shared.notificationCenter.removeObserver(finderActivation) }
        if let finderHotKey { UnregisterEventHotKey(finderHotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

private enum HeaderMenu: Equatable {
    case model
    case effort
}

private final class HeaderHover: ObservableObject {
    @Published var model = false
    @Published var effort = false
    @Published var openMenu: HeaderMenu?
    var lastClosed: HeaderMenu?
    var closedAt: Date?
}

private final class MenuRowHover: ObservableObject {
    @Published var id: String?
}

private func contextDescription(_ tokens: Int) -> String {
    if tokens >= 1_048_576 { return "\(tokens / 1_048_576)M context" }
    if tokens >= 1_000 { return "\(Int((Double(tokens) / 1024).rounded()))K context" }
    return "\(tokens) tokens"
}

private func effortName(_ level: String) -> String {
    switch level {
    case "none": return "Off"
    case "low": return "Low"
    case "high": return "High"
    case "max": return "Max"
    default: return level.capitalized
    }
}

private struct ChatView: View {
    @ObservedObject var store: ChatStore
    let settings: () -> Void

    @FocusState private var focus: Bool
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject private var hover = HeaderHover()

    private var blue: Color {
        colorScheme == .dark ? Color(red: 0.59, green: 0.72, blue: 1) : Color(red: 0.17, green: 0.32, blue: 0.73)
    }

    private var surface: Color {
        colorScheme == .dark ? Color(red: 0.10, green: 0.13, blue: 0.19) : Color(red: 0.95, green: 0.97, blue: 0.99)
    }

    private var hairline: Color { Color.primary.opacity(colorScheme == .dark ? 0.15 : 0.10) }

    private var currentMode: PromptMode? { store.modes[store.draftID] }

    private var placeholder: String {
        switch currentMode {
        case .style: return "Text to rewrite"
        case .translate: return "Text to translate"
        case .explain: return "Text to explain"
        case .search: return "What would you like to find online?"
        case nil: return "Ask a question"
        }
    }

    private static let deepSeekLogo: NSImage? = {
        guard let url = Bundle.spaceDSResources.url(forResource: "DeepSeek", withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        let size = NSSize(width: 17, height: 13)
        return NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            return true
        }
    }()

    private var modelMenuShown: Binding<Bool> {
        Binding(get: { hover.openMenu == .model }, set: { shown in
            if !shown, hover.openMenu == .model {
                hover.openMenu = nil
                hover.lastClosed = .model
                hover.closedAt = .now
            }
        })
    }

    private var effortMenuShown: Binding<Bool> {
        Binding(get: { hover.openMenu == .effort }, set: { shown in
            if !shown, hover.openMenu == .effort {
                hover.openMenu = nil
                hover.lastClosed = .effort
                hover.closedAt = .now
            }
        })
    }

    private func open(_ menu: HeaderMenu) {
        if hover.lastClosed == menu, let closedAt = hover.closedAt,
           Date().timeIntervalSince(closedAt) < 0.25 {
            hover.lastClosed = nil
            return
        }
        hover.openMenu = menu
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                if store.key != nil && !store.editingKey {
                    HStack(spacing: 7) {
                        Button {
                            open(.model)
                        } label: {
                            HStack(spacing: 5) {
                                if let logo = Self.deepSeekLogo {
                                    Image(nsImage: logo)
                                        .accessibilityHidden(true)
                                }
                                Text(store.model.displayName)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(Color.secondary.opacity(hover.model ? 1 : 0.7))
                            }
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .onHover { hover.model = $0 }
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: modelMenuShown, arrowEdge: .top) {
                            ModelMenu(models: store.models, selected: store.model.id,
                                      accent: blue, surface: surface) { id in
                                store.selectModel(id)
                                hover.openMenu = nil
                                hover.lastClosed = nil
                            }
                            .presentationBackground(surface)
                        }
                        .help("Model (\(store.model.displayName))")
                        .accessibilityLabel("Model: \(store.model.displayName)")
                        Rectangle()
                            .fill(hairline)
                            .frame(width: 1, height: 15)
                        Button {
                            open(.effort)
                        } label: {
                            HStack(spacing: 4) {
                                Text(effortName(store.effort))
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(blue)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 7, weight: .semibold))
                                    .foregroundStyle(blue.opacity(hover.effort ? 0.9 : 0.55))
                            }
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .onHover { hover.effort = $0 }
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: effortMenuShown, arrowEdge: .top) {
                            EffortMenu(efforts: store.efforts, selected: store.effort,
                                       accent: blue, surface: surface) { level in
                                store.selectEffort(level)
                                hover.openMenu = nil
                                hover.lastClosed = nil
                            }
                            .presentationBackground(surface)
                        }
                        .help("Reasoning Effort")
                        .accessibilityLabel("Reasoning effort: \(effortName(store.effort))")
                    }
                    .animation(.easeOut(duration: 0.12), value: hover.model)
                    .animation(.easeOut(duration: 0.12), value: hover.effort)
                    .padding(.leading, 50)
                }
                Spacer()
                Button { store.move(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled(store.editingKey || store.chats.isEmpty || store.selected == store.chats.first?.id)
                    .help("Previous Chat (⌥ ←)")
                Button { store.move(1) } label: { Image(systemName: "chevron.right") }
                    .disabled(store.editingKey || store.selected == nil)
                    .help("Next Chat (⌥ →)")
                Button(action: store.newChat) { Image(systemName: "square.and.pencil") }
                    .disabled(store.editingKey)
                    .help("New Chat (⌘ N)")
                Menu {
                    if let chat = store.chat {
                        if let folder = chat.projectDirectory {
                            Button("Open in Linked Folder") {
                                store.openInOpenCode(chat, directory: URL(fileURLWithPath: folder))
                            }
                            Divider()
                        }
                        Button("Open as Project in Workspace") {
                            let directory = Workspace.root.appending(path: "Projects/\(chat.id.uuidString)")
                            store.openInOpenCode(chat, directory: directory, create: true)
                        }
                        Button("Choose and Link Folder…") { store.chooseOpenCodeFolder(chat) }
                    }
                } label: { Image(systemName: "terminal") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(store.editingKey || store.chat == nil)
                    .help("Open Chat in OpenCode")
                    .accessibilityLabel("Open Chat in OpenCode")
                Menu {
                    Button("DeepSeek API Key") {
                        store.keyDraft = ""
                        store.keyError = nil
                        store.editingKey = true
                    }
                    Button("Keyboard Shortcut…", action: settings)
                    Button("Open Workspace", action: Workspace.open)
                    Button(SMAppService.mainApp.status == .enabled ? "✓ Open at Login" : "Open at Login…") {
                        let service = SMAppService.mainApp
                        do {
                            switch service.status {
                            case .enabled: try service.unregister()
                            case .requiresApproval: SMAppService.openSystemSettingsLoginItems()
                            default: try service.register()
                            }
                            if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
                        } catch { NSApp.presentError(error) }
                    }
                    Divider()
                    Button("Quit SpaceDS") { NSApp.terminate(nil) }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("Settings")
            }
            .buttonStyle(.borderless)
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 18)
            .frame(height: 43)
            .overlay(alignment: .bottom) {
                Rectangle().fill(hairline).frame(height: 1)
            }
            .padding(.top, 10)
            if let error = store.storageError {
                Text(error).font(.caption).foregroundStyle(.red).padding(6)
            }
            if store.editingKey {
                Spacer()
                VStack(alignment: .leading, spacing: 12) {
                    Text("DeepSeek API Key").font(.title2.weight(.semibold))
                    SecureField("Enter API key", text: $store.keyDraft)
                        .focused($focus)
                        .onSubmit(saveKey)
                    if let error = store.keyError {
                        Text(error).font(.caption).foregroundStyle(.red)
                    }
                    HStack {
                        if store.key != nil {
                            Button("Cancel") { store.editingKey = false; store.keyDraft = "" }
                                .disabled(store.savingKey)
                        }
                        Spacer()
                        if store.savingKey { ProgressView().controlSize(.small) }
                        Button("Save", action: saveKey)
                            .disabled(store.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.savingKey)
                    }
                }
                .frame(maxWidth: 330)
                Spacer()
            } else {
                if let chat = store.chat {
                    Transcript(chat: chat, live: store.live[chat.id])
                    if let error = store.errors[chat.id] {
                        Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).padding(6)
                    }
                    if let last = chat.turns.last, last.answer == nil, store.live[chat.id] == nil {
                        HStack {
                            Button("Retry Request", action: store.retry)
                            Button("Edit and Reattach", action: store.editFailedMessage)
                        }.padding(6)
                    }
                } else {
                    Spacer()
                    VStack(spacing: 14) {
                        Image(systemName: "sparkle")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(blue)
                            .accessibilityHidden(true)
                        Text("SpaceDS")
                            .font(.system(size: 37, weight: .semibold, design: .monospaced))
                            .tracking(-2)
                    }
                    .frame(maxWidth: .infinity)
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 10) {
                    modePicker
                    attachmentControls
                    composer
                }
                .padding(11)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                .overlay {
                    RoundedRectangle(cornerRadius: 18).strokeBorder(focus ? blue.opacity(0.45) : hairline)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 15)
            }
        }
        .background(surface.opacity(0.94))
        .ignoresSafeArea(.container, edges: .top)
        .tint(blue)
        .onAppear { focus = true }
        .onChange(of: focus, initial: true) { _, focused in store.composerFocused = focused }
        .onChange(of: store.draftID) { _, _ in focus = true }
        .onChange(of: store.editingKey) { _, _ in focus = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focus = true
        }
    }

    private var modePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(PromptMode.allCases.enumerated()), id: \.element) { index, mode in
                    let selected = store.modes[store.draftID] == mode
                    Button {
                        store.modes[store.draftID] = selected ? nil : mode
                        focus = true
                    } label: {
                        HStack(spacing: 5) {
                            Text("⌘\(index + 1)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(selected ? blue.opacity(0.7) : Color.secondary.opacity(0.6))
                            Image(systemName: mode.symbol)
                            Text(mode.rawValue)
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(selected ? blue : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(selected ? blue.opacity(0.15) : Color.primary.opacity(0.045), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("\(mode.rawValue) (⌘\(index + 1))")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
        .frame(height: 27)
    }

    @ViewBuilder private var attachmentControls: some View {
        if let folder = store.chat?.fileFolder {
            HStack {
                Label(URL(fileURLWithPath: folder).lastPathComponent.isEmpty ? folder : URL(fileURLWithPath: folder).lastPathComponent, systemImage: "folder")
                    .lineLimit(1).help(folder)
                Spacer()
                Button("Change", action: store.chooseFileFolder)
                Button("Remove") { store.setFileFolder(nil) }
            }.font(.caption)
        }
        if !store.attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(store.attachments) { item in
                        HStack(spacing: 5) {
                            if item.pasted, let image = NSImage(contentsOfFile: item.path) {
                                Image(nsImage: image).resizable().scaledToFit().frame(width: 32, height: 28)
                            } else {
                                Text(item.name).lineLimit(1).frame(maxWidth: 150).help(item.path)
                            }
                            Button {
                                store.attachmentDrafts[store.draftID]?.removeAll { $0.id == item.id }
                            } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove " + item.name)
                        }.padding(5).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }.font(.caption)
        }
        if let error = store.composerError {
            Text(error).font(.caption).foregroundStyle(.red)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 9) {
            Button(action: store.chooseAttachments) { Image(systemName: "paperclip") }
                .buttonStyle(.plain)
                .padding(.vertical, 7)
                .help("Attach Files")
                .accessibilityLabel("Attach Files")
            TextField(placeholder, text: Binding(
                get: { store.drafts[store.draftID] ?? "" },
                set: { store.drafts[store.draftID] = $0 }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .focused($focus)
            .onKeyPress(keys: [.return]) { press in
                guard press.modifiers.isEmpty else { return .ignored }
                store.send()
                return .handled
            }
            .font(.system(size: 15))
            .padding(.vertical, 7)
            .padding(.leading, 3)
            Button(action: store.send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(red: 0.09, green: 0.14, blue: 0.28) : .white)
                    .frame(width: 32, height: 32)
                    .background(blue, in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Send")
            .disabled(store.live[store.draftID] != nil
                || (store.drafts[store.draftID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.attachments.isEmpty
                || (store.chat?.turns.last.map { $0.answer == nil } ?? false))
        }
    }

    private func saveKey() {
        Task {
            await store.setKey(store.keyDraft)
            if !store.editingKey { store.keyDraft = "" }
        }
    }
}


private struct ModelMenu: View {
    let models: [DeepSeekModel]
    let selected: String
    let accent: Color
    let surface: Color
    let choose: (String) -> Void

    @ObservedObject private var hover = MenuRowHover()

    var body: some View {
        VStack(spacing: 2) {
            ForEach(models) { model in
                Button {
                    choose(model.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                            .frame(width: 12)
                            .opacity(model.id == selected ? 1 : 0)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.displayName)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(detail(model))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(model.id == hover.id ? accent.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hover.id = model.id }
                    else if hover.id == model.id { hover.id = nil }
                }
            }
        }
        .padding(6)
        .frame(width: 292)
        .background(surface)
    }

    private func detail(_ model: DeepSeekModel) -> String {
        var details: [String] = []
        if let window = model.contextWindow { details.append(contextDescription(window)) }
        details.append(model.supportsVision ? "Vision" : "Text only")
        return details.joined(separator: ", ")
    }
}

private struct EffortMenu: View {
    let efforts: [String]
    let selected: String
    let accent: Color
    let surface: Color
    let choose: (String) -> Void

    @ObservedObject private var hover = MenuRowHover()

    var body: some View {
        VStack(spacing: 2) {
            ForEach(efforts, id: \.self) { level in
                Button {
                    choose(level)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(accent)
                            .frame(width: 12)
                            .opacity(level == selected ? 1 : 0)
                        Text(effortName(level))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(level == hover.id ? accent.opacity(0.10) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hover.id = level }
                    else if hover.id == level { hover.id = nil }
                }
            }
        }
        .padding(6)
        .frame(width: 190)
        .background(surface)
    }
}

extension Bundle {
    static let spaceDSResources = Bundle.main.url(forResource: "SpaceDS_SpaceDS", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? Bundle.module
}
