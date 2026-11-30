//
//  ScriptEditorView.swift
//  稿件编辑 / 导入 txt、md
//

import SwiftUI
import UniformTypeIdentifiers

struct ScriptEditorView: View {
    @EnvironmentObject private var scripts: ScriptStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    let script: Script?

    @State private var title: String
    @State private var content: String
    @State private var showImporter = false

    init(script: Script?) {
        self.script = script
        _title = State(initialValue: script?.title ?? "")
        _content = State(initialValue: script?.content ?? "")
    }

    private var charCount: Int {
        content.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
    }
    private var estimated: Int {
        Int(ceil(Double(max(charCount, 1)) / settings.settings.speed))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("稿件标题", text: $title)
                }
                Section {
                    TextEditor(text: $content)
                        .frame(minHeight: 260)
                } header: {
                    HStack {
                        Text("正文")
                        Spacer()
                        Text("\(charCount) 字 · 约 \(estimated) 秒")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(script == nil ? "新建稿件" : "编辑稿件")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("导入") { showImporter = true }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") { save() }
                        .fontWeight(.semibold)
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.plainText, .text],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
        }
    }

    private func save() {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmedTitle.isEmpty ? "未命名稿件" : trimmedTitle
        if let script {
            var copy = script
            copy.title = finalTitle
            copy.content = content
            scripts.update(copy)
        } else {
            scripts.add(title: finalTitle, content: content)
        }
        dismiss()
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard let urls = try? result.get(), let url = urls.first else { return }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        content = Script.stripMarkdown(text)
        if title.isEmpty {
            title = url.deletingPathExtension().lastPathComponent
        }
    }
}
