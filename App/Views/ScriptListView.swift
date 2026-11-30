//
//  ScriptListView.swift
//  稿件列表页
//

import SwiftUI

struct ScriptListView: View {
    @EnvironmentObject private var scripts: ScriptStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var speech: SpeechManager

    @State private var editorScript: Script?
    @State private var editingNew = false
    @State private var showSettings = false

    private var sorted: [Script] { scripts.sorted }
    private var recent: Script? { scripts.recent }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let recent {
                        recentCard(recent)
                    }

                    Text("全部稿件 · \(sorted.count)")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .padding(.top, 8)

                    ForEach(sorted) { script in
                        scriptRow(script)
                    }
                }
                .padding()
            }
            .navigationTitle("浮词")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill")
                            .foregroundColor(.purple)
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomBar }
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
            }
        }
    }

    // MARK: - 最近使用卡
    private func recentCard(_ script: Script) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                editorScript = script
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("最近使用")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                    Text(script.title)
                        .font(.headline)
                        .foregroundColor(.white)
                    Text("\(script.characterCount) 字 · 约 \(script.estimatedSeconds(wordsPerSecond: settings.settings.speed)) 秒")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.8))
                }
            }
            Spacer()
            Button {
                launchPiP(script)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.on.rectangle")
                    Text("悬浮提词")
                }
                .font(.subheadline)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.white)
                .foregroundColor(.purple)
                .clipShape(Capsule())
            }
        }
        .padding(16)
        .background(LinearGradient.purpleCard)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    /// 直接起画中画小窗，不经过全屏提词页。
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

    // MARK: - 稿件行
    private func scriptRow(_ script: Script) -> some View {
        Button {
            editorScript = script
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(script.title)
                    .font(.headline)
                    .foregroundColor(.primary)
                Text(script.preview)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    tag("\(script.characterCount) 字")
                    tag("约 \(script.estimatedSeconds(wordsPerSecond: settings.settings.speed)) 秒")
                    Spacer()
                    Text((script.lastUsedAt ?? script.updatedAt).relativeDescription())
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(.tertiarySystemBackground))
            .clipShape(Capsule())
    }

    // MARK: - 底部栏
    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                // 占位：电源/退出
            } label: {
                Image(systemName: "power")
                    .font(.title2)
                    .foregroundColor(.purple)
                    .frame(width: 52, height: 52)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            Button {
                editingNew = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                    Text("新建稿件")
                }
                .font(.headline)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .background(Color.purple)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            }
        }
        .padding()
        .background(.bar)
    }
}

extension LinearGradient {
    static let purpleCard = LinearGradient(
        colors: [Color(red: 0.45, green: 0.38, blue: 0.95), Color(red: 0.30, green: 0.22, blue: 0.78)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
}
