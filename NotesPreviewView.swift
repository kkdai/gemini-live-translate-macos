import SwiftUI
import WebKit

struct NotesPreviewView: NSViewRepresentable {
    var markdown: String
    var baseURL: URL?

    func makeNSView(context: Context) -> WKWebView {
        WKWebView()
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.scheduleRender(markdown: markdown, baseURL: baseURL, webView: webView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    class Coordinator {
        private var pendingWork: DispatchWorkItem?

        func scheduleRender(markdown: String, baseURL: URL?, webView: WKWebView) {
            pendingWork?.cancel()
            let work = DispatchWorkItem { [weak webView] in
                guard let webView = webView else { return }
                let bodyHTML = MarkdownRenderer.renderHTML(markdown)
                let html = """
                <!DOCTYPE html>
                <html><head><meta charset="UTF-8">
                <style>
                body { font-family: -apple-system, "PingFang TC", sans-serif; padding: 12px; line-height: 1.5; color: #1a1a1a; }
                pre { background: #f5f5f5; padding: 10px; border-radius: 6px; overflow-x: auto; }
                code { background: #f0f0f0; padding: 2px 4px; border-radius: 3px; font-family: ui-monospace, monospace; }
                pre code { background: none; padding: 0; }
                img { max-width: 100%; border-radius: 6px; }
                hr { border: none; border-top: 1px solid #ddd; }
                </style></head>
                <body>\(bodyHTML)</body></html>
                """
                webView.loadHTMLString(html, baseURL: baseURL)
            }
            pendingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
    }
}
