import SwiftUI
import AppKit

struct MeetingMinutesView: View {
    let minutes: MeetingMinutes
    let savedFileURL: URL?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("會議記錄")
                .font(.title2)
                .bold()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("摘要").font(.headline)
                        Text(minutes.summary)
                    }

                    if !minutes.keyPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("討論重點").font(.headline)
                            ForEach(minutes.keyPoints, id: \.self) { point in
                                Text("• \(point)")
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("待辦事項").font(.headline)
                        if minutes.actionItems.isEmpty {
                            Text("（無明確待辦事項）").foregroundStyle(.secondary)
                        } else {
                            ForEach(Array(minutes.actionItems.enumerated()), id: \.offset) { _, item in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("• \(item.task)")
                                    if let owner = item.owner {
                                        Text("   負責人：\(owner)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    if let deadline = item.deadline {
                                        Text("   期限：\(deadline)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            HStack {
                if let url = savedFileURL {
                    Button("在 Finder 顯示") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                Spacer()
                Button("關閉") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 420, minHeight: 380)
    }
}
