//
//  SpeechManager.swift
//  本机语音识别（跟读用），不联网、不录音保存
//  加固：授权校验 / 格式兜底 / 错误不外抛，录音 tap 失败不致 App 崩溃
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
        micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    /// 同时请求语音识别 + 麦克风授权
    func requestAuthorization() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in self.authorization = status }
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micAuthorized = true
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { granted in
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
            lastError = "麦克风权限未开启"; return
        }
        guard let recognizer, recognizer.isAvailable else {
            lastError = "本机语音识别不可用"; return
        }

        stop()
        lastError = nil

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            lastError = "音频会话启动失败：\(error.localizedDescription)"
            return
        }

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        let tapFormat: AVAudioFormat?
        if inputFormat.sampleRate > 0, inputFormat.channelCount > 0 {
            tapFormat = inputFormat
        } else {
            tapFormat = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)
        }

        let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.requiresOnDeviceRecognition = true
        self.request = recognitionRequest

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }

        engine.prepare()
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
