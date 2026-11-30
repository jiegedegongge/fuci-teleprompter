//
//  PromptView.swift
//  全屏提词 + 控制条 + 画中画悬浮
//

import SwiftUI
import Combine

struct PromptView: View {
    @EnvironmentObject private var scripts: ScriptStore
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var speech: SpeechManager
    @Environment(\.dismiss) private var dismiss

    private let script: Script
    private let countdown: Countdown
    private let ratio: FloatRatio
    private let fontSize: CGFloat

    @StateObject private var viewModel: PromptViewModel
    @State private var countdownLeft: Int?
    @StateObject private var bag = CancellableBag()
    @ObservedObject private var pip = PiPManager.shared

    init(script: Script, mode: PromptMode, speed: Double, countdown: Countdown, ratio: FloatRatio, fontSize: CGFloat) {
        self.script = script
        self.countdown = countdown
        self.ratio = ratio
        self.fontSize = fontSize
        var s = AppSettings()
        s.mode = mode; s.speed = speed; s.countdown = countdown
        s.ratio = ratio; s.fontSize = fontSize
        _viewModel = StateObject(wrappedValue: PromptViewModel(script: script, settings: s))
    }

    private var appSettings: AppSettings { settings.settings }

    /// 小窗偏好尺寸，按浮窗比例
    private var pipSize: CGSize {
        switch appSettings.ratio {
        case .r16_9: return CGSize(width: 640, height: 360)
        case .r9_16: return CGSize(width: 360, height: 640)
        case .r1_1: return CGSize(width: 480, height: 480)
        }
    }

    var body: some View {
        ZStack {
            PromptTextDisplay(viewModel: viewModel, settings: appSettings, fontSize: fontSize)

            VStack {
                topBar
                Spacer()
                controlBar
            }
            .padding()

            if let left = countdownLeft {
                countdownOverlay(left)
            }
        }
        .statusBar(hidden: true)
        .onTapGesture(count: 2) { viewModel.toggle() }
        .onAppear {
            RemoteCommands.bind(
                playPause: { viewModel.toggle() },
                back: { viewModel.backLines(5) },
                forward: { viewModel.forwardLines(5) }
            )
            speech.requestAuthorization()
            startCountdownIfNeeded()
            bindFollow()
        }
        .onDisappear {
            RemoteCommands.unbind()
            speech.stop()
            PiPManager.shared.stop()
        }
        .onChange(of: viewModel.playing) { playing in
            if appSettings.mode == .follow {
                if playing { speech.start() } else { speech.stop() }
            }
        }
    }

    // MARK: - 顶部栏
    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).foregroundColor(.secondary)
            }
            VStack(alignment: .leading) {
                Text(script.title).font(.headline).foregroundColor(appSettings.scheme.textColor)
                Text(viewModel.playing ? "播放中 · 速度 \(viewModel.speed, specifier: "%.1f")" : "已暂停 · 速度 \(viewModel.speed, specifier: "%.1f")")
                    .font(.caption).foregroundColor(appSettings.scheme.textColor.opacity(0.7))
                if let err = speech.lastError {
                    Text(err).font(.caption2).foregroundColor(.red)
                }
            }
            Spacer()
            Button {
                PiPManager.shared.onDidStart = { dismiss() }
                PiPManager.shared.start(
                    content: PromptTextDisplay(viewModel: viewModel, settings: appSettings, fontSize: fontSize),
                    size: pipSize)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.on.rectangle")
                    Text(pip.running ? "退出悬浮" : "悬浮")
                }
                .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 8)
                .background(.ultraThinMaterial)
                .clipShape(Capsule())
            }
        }
    }

    // MARK: - 控制条
    private var controlBar: some View {
        VStack(spacing: 12) {
            HStack {
                Text("\(Int(viewModel.progress * 100))%").font(.caption).foregroundColor(.secondary)
                Slider(value: $viewModel.progress) { editing in
                    if !editing { viewModel.applyProgress(viewModel.progress) }
                }
                Text("剩余 \(viewModel.remainingSeconds) 秒")
                    .font(.caption).foregroundColor(.secondary)
            }
            HStack(spacing: 20) {
                controlButton("回到开头", icon: "arrow.backward.to.line") { viewModel.restart() }
                controlButton("后退 5 行", icon: "chevron.up") { viewModel.backLines(5) }
                Button {
                    viewModel.toggle()
                } label: {
                    Image(systemName: viewModel.playing ? "pause.fill" : "play.fill")
                        .font(.largeTitle).foregroundColor(.black)
                        .frame(width: 64, height: 64)
                        .background(Color.yellow).clipShape(Circle())
                }
                controlButton("前进 5 行", icon: "chevron.down") { viewModel.forwardLines(5) }
                controlButton("跟读", icon: "mic.fill") { viewModel.mode = .follow }
            }
            HStack {
                Text("匀速 · 速度").font(.caption).foregroundColor(.secondary)
                Spacer()
                Button { viewModel.setSpeed(viewModel.speed - 0.5) } label: { Image(systemName: "minus").padding(8).background(.ultraThinMaterial).clipShape(Circle()) }
                Text("\(viewModel.speed, specifier: "%.1f")").font(.headline).frame(width: 44)
                Button { viewModel.setSpeed(viewModel.speed + 0.5) } label: { Image(systemName: "plus").padding(8).background(.ultraThinMaterial).clipShape(Circle()) }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 20))
    }

    private func controlButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.headline)
                Text(title).font(.caption2)
            }
            .foregroundColor(.primary)
        }
    }

    private func countdownOverlay(_ left: Int) -> some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            Text("\(left)")
                .font(.system(size: 72, weight: .bold))
                .foregroundColor(.white)
                .background(Circle().fill(Color.blue).frame(width: 120, height: 120))
        }
    }

    // MARK: - 倒计时
    private func startCountdownIfNeeded() {
        guard let seconds = countdown.seconds else { viewModel.play(); return }
        countdownLeft = seconds
        Task {
            for s in (1...seconds).reversed() {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                await MainActor.run { countdownLeft = s - 1 }
            }
            await MainActor.run {
                countdownLeft = nil
                viewModel.play()
            }
        }
    }

    private func bindFollow() {
        speech.$recognizedText
            .sink { text in viewModel.followUpdate(recognized: text) }
            .store(in: &bag.set)
    }
}

/// 持有 Combine 订阅，避免在值类型 View 里改 self 的 cancellables
private final class CancellableBag: ObservableObject {
    var set = Set<AnyCancellable>()
}
