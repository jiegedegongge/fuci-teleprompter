//
//  NewDictationBackend.swift
//  iOS 26+ 新听写管道：SpeechAnalyzer + DictationTranscriber。
//
//  ⚠️ 闪退修复（本次）：
//  画中画倒计时结束、开始识别的瞬间崩溃，根因是音频回调里同步做重活：
//   1) 每次 append 都在 AVAudioEngine 的实时音频线程上创建/复用 AVAudioConverter，
//      并同步 convert —— 实时线程上做内存分配与锁等待会被系统直接杀进程；
//   2) stop() 里的收尾顺序与主线程的 stop 竞争，可能重复 finalize。
//  现在：格式转换派发到独立串行队列，音频线程只做零分配的入队；整个 backend
//  用一次性 stopped 标志幂等收尾，任何错误都走 onFailure 静默回落，不抛到 UI。
//
//  ASR 回流仍是「按音频区间聚合」：final 写入定稿表，volatile 只进预览表；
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
    private let targetFormat: AVAudioFormat?
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var collectTask: Task<Void, Never>?
    private var stopped = false

    /// 转换专用串行队列：音频回调线程绝不在这里做锁等待/内存分配/格式转换。
    private let convertQueue = DispatchQueue(label: "com.fuci.newdictation.convert", qos: .userInitiated)

    /// (已定稿文本拼接, 含易变尾部的展示文本)。只有定稿文本会推进跟读位置。
    var onUpdate: ((String, String) -> Void)?
    var onFailure: ((Error) -> Void)?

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
                // 流结束/被取消都归为安静失败，由 SpeechManager 静默回落老引擎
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

        let stableKeys = finalByStart.keys.sorted()
        let stable = stableKeys.compactMap { finalByStart[$0] }.joined()
        let preview = stable
            + volatileByStart.keys.sorted()
                .filter { finalByStart[$0] == nil }
                .compactMap { volatileByStart[$0] }.joined()
        return (stable, preview)
    }

    // MARK: - 音频输入（关键：实时线程零重活）

    func append(_ buffer: AVAudioPCMBuffer) {
        // 音频回调线程只做一次「是否停止」的轻量判断 + 入队，绝不做锁等待之外的分配。
        // 真正的格式转换放到独立串行队列，避免实时线程被杀导致闪退。
        let isStopped = lock.withLock { stopped }
        guard !isStopped else { return }
        // 复用 buffer 引用：PCMBuffer 在回调期间可安全持有（系统按引用计数保活），
        // 不在这里 copy，避免每帧分配。
        convertQueue.async { [weak self] in
            self?.convertAndYield(buffer)
        }
    }

    private func convertAndYield(_ buffer: AVAudioPCMBuffer) {
        guard !lock.withLock({ stopped }) else { return }

        let inRate = buffer.format.sampleRate
        guard inRate.isFinite, inRate > 0, buffer.frameLength > 0 else { return }

        guard let target = targetFormat else {
            inputBuilder.yield(AnalyzerInput(buffer: buffer))
            return
        }
        guard target.sampleRate.isFinite, target.sampleRate > 0 else {
            inputBuilder.yield(AnalyzerInput(buffer: buffer))
            return
        }

        // 格式已经一致：直接送，省掉 converter（绝大多数情况走这里）
        if abs(target.sampleRate - inRate) < 1,
           target.channelCount == buffer.format.channelCount,
           target.commonFormat == buffer.format.commonFormat {
            inputBuilder.yield(AnalyzerInput(buffer: buffer))
            return
        }

        let conv: AVAudioConverter? = lock.withLock {
            if converter == nil {
                converter = AVAudioConverter(from: buffer.format, to: target)
            }
            return converter
        }
        guard let conv else {
            // 建不出来也别中断识别，送原始 buffer 让 analyzer 自己兜底
            inputBuilder.yield(AnalyzerInput(buffer: buffer))
            return
        }

        let ratio = target.sampleRate / inRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard capacity > 0,
              let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var error: NSError?
        var supplied = false
        conv.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .endOfStream
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, !lock.withLock({ stopped }) else { return }
        inputBuilder.yield(AnalyzerInput(buffer: out))
    }

    // MARK: - 收尾（幂等）

    func stop() {
        let alreadyStopped = lock.withLock { () -> Bool in
            if stopped { return true }
            stopped = true
            return false
        }
        guard !alreadyStopped else { return }

        // 先结束输入流，让 analyzer 看到 EOF；随后正常 finalize。
        inputBuilder.finish()

        let task = collectTask
        collectTask = nil
        resultsLock.lock()
        finalByStart.removeAll()
        volatileByStart.removeAll()
        resultsLock.unlock()

        Task { [weak self] in
            guard let self else { return }
            try? await self.analyzer.finalizeAndFinishThroughEndOfInput()
            // 等结果消费者收完尾部；最多等 1 秒，避免永久挂起占用会话
            if let task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await task.value }
                    group.addTask {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                    await group.next()
                    group.cancelAll()
                }
            }
            await self.analyzer.cancelAndFinishNow()
        }
    }
}
