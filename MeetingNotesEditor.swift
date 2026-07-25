import SwiftUI
import AppKit

struct MeetingNotesEditor: NSViewRepresentable {
    @Binding var text: String
    var onPasteImage: (NSImage) -> String?

    func makeNSView(context: Context) -> NSScrollView {
        let textView = PasteImageTextView()
        textView.delegate = context.coordinator
        textView.onPasteImage = onPasteImage
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.string = text
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? PasteImageTextView else { return }
        textView.onPasteImage = onPasteImage
        // 中文/日文等輸入法組字期間不可覆寫 textView.string，否則會打斷正在輸入的字。
        guard !textView.hasMarkedText() else { return }
        if textView.string != text {
            textView.string = text
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

class PasteImageTextView: NSTextView {
    var onPasteImage: ((NSImage) -> String?)?

    override func paste(_ sender: Any?) {
        let pasteboard = NSPasteboard.general
        if let image = NSImage(pasteboard: pasteboard), let markdownPath = onPasteImage?(image) {
            insertText("![](\(markdownPath))\n", replacementRange: selectedRange())
            return
        }
        super.paste(sender)
    }
}
