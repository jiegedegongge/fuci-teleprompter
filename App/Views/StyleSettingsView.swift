//
//  StyleSettingsView.swift
//  设置：运行模式 / 速度 / 倒计时 / 浮窗形状 / 字号 / 配色 / 行距 / 对齐 / 镜像 / 参考线
//

import SwiftUI

struct StyleSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    private var s: AppSettings { settings.settings }

    var body: some View {
        NavigationStack {
            Form {
                Section("运行方式") {
                    Picker("模式", selection: $settings.settings.mode) {
                        ForEach(PromptMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)

                    HStack {
                        Text("速度 \(s.speed, specifier: "%.1f")")
                        Slider(value: $settings.settings.speed, in: 1.0...8.0, step: 0.1)
                    }

                    Picker("倒计时", selection: $settings.settings.countdown) {
                        ForEach(Countdown.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)

                    Picker("浮窗形状", selection: $settings.settings.ratio) {
                        ForEach(FloatRatio.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }

                Section("字号") {
                    HStack {
                        Text("A").font(.caption)
                        Slider(value: $settings.settings.fontSize, in: 16...56, step: 1)
                        Text("A").font(.headline)
                    }
                    Text("每行约 \(Int(320 / max(s.fontSize, 10))) 个字")
                        .font(.caption).foregroundColor(.secondary)
                }

                Section("配色") {
                    HStack(spacing: 12) {
                        ForEach(PromptScheme.allCases, id: \.self) { scheme in
                            schemeSwatch(scheme)
                        }
                    }
                }

                Section {
                    Picker("行距", selection: $settings.settings.spacing) {
                        ForEach(LineSpacing.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }

                Section {
                    Picker("对齐", selection: $settings.settings.align) {
                        ForEach(TextAlign.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }

                Section {
                    Picker("镜像", selection: $settings.settings.mirror) {
                        ForEach(Mirror.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }

                Section {
                    Picker("参考线", selection: $settings.settings.guide) {
                        ForEach(GuideStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)

                    HStack {
                        Text("上")
                        Slider(value: $settings.settings.guidePosition, in: 0...1)
                        Text("下")
                    }
                    Text("全屏暂停时也可以直接拖")
                        .font(.caption).foregroundColor(.secondary)
                } header: { Text("参考线位置") }
            }
            .navigationTitle("调整")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func schemeSwatch(_ scheme: PromptScheme) -> some View {
        Button {
            // 显式重建 struct 再写回 @Published，确保配色立即刷新
            var updated = settings.settings
            updated.scheme = scheme
            settings.settings = updated
        } label: {
            VStack(spacing: 6) {
                Text("浮词")
                    .font(.subheadline)
                    .foregroundColor(scheme.textColor)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity)
                    .background(scheme.background)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                Text(scheme.title).font(.caption2).foregroundColor(.secondary)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(s.scheme == scheme ? Color.purple : Color.clear, lineWidth: 2)
            )
        }
    }
}
