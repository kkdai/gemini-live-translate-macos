import Foundation

enum MarkdownRenderer {

    static func renderHTML(_ markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n")
        var html: [String] = []
        var index = 0
        var paragraphBuffer: [String] = []
        var listBuffer: [String] = []
        var listTag: String?

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            html.append("<p>" + paragraphBuffer.joined(separator: "<br>") + "</p>")
            paragraphBuffer = []
        }

        func flushList() {
            guard let tag = listTag, !listBuffer.isEmpty else { return }
            html.append("<\(tag)>" + listBuffer.joined() + "</\(tag)>")
            listBuffer = []
            listTag = nil
        }

        while index < lines.count {
            let rawLine = lines[index]
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("```") {
                flushParagraph()
                flushList()
                index += 1
                var codeLines: [String] = []
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(escapeHTML(lines[index]))
                    index += 1
                }
                html.append("<pre><code>" + codeLines.joined(separator: "\n") + "</code></pre>")
                index += 1
                continue
            }

            if line.isEmpty {
                flushParagraph()
                flushList()
                index += 1
                continue
            }

            if line == "---" {
                flushParagraph()
                flushList()
                html.append("<hr>")
                index += 1
                continue
            }

            if let headerMatch = headerLevel(line) {
                flushParagraph()
                flushList()
                html.append("<h\(headerMatch.level)>" + renderInline(headerMatch.text) + "</h\(headerMatch.level)>")
                index += 1
                continue
            }

            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushParagraph()
                if listTag != "ul" {
                    flushList()
                    listTag = "ul"
                }
                let itemText = String(line.dropFirst(2))
                listBuffer.append("<li>" + renderInline(itemText) + "</li>")
                index += 1
                continue
            }

            if let orderedText = orderedListItem(line) {
                flushParagraph()
                if listTag != "ol" {
                    flushList()
                    listTag = "ol"
                }
                listBuffer.append("<li>" + renderInline(orderedText) + "</li>")
                index += 1
                continue
            }

            flushList()
            paragraphBuffer.append(renderInline(line))
            index += 1
        }

        flushParagraph()
        flushList()

        return html.joined(separator: "\n")
    }

    static func renderFullPage(title: String, sections: [(heading: String, html: String)]) -> String {
        let body = sections.map { section in
            "<section><h2>\(escapeHTML(section.heading))</h2>\n\(section.html)</section>"
        }.joined(separator: "\n")

        return """
        <!DOCTYPE html>
        <html lang="zh-Hant">
        <head>
        <meta charset="UTF-8">
        <title>\(escapeHTML(title))</title>
        <style>
        body { font-family: -apple-system, "PingFang TC", sans-serif; max-width: 860px; margin: 40px auto; padding: 0 20px; line-height: 1.6; color: #1a1a1a; }
        h1 { border-bottom: 2px solid #ddd; padding-bottom: 8px; }
        h2 { margin-top: 40px; color: #333; }
        section { margin-bottom: 32px; }
        pre { background: #f5f5f5; padding: 12px; border-radius: 6px; overflow-x: auto; }
        code { background: #f0f0f0; padding: 2px 4px; border-radius: 3px; font-family: ui-monospace, monospace; }
        pre code { background: none; padding: 0; }
        img { max-width: 100%; border-radius: 6px; }
        hr { border: none; border-top: 1px solid #ddd; margin: 24px 0; }
        </style>
        </head>
        <body>
        <h1>\(escapeHTML(title))</h1>
        \(body)
        </body>
        </html>
        """
    }

    private static func headerLevel(_ line: String) -> (level: Int, text: String)? {
        for level in stride(from: 3, through: 1, by: -1) {
            let prefix = String(repeating: "#", count: level) + " "
            if line.hasPrefix(prefix) {
                return (level, String(line.dropFirst(prefix.count)))
            }
        }
        return nil
    }

    private static func orderedListItem(_ line: String) -> String? {
        guard let dotRange = line.range(of: ". ") else { return nil }
        let prefix = line[line.startIndex..<dotRange.lowerBound]
        guard !prefix.isEmpty, prefix.allSatisfy({ $0.isNumber }) else { return nil }
        return String(line[dotRange.upperBound...])
    }

    private static func renderInline(_ text: String) -> String {
        var placeholders: [String: String] = [:]
        var counter = 0

        func makePlaceholder(_ html: String) -> String {
            let token = "\u{E000}\(counter)\u{E001}"
            counter += 1
            placeholders[token] = html
            return token
        }

        var result = escapeHTML(text)

        result = replacePattern(in: result, pattern: #"`([^`]+)`"#) { groups in
            makePlaceholder("<code>\(groups[1])</code>")
        }
        result = replacePattern(in: result, pattern: #"!\[([^\]]*)\]\(([^)]+)\)"#) { groups in
            makePlaceholder("<img src=\"\(groups[2])\" alt=\"\(groups[1])\">")
        }
        result = replacePattern(in: result, pattern: #"\[([^\]]*)\]\(([^)]+)\)"#) { groups in
            makePlaceholder("<a href=\"\(groups[2])\">\(groups[1])</a>")
        }
        result = replacePattern(in: result, pattern: #"\*\*([^*]+)\*\*"#) { groups in
            "<strong>\(groups[1])</strong>"
        }
        result = replacePattern(in: result, pattern: #"\*([^*]+)\*"#) { groups in
            "<em>\(groups[1])</em>"
        }

        for (token, html) in placeholders {
            result = result.replacingOccurrences(of: token, with: html)
        }

        return result
    }

    private static func replacePattern(in text: String, pattern: String, transform: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let nsText = text as NSString
        var result = ""
        var lastIndex = 0
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        for match in matches {
            guard match.range.location >= lastIndex else { continue }
            result += nsText.substring(with: NSRange(location: lastIndex, length: match.range.location - lastIndex))
            var groups: [String] = []
            for i in 0..<match.numberOfRanges {
                groups.append(match.range(at: i).location == NSNotFound ? "" : nsText.substring(with: match.range(at: i)))
            }
            result += transform(groups)
            lastIndex = match.range.location + match.range.length
        }
        result += nsText.substring(from: lastIndex)
        return result
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
