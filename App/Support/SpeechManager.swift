//
//  SpeechManager.swift
//  本机语音识别（跟读用），不联网、不录音保存
//  加固：官方 record 权限 / .playAndRecord 单类别 / 格式兜底 / 错误不外抛
//

import Foundation
import Speech
import AVFoundation
import Combine

@MainActor
final class SpeechManager: ObservableObject {
    @Published var recognizedText: String = ""
    @Published var isListening: Bool = false
    @Published var authorization: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @Published var micAuthorized: Bool = false
    @Published var lastError: String?

    private let recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let engine = AVAudioEngine()

    init() {
        let zh = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
        if let zh, zh.isAvailable {
            recognizer = zh
        } else {
            recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        }
        authorization = SFSpeechRecognizer.authorizationStatus()
        micAuthorized = AVAudioApplication.shared.recordPermission == .granted
    }

    /// 同时请求语音识别 + 麦克风授权（麦克风走 AVAudioApplication 官方录音权限）
    func requestAuthorization() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in self.authorization = status }
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micAuthorized = true
        case .undetermined:
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in self.micAuthorized = granted }
            }
        default:
            micAuthorized = false
        }
    }

    func start() {
        // 前置校验：任一不满足就记录状态并返回，绝不碰音频引擎
        guard authorization == .authorized else {
            lastError = "语音识别权限未开启"; return
        }
        guard micAuthorized else {
            lastError = "麦克风权限未开启，请在设置中允许"; return
        }
        guard let recognizer, recognizer.isAvailable else {
            lastError = "本机语音识别不可用"; return
        }

        stop()
        lastError = nil

        let session = AVAudioSession.sharedInstance()
        do {
            // .playAndRecord 同时兼容画中画保活的播放与跟读录音，避免在
            // playback / record 两个类别之间来回切换导致录音节点格式失效。
            try session.setCategory(.playAndRecord,
                                    mode: .measurement,
                                    options: [.duckOthers, .mixWithOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            lastError = "音频会话启动失败：\(error.localizedDescription)"
            return
        }

        let inputNode = engine.inputNode
        engine.prepare()
        let inputFormat = inputNode.outputFormat(forBus: 0)
        // 采样率 / 声道为 0 属于空格式，直接喂 installTap 会触发
        // IsFormatSampleRateAndChannelCountValid 断言并抛 NSException；
        // 空格式时传 nil，由引擎采用节点原生格式。
        let formatOK = inputFormat.sampleRate > 0 && inputFormat.channelCount > 0
        let tapFormat: AVAudioFormat? = formatOK ? inputFormat : nil

        let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.requiresOnDeviceRecognition = true
        self.request = recognitionRequest

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }

        do {
            try engine.start()
        } catch {
            lastError = "音频引擎启动失败：\(error.localizedDescription)"
            stop()
            return
        }

        task = recognizer.recognitionTask(with: recognitionRequest) { [weak self] result, _ in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    self.recognizedText = result.bestTranscription.formattedString
                }
            }
        }
        isListening = true
    }

    func stop() {
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        isListening = false
    }
}
