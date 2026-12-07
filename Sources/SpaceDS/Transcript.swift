import SwiftUI
import WebKit

struct Transcript: NSViewRepresentable {
    let chat: Chat
    let live: String?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(context.coordinator, name: "saveScript")
        let view = WKWebView(frame: .zero, configuration: configuration)
        context.coordinator.view = view
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        if let page = Bundle.spaceDSResources.url(forResource: "index", withExtension: "html", subdirectory: "Web") {
            view.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        }
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        let snapshot = Snapshot(id: chat.id, turns: chat.turns, live: live)
        guard let data = try? JSONEncoder().encode(snapshot),
              let payload = String(data: data, encoding: .utf8) else { return }
        context.coordinator.submit(payload, to: view)
    }

    private struct Snapshot: Encodable {
        let id: UUID
        let turns: [Turn]
        let live: String?

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(turns.map { turn in
                VisibleTurn(question: turn.question, answer: turn.answer, citations: turn.citations,
                            search: turn.mode == .search,
                            attachments: (turn.attachments ?? []).map {
                                VisibleAttachment(name: $0.name, pasted: $0.pasted)
                            })
            }, forKey: .turns)
            try values.encode(live, forKey: .live)
        }

        private enum CodingKeys: String, CodingKey { case id, turns, live }

        private struct VisibleTurn: Encodable {
            let question: String
            let answer: String?
            let citations: [Citation]
            let search: Bool
            let attachments: [VisibleAttachment]
        }

        private struct VisibleAttachment: Encodable {
            let name: String
            let pasted: Bool
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var view: WKWebView?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
                  let body = message.body as? [String: String], let source = body["source"],
                  let language = body["language"] else { return }
            Workspace.save(source, language: language, in: view?.window)
        }
        private var pending: String?
        private var rendered: String?
        private var ready = false
        private var scheduled = false

        func submit(_ payload: String, to view: WKWebView) {
            pending = payload
            guard ready, !scheduled else { return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(65)) { [weak self, weak view] in
                guard let self, let view else { return }
                self.scheduled = false
                guard let pending = self.pending, pending != self.rendered else { return }
                self.rendered = pending
                view.callAsyncJavaScript(
                    "render(JSON.parse(payload))", arguments: ["payload": pending],
                    in: nil, in: .page, completionHandler: nil
                )
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ready = true
            rendered = nil
            if let pending { submit(pending, to: webView) }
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
