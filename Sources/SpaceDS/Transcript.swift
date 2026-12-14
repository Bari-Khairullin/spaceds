import Combine
import SwiftUI
import WebKit

struct Transcript: NSViewRepresentable {
    let chat: Chat
    let live: LiveReply?
    let presented: Bool
    let sentTurn: (id: UUID, time: TimeInterval)?
    let transfer: MessageTransfer
    let transferID: UUID?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "saveScript")
        configuration.userContentController.add(context.coordinator, name: "openFile")
        configuration.userContentController.add(context.coordinator, name: "messageTransfer")
        configuration.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "copyAnswer")
        let view = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.view = view
        context.coordinator.transfer = transfer
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        if let page = Bundle.spaceDSResources.url(forResource: "index", withExtension: "html", subdirectory: "Web") {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let flightID = sentTurn.flatMap { sent -> UUID? in
            guard sent.id == chat.turns.last?.id,
                  ProcessInfo.processInfo.systemUptime - sent.time < 1 else { return nil }
            return sent.id
        }
        context.coordinator.submit(chat: chat, reply: live, presented: presented,
                                   flightID: flightID, transferID: transferID, to: view)
    }

    fileprivate struct VisibleSnapshot: Equatable {
        let id: UUID
        let turns: [VisibleTurn]
        var live: String?
        var flightID: UUID?
        var transferID: UUID?

        /// A tool call can clear the text. Only append when the last acknowledged
        /// WebKit state has an identical UTF-8 prefix, even across composed characters.
        func delta(after previous: Self?) -> String? {
            guard let previous, id == previous.id, turns == previous.turns,
                  flightID == previous.flightID, transferID == previous.transferID,
                  let live, let prefix = previous.live, live.utf8.count > prefix.utf8.count,
                  live.utf8.starts(with: prefix.utf8) else { return nil }
            return String(decoding: live.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        }

        func patch(after previous: Self?) -> Patch {
            var start = 0
            if let previous, id == previous.id {
                // The latest article owns the streaming status and transition animations.
                let limit = min(turns.count - 1, previous.turns.count - (previous.live == nil ? 0 : 1))
                while start < limit, turns[start] == previous.turns[start] { start += 1 }
            }
            return Patch(id: id, start: start, turns: Array(turns[start...]), live: live,
                         flightID: flightID, transferID: transferID)
        }
    }

    fileprivate struct Patch: Encodable {
        let id: UUID
        let start: Int
        let turns: [VisibleTurn]
        let live: String?
        let flightID: UUID?
        let transferID: UUID?
    }

    fileprivate struct VisibleTurn: Encodable, Equatable {
        let id: UUID
        let question: String
        let answer: String?
        let citations: [Citation]
        let files: [VisibleFile]
        let search: Bool
        let attachments: [VisibleAttachment]
    }

    fileprivate struct VisibleFile: Encodable, Equatable {
        let name: String
        let path: String
    }

    fileprivate struct VisibleAttachment: Encodable, Equatable {
        let name: String
        let pasted: Bool
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
        weak var view: WKWebView?
        weak var transfer: MessageTransfer?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping (Any?, String?) -> Void) {
            guard message.name == "copyAnswer", message.frameInfo.isMainFrame,
                  message.frameInfo.request.url?.isFileURL == true,
                  let text = message.body as? String, !text.isEmpty else {
                replyHandler(nil, "Invalid answer")
                return
            }
            let board = NSPasteboard.general
            board.clearContents()
            replyHandler(nil, board.setString(text, forType: .string) ? nil : "Clipboard unavailable")
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
                  let body = message.body as? [String: String] else { return }
            switch message.name {
            case "messageTransfer":
                guard let id = body["id"].flatMap(UUID.init(uuidString:)) else { return }
                if body["cancel"] != nil {
                    if transfer?.draft?.id == id { transfer?.cancel() }
                    return
                }
                guard let x = body["x"].flatMap(Double.init), x.isFinite,
                      let y = body["y"].flatMap(Double.init), y.isFinite else { return }
                landMessage(id: id, question: CGPoint(x: x, y: y))
            case "saveScript":
                guard let source = body["source"], let language = body["language"] else { return }
                Workspace.save(source, language: language, in: view?.window)
            case "openFile":
                guard let path = body["path"], path.hasPrefix("/") else { return }
                let url = URL(fileURLWithPath: path).standardizedFileURL
                guard FileManager.default.fileExists(atPath: url.path) else {
                    NSSound.beep()
                    return
                }
                NSWorkspace.shared.open(url)
            default:
                break
            }
        }
        private var pending: VisibleSnapshot?
        private var turnsRevision: UUID?
        private var subscription: AnyCancellable?
        private var reply: LiveReply?
        private var presented = false
        private var rendered: VisibleSnapshot?
        private var ready = false
        private var scheduled = false
        private var rendering = false

        private func landMessage(id: UUID, question: CGPoint) {
            guard let view else { return }
            let finish: () -> Void = { [weak view] in
                view?.callAsyncJavaScript("finishMessageTransfer(id)", arguments: ["id": id.uuidString],
                                          in: nil, in: .page, completionHandler: nil)
            }
            guard let transfer, let origin = transfer.move(id: id, to: question, cancelLanding: finish) else {
                finish()
                return
            }
            view.callAsyncJavaScript(
                "return await landMessageTransfer(id, x, y, duration, easing, fadeStart, fadeEnd)",
                arguments: ["id": id.uuidString, "x": Double(origin.x), "y": Double(origin.y),
                            "duration": MessageTransfer.duration * 1000, "easing": MessageTransfer.easing,
                            "fadeStart": MessageTransfer.fadeStart, "fadeEnd": MessageTransfer.fadeEnd],
                in: nil, in: .page
            ) { [weak transfer] result in
                guard let transfer, transfer.draft?.id == id else { return }
                if case .success(let value) = result, value as? Bool == true {
                    transfer.landed(id: id)
                } else {
                    transfer.cancel()
                }
            }
        }

        fileprivate func submit(chat: Chat, reply: LiveReply?, presented: Bool,
                                flightID: UUID?, transferID: UUID?, to view: WKWebView) {
            let newTurns = pending?.id != chat.id || turnsRevision != chat.turnsRevision
            guard newTurns || self.reply !== reply || self.presented != presented ||
                pending?.flightID != flightID || pending?.transferID != transferID else { return }
            self.presented = presented
            if newTurns {
                turnsRevision = chat.turnsRevision
                let turns = chat.turns.map { turn in
                    VisibleTurn(id: turn.id, question: turn.question, answer: turn.answer, citations: turn.citations,
                                files: (turn.files ?? []).map { VisibleFile(name: $0.name, path: $0.path) },
                                search: turn.mode == .search,
                                attachments: (turn.attachments ?? []).map {
                                    VisibleAttachment(name: $0.name, pasted: $0.pasted)
                                })
                }
                pending = VisibleSnapshot(id: chat.id, turns: turns, live: nil,
                                          flightID: flightID, transferID: transferID)
            }
            pending?.flightID = flightID
            pending?.transferID = transferID
            self.reply = reply
            subscription = presented ? reply?.changes.sink { [weak self, weak view] in
                if let view { self?.scheduleRender(to: view) }
            } : nil
            scheduleRender(to: view)
        }

        private func scheduleRender(to view: WKWebView) {
            guard ready, presented, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(48)) { [weak self, weak view] in
                guard let self, let view else { return }
                self.scheduled = false
                self.renderPending(to: view)
            }
        }

        private func renderPending(to view: WKWebView) {
            guard ready, presented, !rendering, var snapshot = pending else { return }
            snapshot.live = reply?.text
            guard snapshot != rendered else { return }
            let script: String
            let payload: String
            let delta = snapshot.delta(after: rendered)
            if let delta {
                script = "appendReply(payload)"
                payload = delta
            } else {
                guard let data = try? JSONEncoder().encode(snapshot.patch(after: rendered)) else { return }
                script = "render(JSON.parse(payload))"
                payload = String(decoding: data, as: UTF8.self)
            }
            rendering = true
            view.callAsyncJavaScript(script, arguments: ["payload": payload],
                                     in: nil, in: .page) { [weak self, weak view] result in
                guard let self, let view else { return }
                self.rendering = false
                if case .success = result, self.ready {
                    self.rendered = snapshot
                } else {
                    self.rendered = nil
                    if delta != nil { self.scheduleRender(to: view) }
                }
                // If the throttle expired while WebKit was busy, send the newest state now.
                if !self.scheduled, case .success = result { self.renderPending(to: view) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            rendered = nil
            scheduleRender(to: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            rendered = nil
            webView.reload()
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, url.isFileURL, action.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            if action.navigationType == .linkActivated, let url = action.request.url,
               ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
        }
    }
}
