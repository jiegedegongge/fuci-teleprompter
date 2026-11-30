//
//  PromptSession.swift
//  一次提词运行会话：持有运行时 viewModel、设置快照，绑定语音跟读与线控。
//  由 PiPManager 强引用，画中画小窗存活期间会话一直存在；
//  不再依附全屏页面，避免页面 dismiss 后释放 viewModel 导致小窗渲染崩溃。
//

import Foundation
import Combine
import SwiftUI

@MainActor
final class PromptSession: ObservableObject {

    @Published private(set) var countdownLeft: Int?

    let viewModel: PromptViewModel
    let settings: AppSettings
    let fontSize: CGFloat
    private let scriptText: String

    private weak var speech: SpeechManager?
    private var bag = Set<AnyCancellable>()
    private var countdownTask: Task<Void, Never>?

    init(script: Script, settings: AppSettings, fontSize: CGFloat, speech: SpeechManager?) {
        self.settings = settings
        self.fontSize = fontSize
        self.speech = speech
        self.scriptText = script.plainContent
        viewModel = PromptViewModel(script: script, settings: settings)
    }

    /// 会话启动：绑定线控、请求权限、接跟读、按倒计时开始播放。
    func start() {
        RemoteCommands.bind(
            playPause: { [weak self] in self?.viewModel.toggle() },
            back: { [weak self] in self?.viewModel.backLines(5) },
            forward: { [weak self] in self?.viewModel.forwardLines(5) }
        )
        speech?.requestAuthorization()
        bindFollow()
        startCountdownIfNeeded()
    }

    private func bindFollow() {
        guard let speech else { return }
        speech.onProgress = { [weak self] character in
            self?.viewModel.goToCharacter(character)
        }
        speech.readingCharacter = { [weak self] in
            self?.viewModel.currentCharacter ?? 0
        }

        viewModel.$playing
            .sink { [weak self] playing in
                guard let self, let speech = self.speech else { return }
                if self.settings.mode == .follow {
                    if playing {
                        Task { await speech.start(text: self.scriptText) }
                    } else {
                        speech.stop()
                    }
                }
            }
            .store(in: &bag)
    }

    private func startCountdownIfNeeded() {
        guard let seconds = settings.countdown.seconds else { viewModel.play(); return }
        countdownLeft = seconds
        countdownTask = Task {
            for s in (1...seconds).reversed() {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                await MainActor.run { countdownLeft = s - 1 }
            }
            await MainActor.run {
                countdownLeft = nil
                viewModel.play()
            }
        }
    }

    /// 结束会话：解绑、停识别、暂停滚动。不碰画中画控制器本身。
    func teardown() {
        countdownTask?.cancel()
        countdownTask = nil
        RemoteCommands.unbind()
        speech?.stop()
        viewModel.pause()
        bag.removeAll()
    }
}
