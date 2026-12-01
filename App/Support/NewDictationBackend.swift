//
//  NewDictationBackend.swift
//  iOS 26+ 新听写管道：SpeechAnalyzer + DictationTranscriber。
//  与系统听写、本机 SFSpeechRecognizer 共用同一套端侧模型；台本词表通过
//  AnalysisContext.contextualStrings 挂给识别器做约束。
//
//  关键修正（本次）：
//  DictationTranscriber.Result 是「某个音频区间的一段短语」，同一段可能先后来多次
//  （临时结果不断优化），且 text 只覆盖该 result.range，不是整段累积文本。
//  旧实现把每条 result.text 都当成新增片段回调 → 同一句话被重复提交多次，
//  对齐游标反复前进/回跳，用户看到「跟踪不好、变灰乱跳」。
//  现在按 range 起点聚合：final 结果写入定稿表，volatile 结果只进预览表；
//  对外回调 (stable, preview)，只有 stable 参与跟读推进。
//

import Foundation
import Speech
import AVFoundation
import CoreMedia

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

    /// (已定稿文本拼接, 含易变尾部的展示文本)。只有定稿文本会推进跟读位置。
    var onUpdate: ((String, String) -> Void)?
    var onFailure: ((Error) -> Void)?

    /// key = 音频区间起点（秒）。同一区间的临时结果会被后续结果覆盖，
    /// 不会重复累加，也就不会让对齐器把同一句话读两遍。
    private var finalByStart: [Double: String] = [:]
    private var volatileByStart: [Double: String] = [:]
    private let resultsLock = NSLock()

    init(transcriber: DictationTranscriber,
         analyzer: SpeechAnalyzer,
         inputBuilder: AsyncStream<AnalyzerInput>.Continuation,
         targetFormat: AVAudioFormat?) {
        self.transcriber = transcriber
        self.analyzer = analyzer
        self.inputBuilder = inputBuilder
        self.targetFormat = targetFormat
    }

    func startCollecting() {
        collectTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await result in self.transcriber.results {
                    let piece = String(result.text.characters)
                    guard !piece.isEmpty else { continue }
                    let start = CMTimeGetSeconds(result.range.start)
                    let (stable, preview) = self.record(text: piece, start: start, isFinal: result.isFinal)
                    self.onUpdate?(stable, preview)
                }
            } catch {
                self.onFailure?(error)
            }
        }
    }

    /// 返回 (定稿文本, 展示文本)。按音频区间起点排序拼接，保证顺序稳定。
    private func record(text: String, start: Double, isFinal: Bool) -> (String, String) {
        resultsLock.lock()
        defer { resultsLock.unlock() }

        if isFinal {
            finalByStart[start] = text
            volatileByStart.removeValue(forKey: start)
        } else {
            volatileByStart[start] = text
        }

        let stable = finalByStart.keys.sorted().compactMap { finalByStart[$0] }.joined()
        let preview = finalByStart.keys.sorted().compactMap { finalByStart[$0] }.joined()
            + volatileByStart.keys.sorted()
                .filter { finalByStart[$0] == nil }
                .compactMap { volatileByStart[$0] }.joined()
        return (stable, preview)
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
        var supplied = false
        converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil else { return }
        inputBuilder.yield(AnalyzerInput(buffer: out))
    }

    func stop() {
        lock.withLock { stopped = true }
        // 正常收尾：先结束输入流让 analyzer 看到 EOF，再正常 finalize；
        // 直接 cancelAndFinishNow 会让结果流抛 unknown context / 中断错误。
        inputBuilder.finish()
        let task = collectTask
        Task {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
            // 等结果消费者把尾部收完再取消，避免丢最后一句话。
            await task?.value
            await analyzer.cancelAndFinishNow()
        }
        collectTask = nil
        resultsLock.lock()
        finalByStart.removeAll()
        volatileByStart.removeAll()
        resultsLock.unlock()
    }
}
