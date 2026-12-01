//
//  PromptSession.swift
//  一次提词运行会话：持有运行时 viewModel、设置快照，绑定语音跟读与线控。
//  由 PiPManager 强引用，画中画小窗存活期间会话一直存在；
//  不再依附全屏页面，避免页面 dismiss 后释放 viewModel 导致小窗渲染崩溃。
//
//  语音跟随的接线原则：
//   - onProgress 回传的是「朗读字符流」下标，与逐字变灰索引同坐标系；
//   - 手动跳行/拖进度条才同步一次对齐游标（seekEpoch），
//     绝不在每次识别回调里同步（历史 bug：游标被反复拽回，跟踪永远不动）。
//

import Foundation
import Combine
import SwiftUI

@MainActor
final class PromptSession: ObservableObject {

    @Published private(set) var countdownLeft: Int?
    /// 悬浮窗顶部显示语音识别实时状态：让用户一眼看出「在听」还是「没进音频」。
    @Published private(set) var speechStatusLine: String?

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
        // 只在「启动」时读取一次，用来从当前阅读行接续
        speech.readingCharacter = { [weak self] in
            self?.viewModel.currentCharacter ?? 0
        }
        // 手动拖进度 / 跳行 / 回到开头：一次性把对齐游标挪到新位置
        viewModel.$seekEpoch
            .sink { [weak self] _ in
                guard let self, let speech = self.speech else { return }
                speech.seek(to: self.viewModel.currentCharacter)
            }
            .store(in: &bag)

        // 识别状态可视：任一状态字段变化都刷新顶部提示。
        speech.$status.sink { [weak self] _ in self?.refreshSpeechStatus() }.store(in: &bag)
        speech.$lastError.sink { [weak self] _ in self?.refreshSpeechStatus() }.store(in: &bag)
        speech.$lastHeardText.sink { [weak self] _ in self?.refreshSpeechStatus() }.store(in: &bag)
        speech.$isListening.sink { [weak self] _ in self?.refreshSpeechStatus() }.store(in: &bag)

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
        speech.$statusLineOverride
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshSpeechStatus() }.store(in: &bag)
    }

    private func refreshSpeechStatus() {
        guard settings.mode == .follow, let speech else { speechStatusLine = nil; return }
        if let err = speech.lastError, !err.isEmpty {
            speechStatusLine = "语音异常：\(err)"
            return
        }
        if let note = speech.statusLineOverride, !note.isEmpty {
            speechStatusLine = note
            return
        }
        switch speech.status {
        case .listening:
            let heard = speech.lastHeardText
            if heard.isEmpty {
                speechStatusLine = "正在听，请说话…（\(speech.engineLabel)）"
            } else {
                let tail = String(heard.suffix(10))
                speechStatusLine = "已听到：\(tail)（\(speech.engineLabel)）"
            }
        case .unavailable(let reason):
            speechStatusLine = "语音不可用：\(reason)"
        case .idle:
            speechStatusLine = nil
        }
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
