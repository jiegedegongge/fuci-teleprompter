//
//  ModernSpeechEngine.swift
//  iOS 26+ 新本机识别引擎（SpeechAnalyzer + SpeechTranscriber）封装。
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

@available(iOS 26.0, *)
enum ModernSpeechError: Error {
    case localeUnsupported
    case engineUnavailable
}

@available(iOS 26.0, *)
final class ModernSpeechEngine: SpeechBackend {

    /// 当前设备是否具备新引擎条件（硬件 + 已安装模型族）。
    static func isSupported() -> Bool {
        SpeechTranscriber.isAvailable
    }

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let targetFormat: AVAudioFormat?
    private var avConverter: AVAudioConverter?
    private let inputBuilder: AsyncStream<AnalyzerInput>.Continuation
    private var resultTask: Task<Void, Never>? = nil
    private var analyzeTask: Task<Void, Never>? = nil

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
        self.targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])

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
        let ready: AVAudioPCMBuffer
        if let format = targetFormat, !buffer.format.isEqual(format) {
            ready = convert(buffer, to: format) ?? buffer
        } else {
            ready = buffer
        }
        inputBuilder.yield(AnalyzerInput(buffer: ready))
    }

    /// 把麦克风原始缓冲转成引擎兼容格式；转换失败则回退原始缓冲。
    private func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if avConverter == nil || avConverter?.inputFormat != buffer.format {
            avConverter = AVAudioConverter(from: buffer.format, to: format)
        }
        guard let converter = avConverter else { return nil }

        let ratio = format.sampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 1024
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        var conversionError: NSError?
        converter.convert(to: out, error: &conversionError) { _, status in
            status.pointee = .haveData
            return buffer
        }
        return out.frameLength > 0 ? out : nil
    }

    func stop() {
        resultTask?.cancel()
        analyzeTask?.cancel()
        inputBuilder.finish()
        Task { [weak self] in await self?.analyzer.cancelAndFinishNow() }
    }
}
