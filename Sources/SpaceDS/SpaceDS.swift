import AppKit
import Carbon
import QuartzCore
import SwiftUI
import ServiceManagement

@main
enum SpaceDS {
    @MainActor static func main() {
        let app = NSApplication.shared
        let arguments = CommandLine.arguments
        let screenshot = arguments.dropFirst().first == "--readme-screenshot"
        if screenshot && arguments.count != 3 {
            fputs("Usage: SpaceDS --readme-screenshot OUTPUT.png\n", stderr)
            exit(EXIT_FAILURE)
        }
        let output = screenshot ? URL(fileURLWithPath: arguments[2]) : nil
        let controller = AppController(screenshotOutput: output)
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(controller) {}
    }

}

private final class ChatPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private enum PanelAppearance: String, CaseIterable {
    case system, light, dark

    static let defaultsKey = "panelAppearance"
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var appKitAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

private final class PanelPresentation: ObservableObject {
    @Published var freshOpening: TimeInterval?
    @Published var isVisible = false
    @Published var updateStatus: String?
    @Published var appearance = PanelAppearance(
        rawValue: UserDefaults.standard.string(forKey: PanelAppearance.defaultsKey) ?? ""
    ) ?? .system
}

@MainActor
private final class AppController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store: ChatStore
    private let screenshotOutput: URL?
    private let presentation = PanelPresentation()
    private var panel: ChatPanel!
    private var statusItem: NSStatusItem?
    private var shortcuts: Any?
    private var finderActivation: NSObjectProtocol?
    private var finderHotKey: EventHotKeyRef?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var lastOpened: ContinuousClock.Instant?
    private var modifiers = UInt32(optionKey)
    private let shortcutSummary = ShortcutSummary(UInt32(optionKey))
    private var isHiding = false
    private var animationGeneration = 0
    private var lastWelcome: TimeInterval = 0

    private static let showDuration: TimeInterval = 0.23
    private static let hideDuration: TimeInterval = 0.16
    private static let slideDistance: CGFloat = 5
    private static let modeKeys: [UInt16: PromptMode] = [
        UInt16(kVK_ANSI_1): .style,
        UInt16(kVK_ANSI_2): .translate,
        UInt16(kVK_ANSI_3): .explain,
        UInt16(kVK_ANSI_4): .search,
    ]

    init(screenshotOutput: URL?) {
        self.screenshotOutput = screenshotOutput
        store = ChatStore(preview: screenshotOutput.map { _ in ReadmeScreenshot.chat })
    }

    private var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    private func chooseAppearance(_ choice: PanelAppearance) {
        presentation.appearance = choice
        panel.appearance = choice.appKitAppearance
        UserDefaults.standard.set(choice.rawValue, forKey: PanelAppearance.defaultsKey)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        panel = ChatPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
            styleMask: .borderless,
            backing: .buffered, defer: false
        )
        panel.title = "SpaceDS"
        panel.appearance = presentation.appearance.appKitAppearance
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        let chat = ChatView(store: store, presentation: presentation, shortcut: shortcutSummary,
                            shortcuts: { [weak self] in self?.showShortcuts() },
                            editShortcut: { [weak self] in self?.chooseShortcut() },
                            announceOpened: { [weak self] in self?.announceCleanOpening() },
                            checkForUpdates: { [weak self] in self?.checkForUpdates() },
                            chooseAppearance: { [weak self] in self?.chooseAppearance($0) })
        if let screenshotOutput {
            presentation.isVisible = true
            store.modes[store.draftID] = .style
            ReadmeScreenshot.capture(panel: panel, content: chat, to: screenshotOutput)
            return
        }
        panel.contentView = NSHostingView(rootView: chat)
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
        shortcutSummary.modifiers = modifiers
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
                if self.store.showingShortcuts {
                    self.store.showingShortcuts = false
                } else if self.store.editingKey && self.store.key != nil && !self.store.savingKey {
                    self.store.editingKey = false
                } else {
                    self.hide()
                }
                return nil
            }
            guard !self.store.editingKey, !self.store.showingShortcuts else { return event }
            if flags == .command, !event.isARepeat, let mode = Self.modeKeys[event.keyCode] {
                let selected = self.store.modes[self.store.draftID]
                self.store.modes[self.store.draftID] = selected == mode ? nil : mode
                return nil
            }
            if flags == .option {
                if event.keyCode == UInt16(kVK_LeftArrow) { self.store.move(-1); return nil }
                if event.keyCode == UInt16(kVK_RightArrow) { self.store.move(1); return nil }
                if !event.isARepeat, event.keyCode == UInt16(kVK_UpArrow) {
                    self.store.cycleEffort(1)
                    return nil
                }
                if !event.isARepeat, event.keyCode == UInt16(kVK_DownArrow) {
                    self.store.cycleEffort(-1)
                    return nil
                }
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
        item.button?.image = SpaceDSEmblem.menuIcon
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
        add("Keyboard Shortcuts…", #selector(shortcutsFromMenu))
        menu.addItem(.separator())
        add("Restart SpaceDS", #selector(relaunchFromMenu))
        add("Quit SpaceDS", #selector(quitFromMenu), shortcut: "q")
        item.menu = menu
        statusItem = item
    }

    @objc private func openFromMenu() { show() }

    @objc private func newFromMenu() {
        let wasVisible = panel.isVisible
        store.newChat()
        show(startFreshIfIdle: false)
        if wasVisible { announceCleanOpening() }
    }

    @objc private func openWorkspaceFromMenu() { Workspace.open() }

    @objc private func shortcutsFromMenu() { showShortcuts() }

    @objc private func quitFromMenu() { NSApp.terminate(nil) }

    @objc private func relaunchFromMenu() {
        do {
            try scheduleRelaunch()
            NSApp.terminate(nil)
        } catch { NSApp.presentError(error) }
    }

    private func scheduleRelaunch(after update: AppUpdate.Prepared? = nil) throws {
        // Wait for this instance to release its shortcut before opening the bundle again.
        let launch = Process()
        launch.executableURL = URL(fileURLWithPath: "/bin/sh")
        launch.arguments = [
            "-c",
            """
            while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.1; done
            if /usr/bin/open -n -g "$2"; then
                if [ -n "$3" ]; then /bin/rm -rf -- "$3"; fi
            elif [ -n "$3" ] && /bin/mv "$2" "$3/failed.app"; then
                if /bin/mv "$4" "$2"; then
                    /usr/bin/open -n -g "$2"
                else
                    /bin/mv "$3/failed.app" "$2"
                fi
            fi
            """,
            "SpaceDS-relaunch", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path,
            update?.directory.path ?? "", update?.bundle.path ?? ""
        ]
        try launch.run()
    }

    private func checkForUpdates() {
        guard presentation.updateStatus == nil else { return }
        let bundle = Bundle.main
        guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let identifier = bundle.bundleIdentifier,
              bundle.bundleURL.pathExtension == "app" else {
            showUpdateMessage("SpaceDS Updates", detail: "Open the SpaceDS app bundle to install updates.")
            return
        }
        presentation.updateStatus = "Checking for Updates…"
        Task {
            defer { presentation.updateStatus = nil }
            do {
                guard let update = try await AppUpdate.prepare(for: bundle.bundleURL, version: version,
                                                               identifier: identifier) else {
                    showUpdateMessage("No Update Available",
                                      detail: "No newer stable release is available for SpaceDS \(version).")
                    return
                }
                do {
                    while !store.live.isEmpty || store.savingKey {
                        presentation.updateStatus = "Waiting to Install Update…"
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    guard !store.editingKey || store.keyDraft.isEmpty else {
                        throw AppError.message("Finish editing the API key, then check for updates again.")
                    }
                    try store.saveDraftsForUpdate()
                } catch {
                    update.discard()
                    throw error
                }
                do {
                    try update.install(at: bundle.bundleURL) { try scheduleRelaunch(after: update) }
                } catch {
                    store.removeUpdateDraftFile()
                    throw error
                }
                NSApp.terminate(nil)
            } catch {
                showUpdateMessage("Could Not Update SpaceDS", detail: error.localizedDescription)
            }
        }
    }

    private func showUpdateMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        if panel.isVisible {
            alert.beginSheetModal(for: panel)
        } else {
            NSApp.activate()
            alert.runModal()
        }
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
        let wasVisible = panel.isVisible
        store.newChat()
        show(startFreshIfIdle: false)
        if wasVisible { announceCleanOpening() }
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
        shortcutSummary.modifiers = flags
        UserDefaults.standard.set(Int(flags), forKey: "shortcutModifiers")
        return true
    }

    private func showShortcuts() {
        guard !store.editingKey else { show(); return }
        store.showingShortcuts = true
        show(startFreshIfIdle: false)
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

    /// Plays the welcome sweep whenever the panel presents a clean chat.
    private func announceCleanOpening(force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard !store.editingKey, store.chat?.turns.isEmpty != false,
              store.drafts[store.draftID, default: ""].isEmpty,
              store.attachments.isEmpty else { return }
        guard force || now - lastWelcome > 0.2 else { return }
        lastWelcome = now
        presentation.freshOpening = now
    }

    private func show(startFreshIfIdle: Bool = true) {
        let needsFrame = !panel.isVisible || !panel.isKeyWindow
        let wasHiding = isHiding
        if needsFrame {
            let now = ContinuousClock.now
            if startFreshIfIdle,
               lastOpened.map({ $0.duration(to: now) > .seconds(300) }) ?? !store.restoredUpdateDrafts {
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
        presentation.isVisible = true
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
        if !store.editingKey, store.chat?.turns.isEmpty != false,
           store.drafts[store.draftID, default: ""].isEmpty, store.attachments.isEmpty {
            announceCleanOpening(force: true)
        }
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reopening ? Self.showDuration * 0.66 : Self.showDuration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.25, 1)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    private func hide() {
        guard panel.isVisible, !isHiding else { return }
        store.showingShortcuts = false
        animationGeneration += 1
        presentation.isVisible = false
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

private enum HeaderMenu: Hashable {
    case model
    case effort
    case openCode
    case settings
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

private func shortcutLabel(_ flags: UInt32) -> String {
    var keys: [String] = []
    if flags & UInt32(controlKey) != 0 { keys.append("⌃") }
    if flags & UInt32(optionKey) != 0 { keys.append("⌥") }
    if flags & UInt32(shiftKey) != 0 { keys.append("⇧") }
    keys.append("Space")
    return keys.joined(separator: " ")
}

private struct ModeBounds: PreferenceKey {
    static let defaultValue: [PromptMode: Anchor<CGRect>] = [:]

    static func reduce(value: inout [PromptMode: Anchor<CGRect>],
                       nextValue: () -> [PromptMode: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

private struct AttachmentPreview: View, Equatable {
    let attachment: Attachment
    @Environment(\.displayScale) private var displayScale

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.attachment.path == rhs.attachment.path && lhs.attachment.pasted == rhs.attachment.pasted
    }

    var body: some View {
        if attachment.pasted, let image = attachment.thumbnail(maxPixels: Int(ceil(32 * displayScale))) {
            Image(nsImage: image).resizable().scaledToFit().frame(width: 32, height: 28)
        } else {
            Text(attachment.name).lineLimit(1).frame(maxWidth: 150).help(attachment.path)
        }
    }
}

private struct ChatView: View {
    @ObservedObject var store: ChatStore
    @ObservedObject var presentation: PanelPresentation
    @ObservedObject var shortcut: ShortcutSummary
    let shortcuts: () -> Void
    let editShortcut: () -> Void
    let announceOpened: () -> Void
    let checkForUpdates: () -> Void
    let chooseAppearance: (PanelAppearance) -> Void

    private enum Input: Hashable { case composer, key }

    @FocusState private var focus: Input?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hover = HeaderHover()
    @StateObject private var messageTransfer = MessageTransfer()
    private static let panelSpace = "chatPanel"

    private let accent = Color.accentColor
    private var hairline: Color { Color.primary.opacity(contrast == .increased ? 0.42 : 0.11) }
    private var responding: Bool { store.live[store.draftID] != nil }

    private var currentMode: PromptMode? { store.modes[store.draftID] }

    private var openCodeTitle: String {
        guard let folder = store.chat?.projectDirectory else { return "Open in Default Workspace" }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return name.isEmpty ? "Open in Linked Folder" : "Open in \(name)"
    }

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

    private func menuShown(_ menu: HeaderMenu) -> Binding<Bool> {
        Binding(get: { hover.openMenu == menu }, set: { shown in
            if !shown, hover.openMenu == menu {
                hover.openMenu = nil
                hover.lastClosed = menu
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

    private func dismissMenu(_ action: () -> Void) {
        hover.openMenu = nil
        hover.lastClosed = nil
        action()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if (store.key != nil || store.isPreview) && !store.editingKey {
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
                                    .foregroundStyle(Color(nsColor: .labelColor))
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
                        .popover(isPresented: menuShown(.model), arrowEdge: .bottom) {
                            ModelMenu(models: store.models, selected: store.model.id,
                                      accent: accent) { id in
                                store.selectModel(id)
                                hover.openMenu = nil
                                hover.lastClosed = nil
                            }
                        }
                        .help("Model (\(store.model.displayName))")
                        .accessibilityLabel("Model: \(store.model.displayName)")
                        Rectangle()
                            .fill(hairline)
                            .frame(width: 1, height: 15)
                        Button {
                            open(.effort)
                        } label: {
                            HStack(spacing: 5) {
                                ZStack {
                                    ForEach(store.efforts, id: \.self) { level in
                                        Text(effortName(level)).hidden()
                                    }
                                    Text(effortName(store.effort))
                                }
                                .foregroundStyle(Color(nsColor: .labelColor))
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(Color.secondary.opacity(hover.effort ? 1 : 0.7))
                            }
                            .padding(.vertical, 5)
                            .contentShape(Rectangle())
                            .onHover { hover.effort = $0 }
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: menuShown(.effort), arrowEdge: .bottom) {
                            EffortMenu(efforts: store.efforts, selected: store.effort,
                                       accent: accent) { level in
                                store.selectEffort(level)
                                hover.openMenu = nil
                                hover.lastClosed = nil
                            }
                        }
                        .help("Reasoning Effort")
                        .accessibilityLabel("Reasoning effort: \(effortName(store.effort))")
                    }
                    .font(.system(size: 13.5, weight: .semibold))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover.model)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover.effort)
                    .padding(.horizontal, 12)
                    .frame(height: 38)
                    .glassEffect()
                } else {
                    Label { Text("SpaceDS") } icon: { Image(nsImage: SpaceDSEmblem.menuIcon) }
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.leading, 8)
                }
                Spacer(minLength: 0)
                toolbarActions
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 8)
            if let error = store.storageError {
                Text(error).font(.caption).foregroundStyle(.red).padding(6)
            }
            if store.editingKey {
                Spacer()
                keyEditor
                Spacer()
            } else if store.showingShortcuts {
                ShortcutList(summary: shortcut) {
                    editShortcut()
                } done: {
                    store.showingShortcuts = false
                }
            } else {
                conversation
                VStack(alignment: .leading, spacing: 5) {
                    modePicker
                    attachmentControls
                    composer
                }
                .padding(ComposerGeometry.padding)
                .glassEffect(in: .rect(cornerRadius: ComposerGeometry.outerRadius))
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if let draft = messageTransfer.draft {
                MessageTransferView(draft: draft, destination: messageTransfer.destination,
                                    progress: messageTransfer.progress)
            }
        }
        .coordinateSpace(name: Self.panelSpace)
        .modifier(PanelGlass(responding: responding, freshOpening: presentation.freshOpening,
                             presented: presentation.isVisible))
        .onAppear(perform: focusInput)
        .onChange(of: focus, initial: true) { _, value in store.composerFocused = value == .composer }
        .onChange(of: store.draftID) { _, _ in focusInput() }
        .onChange(of: store.selected) { _, _ in
            if messageTransfer.draft?.id != store.chat?.turns.last?.id { messageTransfer.cancel() }
            DispatchQueue.main.async { announceOpened() }
        }
        .onChange(of: store.editingKey) { _, _ in
            messageTransfer.cancel()
            // The outgoing field relinquishes focus as SwiftUI replaces the editor.
            DispatchQueue.main.async { focusInput() }
        }
        .onChange(of: store.showingShortcuts) { _, shown in
            if shown {
                messageTransfer.cancel()
                focus = nil
            } else {
                focusInput()
            }
        }
        .onChange(of: presentation.isVisible) { _, visible in
            if !visible { messageTransfer.cancel() }
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { messageTransfer.cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            focusInput()
        }
    }

    private var toolbarActions: some View {
        HStack(spacing: 2) {
            if !store.editingKey {
                Button { store.move(-1) } label: { Label("Previous Chat", systemImage: "chevron.left") }
                    .disabled(store.chats.isEmpty || store.selected == store.chats.first?.id)
                    .help("Previous Chat (⌥ ←)")
                Button { store.move(1) } label: { Label("Next Chat", systemImage: "chevron.right") }
                    .disabled(store.selected == nil)
                    .help("Next Chat (⌥ →)")
                Rectangle().fill(hairline).frame(width: 1, height: 15).padding(.horizontal, 3)
                Button { store.newChat(); announceOpened() } label: { Label("New Chat", systemImage: "square.and.pencil") }
                    .help("New Chat (⌘ N)")
                Button { open(.openCode) } label: { Label("Open Chat in OpenCode", systemImage: "terminal") }
                    .popover(isPresented: menuShown(.openCode), arrowEdge: .bottom) {
                        OpenCodeMenu(title: openCodeTitle, accent: accent) {
                            store.openCurrentInOpenCode()
                            hover.openMenu = nil
                            hover.lastClosed = nil
                        } edit: {
                            store.editCurrentApp()
                            hover.openMenu = nil
                            hover.lastClosed = nil
                        }
                    }
                    .help("Open Chat in OpenCode")
            }
            Button { open(.settings) } label: { Label("Settings", systemImage: "ellipsis") }
                .popover(isPresented: menuShown(.settings), arrowEdge: .bottom) {
                    SettingsMenu(loginEnabled: SMAppService.mainApp.status == .enabled,
                                 updateStatus: presentation.updateStatus,
                                 appearance: presentation.appearance, accent: accent) {
                        dismissMenu {
                            store.keyDraft = ""
                            store.keyError = nil
                            store.editingKey = true
                        }
                    } shortcut: {
                        dismissMenu { shortcuts() }
                    } workspace: {
                        dismissMenu { Workspace.open() }
                    } login: {
                        dismissMenu {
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
                    } chooseAppearance: { choice in
                        dismissMenu { chooseAppearance(choice) }
                    } update: {
                        dismissMenu { checkForUpdates() }
                    } quit: {
                        NSApp.terminate(nil)
                    }
                }
                .help("Settings")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(PanelIconButtonStyle())
        .padding(3)
        .glassEffect()
    }

    private var keyEditor: some View {
        VStack(spacing: 22) {
            SpaceDSEmblem(width: 114)
            VStack(alignment: .leading, spacing: 12) {
                Text("DeepSeek API Key").font(.title2.weight(.semibold))
                SecureField("Enter API key", text: $store.keyDraft)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.large)
                    .focused($focus, equals: .key)
                    .onSubmit(saveKey)
                if let error = store.keyError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    if store.key != nil {
                        Button("Cancel") { store.editingKey = false; store.keyDraft = "" }
                            .buttonStyle(.glass)
                            .disabled(store.savingKey)
                    }
                    Spacer()
                    if store.savingKey { ProgressView().controlSize(.small) }
                    Button("Save", action: saveKey)
                        .buttonStyle(.glassProminent)
                        .disabled(store.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.savingKey)
                }
            }
            .padding(20)
            .frame(maxWidth: 350)
            .glassEffect(in: .rect(cornerRadius: 22))
        }
        .padding(.horizontal, 16)
    }

    @ViewBuilder private var conversation: some View {
        let chat = store.chat ?? Chat(id: store.draftID)
        let isEmpty = chat.turns.isEmpty
        ZStack {
            Transcript(chat: chat, live: store.live[chat.id], presented: presentation.isVisible,
                       sentTurn: store.sentTurn,
                       transfer: messageTransfer, transferID: messageTransfer.draft?.id)
                .onGeometryChange(for: CGRect.self) { geometry in
                    geometry.frame(in: .named(Self.panelSpace))
                } action: { messageTransfer.transcriptFrame = $0 }
                .opacity(isEmpty ? 0 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: isEmpty)
                .allowsHitTesting(!isEmpty)
                .accessibilityHidden(isEmpty)
            FreshChatLight(opening: presentation.freshOpening)
            if isEmpty {
                VStack(spacing: 8) {
                    SpaceDSEmblem()
                    Text("SpaceDS")
                        .font(.system(size: 30, weight: .semibold))
                        .tracking(-1)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: isEmpty ? 0.28 : 0.12), value: isEmpty)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        if !isEmpty {
            if let error = store.errors[chat.id] {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).padding(6)
            }
            if let last = chat.turns.last, last.answer == nil, store.live[chat.id] == nil {
                HStack(spacing: 8) {
                    Button("Retry Request", action: store.retry)
                    Button("Edit and Reattach", action: store.editFailedMessage)
                }
                .buttonStyle(.glass)
                .padding(6)
            }
        }
    }

    private var modePicker: some View {
        ViewThatFits(in: .horizontal) {
            modeTrack(expanded: true)
            modeTrack(expanded: false)
            ScrollView(.horizontal) { modeTrack(expanded: false) }
                .scrollIndicators(.hidden)
        }
    }

    private func modeTrack(expanded: Bool) -> some View {
        let selection = currentMode
        return HStack(spacing: 2) {
            ForEach(Array(PromptMode.allCases.enumerated()), id: \.element) { index, mode in
                let selected = selection == mode
                Button {
                    store.modes[store.draftID] = selected ? nil : mode
                    focus = .composer
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.symbol)
                            .symbolRenderingMode(.monochrome)
                            .foregroundStyle(selected ? Color.accentColor : Color(nsColor: .labelColor))
                        Text(mode.rawValue)
                        if expanded {
                            Text("⌘\(index + 1)")
                                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                                .foregroundStyle(Color.primary.opacity(0.61))
                        }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 5)
                    .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(PanelChipStyle(selected: selected))
                .help("\(mode.rawValue) (⌘\(index + 1))")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .anchorPreference(key: ModeBounds.self, value: .bounds) { [mode: $0] }
            }
        }
        .padding(.horizontal, 2)
        .backgroundPreferenceValue(ModeBounds.self) { bounds in
            GeometryReader { geometry in
                if let selection, let anchor = bounds[selection] {
                    let frame = geometry[anchor]
                    ModeSelectionGlass()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                        .transition(.opacity)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.30), value: selection)
    }

    @ViewBuilder private var attachmentControls: some View {
        if let folder = store.chat?.fileFolder {
            HStack {
                Label(URL(fileURLWithPath: folder).lastPathComponent.isEmpty ? folder : URL(fileURLWithPath: folder).lastPathComponent, systemImage: "folder")
                    .lineLimit(1).help(folder)
                Spacer()
                Button("Change", action: store.chooseFileFolder)
                Button("Remove", action: store.unlinkFolder)
            }
            .font(.caption)
            .buttonStyle(.glass)
        }
        if !store.attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(store.attachments) { item in
                        HStack(spacing: 5) {
                            AttachmentPreview(attachment: item).equatable()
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
        HStack(alignment: .center, spacing: 3) {
            Button(action: store.chooseAttachments) { Image(systemName: "paperclip") }
                .buttonStyle(PanelIconButtonStyle())
                .help("Attach Files or Folder")
                .accessibilityLabel("Attach Files or Folder")
            TextField(messageTransfer.draft != nil && messageTransfer.destination == nil ? "" : placeholder,
                      text: Binding(
                get: { store.drafts[store.draftID] ?? "" },
                set: { store.drafts[store.draftID] = $0 }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .lineLimit(1...5)
            .focused($focus, equals: .composer)
            .onKeyPress(keys: [.return]) { press in
                guard press.modifiers.isEmpty else { return .ignored }
                sendMessage()
                return .handled
            }
            .font(.system(size: 15))
            .onGeometryChange(for: CGRect.self) { geometry in
                geometry.frame(in: .named(Self.panelSpace))
            } action: { messageTransfer.fieldFrame = $0 }
            .padding(.vertical, 10)

            Button(action: sendMessage) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold))
            }
            .buttonStyle(PanelSendStyle(enabled: canSend, sentID: store.sentTurn?.id))
            .help("Send (↵)")
            .accessibilityLabel("Send")
            .disabled(!canSend)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background { ComposerSurface(focused: focus == .composer) }
    }

    private var canSend: Bool {
        let draft = store.drafts[store.draftID, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        return !responding && (!draft.isEmpty || !store.attachments.isEmpty)
            && (store.chat?.turns.last.map { $0.answer != nil } ?? true)
    }

    private func sendMessage() {
        let originalID = store.sentTurn?.id
        let text = store.drafts[store.draftID, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
        let origin = messageTransfer.fieldFrame
        store.send()
        if !reduceMotion, let id = store.sentTurn?.id, id != originalID {
            messageTransfer.begin(id: id, text: text, from: origin)
        }
    }

    private func focusInput() {
        focus = store.editingKey ? .key : .composer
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
    }
}

private struct OpenCodeMenu: View {
    let title: String
    let accent: Color
    let open: () -> Void
    let edit: () -> Void

    @ObservedObject private var hover = MenuRowHover()

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("OpenCode")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .padding(.top, 5)
                .padding(.bottom, 3)
            row(title, symbol: "terminal", id: "open", action: open)
            row("Edit SpaceDS", symbol: "hammer", id: "edit", action: edit)
        }
        .padding(6)
        .frame(width: 232)
    }

    private func row(_ title: String, symbol: String, id: String,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(id == hover.id ? accent.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hover.id = id }
            else if hover.id == id { hover.id = nil }
        }
    }
}

private struct SettingsMenu: View {
    let loginEnabled: Bool
    let updateStatus: String?
    let appearance: PanelAppearance
    let accent: Color
    let apiKey: () -> Void
    let shortcut: () -> Void
    let workspace: () -> Void
    let login: () -> Void
    let chooseAppearance: (PanelAppearance) -> Void
    let update: () -> Void
    let quit: () -> Void

    @ObservedObject private var hover = MenuRowHover()

    var body: some View {
        VStack(spacing: 2) {
            row("DeepSeek API Key", symbol: "key", id: "key", action: apiKey)
            row("Keyboard Shortcuts…", symbol: "keyboard", id: "shortcut", action: shortcut)
            row("Open Workspace", symbol: "folder", id: "workspace", action: workspace)
            row(loginEnabled ? "Open at Login" : "Open at Login…", symbol: "arrow.right.to.line", id: "login",
                checked: loginEnabled, action: login)
            separator
            Text("Appearance")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)
            ForEach(PanelAppearance.allCases, id: \.self) { choice in
                row(choice.title, symbol: choice.symbol, id: choice.rawValue, checked: choice == appearance) {
                    chooseAppearance(choice)
                }
            }
            separator
            row(updateStatus ?? "Check for Updates…", symbol: "arrow.trianglehead.clockwise", id: "update", action: update)
                .disabled(updateStatus != nil)
            row("Quit SpaceDS", symbol: "power", id: "quit", action: quit)
        }
        .padding(6)
        .frame(width: 208)
    }

    private var separator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    private func row(_ title: String, symbol: String, id: String, checked: Bool = false,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 16)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if checked {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(accent)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(id == hover.id ? accent.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(checked ? .isSelected : [])
        .onHover { inside in
            if inside { hover.id = id }
            else if hover.id == id { hover.id = nil }
        }
    }
}

private final class ShortcutSummary: ObservableObject {
    @Published var modifiers: UInt32

    init(_ modifiers: UInt32) { self.modifiers = modifiers }
}

private struct ShortcutList: View {
    @ObservedObject var summary: ShortcutSummary
    let change: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Keyboard Shortcuts")
                    .font(.system(size: 15, weight: .semibold))
                Spacer(minLength: 0)
                Button("Done", action: done)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
            .padding(.horizontal, 20)
            .padding(.top, 2)
            .padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    section("Global") {
                        editableRow("Show or hide SpaceDS")
                    }
                    section("Chat") {
                        row("New chat", keys: ["⌘", "N"])
                        row("New chat linked to the Finder folder", keys: ["⇧", "⌥", "Space"])
                        row("Previous chat", keys: ["⌥", "←"])
                        row("Next chat", keys: ["⌥", "→"])
                        row("Hide the panel", keys: ["Esc"])
                    }
                    section("Reasoning") {
                        row("Increase reasoning effort", keys: ["⌥", "↑"])
                        row("Decrease reasoning effort", keys: ["⌥", "↓"])
                    }
                    section("Modes") {
                        row("Style", keys: ["⌘", "1"])
                        row("Translate", keys: ["⌘", "2"])
                        row("Explain", keys: ["⌘", "3"])
                        row("Search", keys: ["⌘", "4"])
                    }
                    section("Composer") {
                        row("Send", keys: ["↵"])
                        row("Insert a line break", keys: ["⇧", "↵"])
                        row("Paste text or attach an image", keys: ["⌘", "V"])
                        row("Generate another answer", keys: ["⌘", "R"])
                    }
                    Text("Only the panel shortcut can be changed.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func section<Content: View>(
        _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.7)
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func row(_ title: String, keys: [String]) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12.5))
            Spacer(minLength: 12)
            KeyCaps(keys: keys)
        }
    }

    private func editableRow(_ title: String) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12.5))
            Spacer(minLength: 12)
            KeyCap(text: shortcutLabel(summary.modifiers))
            Button("Change…", action: change)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

private struct KeyCaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { KeyCap(text: $0) }
        }
    }
}

private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .frame(minWidth: 18)
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
            .background(Color.primary.opacity(0.07),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

extension Bundle {
    static let spaceDSResources = Bundle.main.url(forResource: "SpaceDS_SpaceDS", withExtension: "bundle")
        .flatMap(Bundle.init(url:)) ?? Bundle.module
}
