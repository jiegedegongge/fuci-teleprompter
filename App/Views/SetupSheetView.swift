//
//  SetupSheetView.swift
//  开拍面板：模式 / 速度 / 倒计时 / 浮窗比例 / 字号
//

import SwiftUI

struct SetupSheetView: View {
    @EnvironmentObject private var scripts: ScriptStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var speech: SpeechManager
    @Environment(\.dismiss) private var dismiss

    let script: Script

    @State private var mode: PromptMode
    @State private var speed: Double
    @State private var countdown: Countdown
    @State private var ratio: FloatRatio
    @State private var fontSize: CGFloat
    @State private var showPrompt = false

    init(script: Script) {
        self.script = script
        let s = AppSettings()
        _mode = State(initialValue: s.mode)
        _speed = State(initialValue: s.speed)
        _countdown = State(initialValue: s.countdown)
        _ratio = State(initialValue: s.ratio)
        _fontSize = State(initialValue: s.fontSize)
    }

    private var estimated: Int { script.estimatedSeconds(wordsPerSecond: speed) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header

                    modePicker

                    speedCard

                    countdownCard

                    ratioCard

                    fontSizeCard
                }
                .padding()
                // 底部为固定开始按钮留出高度，避免最后一张卡片被压住
                .padding(.bottom, 24)
            }
            // 开始悬浮按钮固定在面板底部，不随内容滚走
            .safeAreaInset(edge: .bottom) {
                startButton
                    .padding()
                    .background(.bar)
            }
            .navigationTitle("悬浮提词")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .fullScreenCover(isPresented: $showPrompt) {
                PromptView(
                    script: script,
                    mode: mode,
                    speed: speed,
                    countdown: countdown,
                    ratio: ratio,
                    fontSize: fontSize
                )
                .environmentObject(scripts)
                .environmentObject(settings)
                .environmentObject(speech)
            }
        }
        // sheet 强制全高：半屏自适应会压扁 ScrollView，导致底部按钮看不见
        .presentationDetents([.large])
        .onAppear {
            let s = settings.settings
            mode = s.mode; speed = s.speed; countdown = s.countdown
            ratio = s.ratio; fontSize = s.fontSize
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(script.title).font(.title2.bold())
            Text("\(script.characterCount) 字 · 约 \(estimated) 秒读完")
                .font(.subheadline).foregroundColor(.secondary)
            Text(script.preview).font(.subheadline).foregroundColor(.secondary).lineLimit(3)
        }
    }

    private var modePicker: some View {
        HStack(spacing: 12) {
            modeCard(.follow, icon: "mic.fill", tag: "推荐")
            modeCard(.auto, icon: "clock.arrow.circlepath", tag: nil)
        }
    }

    private func modeCard(_ m: PromptMode, icon: String, tag: String?) -> some View {
        Button {
            mode = m
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon).font(.title2)
                    Spacer()
                    if let tag { Text(tag).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2).background(Color.yellow).clipShape(Capsule()) }
                }
                Text(m.title).font(.headline)
                Text(m == .follow ? "你读到哪，它滚到哪" : "按固定速度往下走")
                    .font(.caption).foregroundColor(.secondary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(mode == m ? Color.purple.opacity(0.12) : Color(.secondarySystemBackground))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(mode == m ? Color.purple : Color.clear, lineWidth: 2))
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private var speedCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("速度 \(speed, specifier: "%.1f")").font(.headline); Spacer(); Text("约 \(estimated) 秒读完").font(.caption).foregroundColor(.secondary) }
            HStack {
                Text("慢").font(.caption)
                Slider(value: $speed, in: 1.0...8.0, step: 0.1)
                Text("快").font(.caption)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var countdownCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("切到相机后").font(.headline)
            Text("倒计时结束自动开始").font(.caption).foregroundColor(.secondary)
            HStack {
                ForEach(Countdown.allCases, id: \.self) { c in
                    chip(c.title, selected: countdown == c) { countdown = c }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var ratioCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("浮窗形状").font(.headline)
            HStack {
                ForEach(FloatRatio.allCases, id: \.self) { r in
                    chip(r.title, selected: ratio == r) { ratio = r }
                }
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var fontSizeCard: some View {
        HStack {
            Text("字号").font(.headline)
            Spacer()
            Button { fontSize = max(16, fontSize - 2) } label: { Image(systemName: "minus").padding(8).background(Color(.tertiarySystemBackground)).clipShape(Circle()) }
            Text("每行约 \(Int(320 / max(fontSize, 10))) 字").font(.caption).foregroundColor(.secondary)
            Button { fontSize = min(64, fontSize + 2) } label: { Image(systemName: "plus").padding(8).background(Color(.tertiarySystemBackground)).clipShape(Circle()) }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var startButton: some View {
        Button {
            settings.settings.mode = mode
            settings.settings.speed = speed
            settings.settings.countdown = countdown
            settings.settings.ratio = ratio
            settings.settings.fontSize = fontSize
            scripts.markUsed(script.id)
            showPrompt = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.on.rectangle.angled")
                Text("开始悬浮")
            }
            .font(.headline).foregroundColor(.white)
            .frame(maxWidth: .infinity).frame(height: 52)
            .background(Color.purple)
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(selected ? Color.purple.opacity(0.15) : Color(.tertiarySystemBackground))
                .foregroundColor(selected ? .purple : .primary)
                .clipShape(Capsule())
        }
    }
}
