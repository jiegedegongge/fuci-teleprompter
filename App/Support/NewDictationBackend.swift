//
//  NewDictationBackend.swift
//  iOS 26+ 新听写管道：SpeechAnalyzer + DictationTranscriber。
//  说明：DictationTranscriber 与系统听写、本机 SFSpeechRecognizer 共用同一套听写模型，
//  但走新的 actor 管道；台本词表通过 AnalysisContext.contextualStrings 挂给识别器做约束。
//  长音频 SpeechTranscriber 不接受自定义词表，提词跟随场景不用它。
//

import Foundation
import Speech
import AVFoundation

/// 识别后端统一接口：老 SFSpeech 与新 Dictation 管道都按这个接口喂音频、停止。
protocol SpeechBackend: AnyObject {
    func append(_ buffer: AVAudioPCMBuffer)
    func stop()
}

@available(iOS 26.0, *)
final class NewDictationBackend: @unchecked Sendable, SpeechBackend {

    private let analyzer: SpeechAnalyzer
    private let transcriber: DictationTranscriber
    private let inputBuilder: AsyncStream<AnalyzerInput>.Continuation
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private let targetFormat: AVAudioFormat?
    private var collectTask: Task<Void, Never>?
    private var stopped = false

    /// 识别出的一段文本（可能是临时猜测），主线程回调。
    var onResult: ((String) -> Void)?
    /// 结果流出错回调，主线程。
    var onFailure: ((Error) -> Void)?

    init(transcriber: DictationTranscriber,
         analyzer: SpeechAnalyzer,
         inputBuilder: AsyncStream<AnalyzerInput>.Continuation,
         targetFormat: AVAudioFormat?) {
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.inputBuilder = inputBuilder
        self.targetFormat = targetFormat
    }

    /// 开始消费识别结果流。
    func startCollecting() {
        collectTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in self.transcriber.results {
                    let piece = String(result.text.characters)
                    guard !piece.isEmpty else { continue }
                    self.onResult?(piece)
                }
            } catch {
                self.onFailure?(error)
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped else { return }

        guard let target = targetFormat else {
            inputBuilder.yield(AnalyzerInput(buffer: buffer))
            return
        }
        if converter == nil {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter else {
            inputBuilder.yield(AnalyzerInput(buffer: buffer))
            return
        }

        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            status.pointee = .haveData
            return buffer
        }
        guard error == nil else { return }
        inputBuilder.yield(AnalyzerInput(buffer: out))
    }

    func stop() {
        lock.withLock { stopped = true }
        collectTask?.cancel()
        collectTask = nil
        inputBuilder.finish()
        Task { await analyzer.cancelAndFinishNow() }
    }
}
