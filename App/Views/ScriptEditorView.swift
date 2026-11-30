//
//  ScriptEditorView.swift
//  稿件编辑（对照 CueCard HomeView：全屏编辑、AppColors 背景、标题 + 正文）。
//

import SwiftUI
import UniformTypeIdentifiers

struct ScriptEditorView: View {
    @EnvironmentObject private var scripts: ScriptStore
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.colorScheme) private var colorScheme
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
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TextField("稿件标题", text: $title)
                        .font(.title2.bold())
                        .foregroundStyle(AppColors.textPrimary(for: colorScheme))

                    Text("\(charCount) 字 · 约 \(estimated) 秒")
                        .font(.footnote)
                        .foregroundStyle(AppColors.textSecondary(for: colorScheme))

                    TextEditor(text: $content)
                        .font(.body)
                        .foregroundStyle(AppColors.textPrimary(for: colorScheme))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 320)
                }
                .padding(20)
            }
            .scrollDismissesKeyboard(.immediately)
            .background(AppColors.background(for: colorScheme).ignoresSafeArea())
            .navigationTitle(script == nil ? "新建稿件" : "编辑稿件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 16) {
                        Button("导入") { showImporter = true }
                            .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                        Button("保存") { save() }
                            .fontWeight(.semibold)
                            .foregroundStyle(AppColors.green(for: colorScheme))
                    }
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
            _ = scripts.add(title: finalTitle, content: content)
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
