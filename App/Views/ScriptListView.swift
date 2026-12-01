//
//  ScriptListView.swift
//  稿件库（对照 CueCard LibraryView 外观：暖米白 / 纯黑背景、plain 列表、
//  置顶 Hero、细分割线、底部胶囊搜索 + 圆形加号）。
//

import SwiftUI

struct ScriptListView: View {
    @EnvironmentObject private var scripts: ScriptStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var speech: SpeechManager
    @Environment(\.colorScheme) private var colorScheme

    @State private var query = ""
    @State private var editorScript: Script?
    @State private var editingNew = false
    @State private var showSettings = false
    @State private var deleteTarget: Script?
    @State private var confirmClear = false

    // MARK: - 过滤

    private var filtered: [Script] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return scripts.sorted }
        return scripts.sorted.filter {
            $0.title.lowercased().contains(q) || $0.preview.lowercased().contains(q)
        }
    }

    private var hero: Script? { filtered.first }
    private var rest: [Script] { Array(filtered.dropFirst()) }

    // MARK: - 主体

    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    emptyState
                        .rowClear(insets: EdgeInsets(top: 32, leading: 20, bottom: 32, trailing: 20))
                } else {
                    if let hero {
                        heroRow(hero)
                            .rowClear(insets: EdgeInsets(top: 6, leading: 20, bottom: 20, trailing: 20))
                    }
                    ForEach(rest) { script in
                        scriptRow(script)
                            .rowClear(insets: EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
                    }
                }

                footer
                    .rowClear(insets: EdgeInsets(top: 10, leading: 4, bottom: 16, trailing: 4))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .background(AppColors.background(for: colorScheme).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            .sheet(item: $editorScript) { script in
                ScriptEditorView(script: script)
                    .environmentObject(scripts)
                    .environmentObject(settings)
            }
            .sheet(isPresented: $editingNew) {
                ScriptEditorView(script: nil)
                    .environmentObject(scripts)
                    .environmentObject(settings)
            }
            .sheet(isPresented: $showSettings) {
                StyleSettingsView()
                    .environmentObject(settings)
                    .environmentObject(speech)
            }
            .alert("删除这篇稿件？", isPresented: .init(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let deleteTarget { scripts.delete(deleteTarget) }
                    deleteTarget = nil
                }
                Button("取消", role: .cancel) { deleteTarget = nil }
            }
            .alert("清空全部稿件？", isPresented: $confirmClear) {
                Button("清空", role: .destructive) {
                    scripts.sorted.forEach { scripts.delete($0) }
                    confirmClear = false
                }
                Button("取消", role: .cancel) { confirmClear = false }
            }
        }
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Text("脚本")
                .font(.headline)
                .foregroundStyle(AppColors.textPrimary(for: colorScheme))
        }

        ToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: 0) {
                Menu {
                    Button(role: .destructive) {
                        confirmClear = true
                    } label: {
                        Label("清空全部稿件", systemImage: "trash")
                    }
                    .disabled(scripts.sorted.isEmpty)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppColors.textPrimary(for: colorScheme))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(AppColors.textPrimary(for: colorScheme))
                        .frame(width: 34, height: 36)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("设置")
            }
        }
    }

    // MARK: - 底部控制：搜索 + 新建

    private var controls: some View {
        HStack(spacing: 10) {
            searchRow
                .glassedEffect(in: Capsule(), interactive: true)
            newButton
        }
        .foregroundStyle(AppColors.textPrimary(for: colorScheme))
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 600)
        .frame(maxWidth: .infinity)
    }

    private var searchRow: some View {
        HStack(spacing: 0) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                .padding(.leading, 14)
                .padding(.trailing, 8)
                .accessibilityHidden(true)
            TextField("搜索", text: $query)
                .submitLabel(.done)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("清除搜索")
            }
        }
        .buttonStyle(.plain)
        .padding(.trailing, 4)
        .frame(minHeight: 48)
    }

    @ViewBuilder
    private var newButton: some View {
        let button = Button { editingNew = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? .black : .white)
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("新建稿件")

        if #available(iOS 26.0, *) {
            button.glassEffect(.regular.tint(AppColors.green(for: colorScheme)).interactive(), in: Circle())
        } else {
            button.background(AppColors.green(for: colorScheme), in: Circle())
        }
    }

    // MARK: - Hero（最近使用）

    private func heroRow(_ script: Script) -> some View {
        let primary = AppColors.textPrimary(for: colorScheme)
        let secondary = AppColors.textSecondary(for: colorScheme)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(meta(script))
                    .font(.caption)
                    .foregroundStyle(secondary)
                Spacer()
                pipButton(script)
            }

            Text(script.title)
                .font(.title2.bold())
                .foregroundStyle(primary)
                .lineLimit(2)

            if !script.preview.isEmpty {
                Text(script.preview)
                    .font(.subheadline)
                    .foregroundStyle(secondary)
                    .lineLimit(3)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Hairline(colorScheme: colorScheme) }
        .contentShape(Rectangle())
        .onTapGesture { editorScript = script }
        .contextMenu { rowMenu(script) }
    }

    // MARK: - 普通行

    private func scriptRow(_ script: Script) -> some View {
        let primary = AppColors.textPrimary(for: colorScheme)
        let secondary = AppColors.textSecondary(for: colorScheme)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(script.title)
                    .font(.headline)
                    .foregroundStyle(primary)
                    .lineLimit(1)
                Spacer()
                Button { launchPiP(script) } label: {
                    Image(systemName: "rectangle.on.rectangle")
                        .imageScale(.medium)
                        .foregroundStyle(AppColors.green(for: colorScheme))
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("悬浮提词")
            }

            if !script.preview.isEmpty {
                Text(script.preview)
                    .font(.subheadline)
                    .foregroundStyle(secondary)
                    .lineLimit(2)
            }

            Text(meta(script))
                .font(.caption)
                .foregroundStyle(secondary)
                .padding(.top, 2)
        }
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Hairline(colorScheme: colorScheme) }
        .contentShape(Rectangle())
        .onTapGesture { editorScript = script }
        .contextMenu { rowMenu(script) }
    }

    // MARK: - 片段

    private func meta(_ script: Script) -> String {
        let seconds = script.estimatedSeconds(wordsPerSecond: settings.settings.speed)
        let time = (script.lastUsedAt ?? script.updatedAt).relativeDescription()
        return ["\(script.characterCount) 字", "约 \(seconds) 秒", time]
            .compactMap { $0.isEmpty ? nil : $0 }
            .joined(separator: " · ")
    }

    private func rowMenu(_ script: Script) -> some View {
        Group {
            Button { editorScript = script } label: {
                Label("编辑", systemImage: "square.and.pencil")
            }
            Button(role: .destructive) { deleteTarget = script } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }

    private var emptyState: some View {
        let secondary = AppColors.textSecondary(for: colorScheme)
        return VStack(spacing: 6) {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("无结果")
                    .font(.headline)
                    .foregroundStyle(AppColors.textPrimary(for: colorScheme))
                Text("没有匹配 “\(query)” 的稿件。")
                    .font(.subheadline)
                    .foregroundStyle(secondary)
            } else {
                Text("暂无稿件")
                    .font(.headline)
                    .foregroundStyle(AppColors.textPrimary(for: colorScheme))
                Text("点下方 + 写一篇口播稿。")
                    .font(.subheadline)
                    .foregroundStyle(secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        Text("稿件仅保存在本机，不会上传。")
            .font(.caption)
            .foregroundStyle(AppColors.textSecondary(for: colorScheme))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }

    // MARK: - 悬浮提词

    private func pipButton(_ script: Script) -> some View {
        Button { launchPiP(script) } label: {
            HStack(spacing: 6) {
                Image(systemName: "rectangle.on.rectangle")
                Text("悬浮提词")
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .foregroundStyle(AppColors.green(for: colorScheme))
            .glassedEffect(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("悬浮提词")
    }

    private func launchPiP(_ script: Script) {
        scripts.markUsed(script.id)
        let size = PiPManager.pipSize(for: settings.settings.ratio)
        PiPManager.shared.start(
            script: script,
            settings: settings.settings,
            fontSize: settings.settings.fontSize,
            speech: speech,
            size: size
        )
    }
}

// MARK: - 细分割线

private struct Hairline: View {
    let colorScheme: ColorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Rectangle()
            .fill(AppColors.textPrimary(for: colorScheme).opacity(colorScheme == .dark ? 0.14 : 0.12))
            .frame(height: 1 / displayScale)
    }
}

private extension View {
    func rowClear(insets: EdgeInsets) -> some View {
        self
            .listRowInsets(insets)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}
