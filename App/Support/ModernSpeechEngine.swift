//
//  ModernSpeechEngine.swift
//  iOS 27+ 新本机识别引擎（SpeechAnalyzer + SpeechTranscriber）封装。
//  由 SpeechManager 在系统版本与模型资产可用时优先选用；不可用自动回退老 SFSpeechRecognizer。
//  识别全程本机完成，不联网、不录音保存。
//

import Foundation
import Speech
import AVFoundation

/// 统一的音频缓冲后端：老引擎与新引擎都实现该协议，SpeechManager 不感知具体后端。
protocol SpeechBackend: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
    func stop()
}

@available(iOS 27.0, *)
enum ModernSpeechError: Error {
    case localeUnsupported
    case engineUnavailable
}

@available(iOS 27.0, *)
final class ModernSpeechEngine: SpeechBackend {

    /// 当前设备是否具备新引擎条件（硬件 + 已安装模型族）。
    static func isSupported() -> Bool {
        SpeechTranscriber.isAvailable
    }

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let converter: AnalyzerInputConverter
    private let inputBuilder: AsyncStream<AnalyzerInput>.Continuation
    private let resultTask: Task<Void, Never>?
    private let analyzeTask: Task<Void, Never>?

    /// 每段识别文本回流（已归一为纯字符串）。回调不在主线程，调用方自行切回。
    var onResult: (@Sendable (String) -> Void)?

    init(locale: Locale) async throws {
        guard SpeechTranscriber.isAvailable else { throw ModernSpeechError.engineUnavailable }
        guard let matched = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw ModernSpeechError.localeUnsupported
        }

        let transcriber = SpeechTranscriber(locale: matched, preset: .progressiveTranscription)

        // 下载本机模型资产；已安装时立即返回。
        if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }

        self.transcriber = transcriber
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
        self.converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])

        let (sequence, builder) = AsyncStream.makeStream(of: AnalyzerInput.self)
        self.inputBuilder = builder

        // 结果回流：逐段把识别文本交给上层做文稿对齐。
        self.resultTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { return }
                    let text = String(result.text.characters)
                    if !text.isEmpty { self.onResult?(text) }
                }
            } catch {
                // 结果流结束或被取消，属正常停止。
            }
        }

        // 消费输入序列：音频缓冲源源不断喂入，直到序列结束。
        self.analyzeTask = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.analyzer.analyzeSequence(sequence)
            } catch {
                // 序列被取消属正常停止。
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        do {
            let inputs = try converter.convert(buffer, at: nil)
            for input in inputs {
                inputBuilder.yield(input)
            }
        } catch {
            // 单个分片转换失败直接丢弃，不打断后续音频。
        }
    }

    func stop() {
        resultTask?.cancel()
        analyzeTask?.cancel()
        inputBuilder.finish()
        Task { [weak self] in await self?.analyzer.cancelAndFinishNow() }
    }
}
