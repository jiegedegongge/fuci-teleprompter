//
//  StyleSettingsView.swift
//  设置页（对照 CueCard SettingsView：List 分组、行内标题+副标题、AppColors 背景）。
//

import SwiftUI

struct StyleSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var speech: SpeechManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private var s: AppSettings { settings.settings }
    private var speedText: String { String(format: "%.1f", s.speed) }

    var body: some View {
        NavigationStack {
            List {
                Section("运行方式") {
                    labeled("模式", detail: "语音跟读或匀速滚动。") {
                        Picker("", selection: $settings.settings.mode) {
                            ForEach(PromptMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }

                    labeled("速度 \(speedText)", detail: "匀速滚动时每秒字数。") {
                        Slider(value: $settings.settings.speed, in: 1.0...8.0, step: 0.1)
                    }

                    labeled("倒计时", detail: "悬浮前提词前的准备秒数。") {
                        Picker("", selection: $settings.settings.countdown) {
                            ForEach(Countdown.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }

                    labeled("浮窗形状", detail: "画中画小窗的宽高比。") {
                        Picker("", selection: $settings.settings.ratio) {
                            ForEach(FloatRatio.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("字号") {
                    labeled("字号", detail: "小窗内文字大小。") {
                        HStack {
                            Text("A").font(.caption)
                            Slider(value: $settings.settings.fontSize, in: 16...56, step: 1)
                            Text("A").font(.headline)
                        }
                    }
                    Text("每行约 \(Int(320 / max(s.fontSize, 10))) 个字")
                        .font(.footnote)
                        .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                }

                Section("配色") {
                    HStack(spacing: 12) {
                        ForEach(PromptScheme.allCases, id: \.self) { scheme in
                            schemeSwatch(scheme)
                        }
                    }
                }

                Section("排版") {
                    labeled("行距", detail: "行与行之间的松紧。") {
                        Picker("", selection: $settings.settings.spacing) {
                            ForEach(LineSpacing.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    labeled("对齐", detail: "文字在小窗内的对齐方式。") {
                        Picker("", selection: $settings.settings.align) {
                            ForEach(TextAlign.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    labeled("镜像", detail: "提词器玻璃反射时翻转文字。") {
                        Picker("", selection: $settings.settings.mirror) {
                            ForEach(Mirror.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("参考线") {
                    labeled("样式", detail: "标记当前要读的那一行。") {
                        Picker("", selection: $settings.settings.guide) {
                            ForEach(GuideStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    labeled("位置", detail: "参考线在小窗里的上下位置。") {
                        HStack {
                            Text("上")
                            Slider(value: $settings.settings.guidePosition, in: 0...1)
                            Text("下")
                        }
                    }
                }

                Section("语音识别（跟读模式）") {
                    labeled("允许云端兜底", detail: "本机语言包没装时也能听；仅传音频给系统识别，不保存。") {
                        Toggle("", isOn: Binding(
                            get: { !speech.forceOnDeviceRecognition },
                            set: { speech.forceOnDeviceRecognition = !$0 }
                        )).labelsHidden()
                    }
                    if #available(iOS 26.0, *) {
                        labeled("试用新引擎", detail: "默认关闭。新引擎收不到声音会自动切回本机识别。") {
                            Toggle("", isOn: $speech.preferNewEngine).labelsHidden()
                        }
                    }
                    Button("重新请求语音与麦克风权限") { speech.requestAuthorization() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("权限：语音 \(speech.authorization == .authorized ? "已允许" : "未允许") · 麦克风 \(speech.micAuthorized ? "已允许" : "未允许")")
                        Text("状态：\(speech.statusText) · 引擎：\(speech.engineLabel)")
                        Text("识别回调 \(speech.heardCallbackCount) 次")
                        if !speech.lastHeardText.isEmpty {
                            Text("最近听到：\(speech.lastHeardText)").lineLimit(2)
                        }
                        if let err = speech.lastError {
                            Text("错误：\(err)").foregroundColor(.red)
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("浮词 \(BuildInfo.shortVersion) (Build \(BuildInfo.build)) · \(BuildInfo.commit)")
                            .font(.subheadline)
                            .foregroundStyle(AppColors.textPrimary(for: colorScheme))
                        Text("构建时间 \(BuildInfo.buildDate)")
                            .font(.footnote)
                            .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                        Text("识别引擎 \(speech.engineLabel)")
                            .font(.footnote)
                            .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                    }
                    .padding(.vertical, 4)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(AppColors.background(for: colorScheme).ignoresSafeArea())
            .navigationTitle("调整")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(AppColors.green(for: colorScheme))
                }
            }
        }
    }

    private func labeled<Content: View>(_ title: String, detail: String,
                                        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            Text(detail)
                .font(.footnote)
                .foregroundStyle(AppColors.textSecondary(for: colorScheme))
                .lineLimit(1)
            content()
        }
        .padding(.vertical, 4)
    }

    private func schemeSwatch(_ scheme: PromptScheme) -> some View {
        Button {
            settings.settings.scheme = scheme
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
                    .stroke(s.scheme == scheme ? AppColors.green(for: colorScheme) : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
    }
}
