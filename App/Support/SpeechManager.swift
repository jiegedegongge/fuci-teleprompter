//
//  SpeechManager.swift
//  本机语音跟随（跟读用），不联网、不录音保存。
//
//  跟读链路（本次重写）：
//  1) 识别器每次回流的是「到目前为止的整段文本」，末尾若干字会被反复改写。
//     TranscriptCommitter 只把稳定下来的前缀当作新说出的字提交一次，
//     避免临时结果抖动造成重复计数、光标回跳、变灰闪烁。
//  2) VoiceTracker 在「朗读字符流」坐标系上做局部窗口模糊匹配：
//     编辑距离容错 + 中文拼音容错 + 邻近优先 + 单调递增（禁止变灰倒退），
//     跳读/漏字可在前视窗口内重新定位。
//  3) onProgress 回传朗读字符下标，与逐字变灰完全同坐标系。
//     手动跳行/拖进度条才同步一次游标（见 PromptSession 的 seekEpoch）。
//

import Foundation
import Speech
import AVFoundation
import Combine
import NaturalLanguage

@MainActor
final class SpeechManager: ObservableObject {

    enum Status: Equatable {
        case idle
        case listening
        case unavailable(String)
    }

    @Published private(set) var status: Status = .idle
    @Published var recognizedText: String = ""
    @Published var isListening: Bool = false
    @Published var authorization: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @Published var micAuthorized: Bool = false
    @Published var lastError: String?
    @Published private(set) var engineLabel: String = "未启动"

    /// 语音已读到「朗读字符流」的第几个字符（0..<朗读字符数）。
    var onProgress: ((Double) -> Void)?
    /// 当前阅读行所在朗读字符位置；仅在启动/手动跳转时读取一次。
    var readingCharacter: (() -> Double)?

    private let microphone = Microphone()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tracker: VoiceTracker?
    private var committer = TranscriptCommitter()
    private var contextualWords: [String] = []
    private var altBackend: SpeechBackend?
    private var listeningSince: Date?
    private var configurationObserver: NSObjectProtocol?
    private var generation = 0
    private var scriptText: String = ""

    init() {
        authorization = SFSpeechRecognizer.authorizationStatus()
        micAuthorized = AVAudioApplication.shared.recordPermission == .granted
    }

    // MARK: - 权限

    func requestAuthorization() {
        SFSpeechRecognizer.requestAuthorization { status in
            Task { @MainActor in self.authorization = status }
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted: micAuthorized = true
        case .undetermined:
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in self.micAuthorized = granted }
            }
        default: micAuthorized = false
        }
    }

    // MARK: - 启停

    func start(text: String) async {
        guard !isListening else { return }
        scriptText = text
        generation += 1
        let current = generation

        // 每次启动都重建对齐器（否则同一文稿第二次播放会从上次的游标继续）；
        // 再从当前阅读行接续一次，用于暂停后恢复。
        tracker = VoiceTracker(text: text)
        committer.reset()
        if let reading = readingCharacter?() { tracker?.seek(to: Int(reading)) }
        contextualWords = VoiceTracker.distinctivePhrases(in: text)

        guard await Self.requestPermissions() else {
            status = .unavailable("请在设置中允许麦克风与语音识别")
            lastError = "语音/麦克风权限未开启"
            return
        }
        guard current == generation else { return }

        var useNew = false
        if #available(iOS 26.0, *) {
            do {
                let backend = try await Self.makeNewBackend(
                    words: contextualWords,
                    onUpdate: { [weak self] stable, preview in
                        Task { @MainActor in self?.heardStable(stable, preview: preview) }
                    },
                    onFailure: { [weak self] error in
                        Task { @MainActor in self?.handleNewBackendFailure(error) }
                    }
                )
                self.altBackend = backend
                audioTarget.setAlt(backend)
                engineLabel = "新引擎 · Dictation 听写"
                useNew = true
            } catch {
                self.altBackend = nil
                audioTarget.setAlt(nil)
            }
        }

        if !useNew {
            guard let recognizer = Self.recognizer(for: scriptText) else {
                status = .unavailable("本机语音识别不可用")
                lastError = "本机语音识别不可用"
                return
            }
            self.recognizer = recognizer
            engineLabel = "老引擎 · SFSpeech 本机识别"
        }

        do {
            try await microphone.start(into: audioTarget)
            guard current == generation else { return }
        } catch {
            guard current == generation else { return }
            stop()
            status = .unavailable("麦克风无法启动")
            lastError = "麦克风启动失败：\(error.localizedDescription)"
            return
        }

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: microphone.engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.restartEngine() }
        }

        status = .listening
        isListening = true
        listeningSince = Date()
        lastError = nil

        if !useNew { beginRecognition() }
        await restartEngine()
    }

    func stop() {
        listeningSince = nil
        generation += 1
        task?.cancel()
        task = nil
        request?.endAudio()
        request = nil
        altBackend?.stop()
        altBackend = nil
        audioTarget.set(nil)
        audioTarget.setAlt(nil)
        microphone.stop()
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        if isListening { status = .idle }
        isListening = false
        engineLabel = "未启动"
    }

    func restart() { tracker?.reset() }

    /// 手动跳行 / 拖进度条后一次性接续对齐游标。
    /// 不 reset committer：识别文本仍在累积，重置会让旧文本被重复提交。
    func seek(to character: Double) {
        guard var tracker else { return }
        tracker.seek(to: Int(character))
        self.tracker = tracker
    }

    // MARK: - 识别

    private let audioTarget = AudioTarget()

    private func beginRecognition() {
        guard isListening, let recognizer else { return }
        generation += 1
        let current = generation
        committer.reset()

        let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        recognitionRequest.requiresOnDeviceRecognition = true
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.taskHint = .dictation
        recognitionRequest.contextualStrings = contextualWords
        self.request = recognitionRequest
        audioTarget.set(recognitionRequest)

        task = recognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            Task { @MainActor in
                guard let self, current == self.generation else { return }
                let full = result?.bestTranscription.formattedString ?? ""
                if !full.isEmpty { self.recognizedText = full }
                let isFinal = (result?.isFinal ?? false) || error != nil
                // 公共前缀提交：临时结果被改写也不重复推进；final 时整段收尾。
                if !full.isEmpty { self.feedTranscript(fullText: full) }
                if isFinal {
                    self.task = nil
                    self.request?.endAudio()
                    self.committer.reset()
                    if error != nil {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                            Task { @MainActor in
                                guard let self, self.isListening else { return }
                                self.beginRecognition()
                            }
                        }
                    } else {
                        self.beginRecognition()
                    }
                }
            }
        }
    }

    /// 把识别文本转成朗读字符增量，交给对齐器。
    private func feedTranscript(fullText: String) {
        guard !fullText.isEmpty else { return }
        let delta = committer.feed(fullRaw: fullText)
        guard !delta.isEmpty, var tracker else { return }
        let index = tracker.consume(delta)
        self.tracker = tracker
        if let index { onProgress?(Double(index)) }
    }

    /// 新管道回流：stable 是已定稿拼接，preview 含易变尾部只用于显示。
    private func heardStable(_ stable: String, preview: String) {
        if !preview.isEmpty { recognizedText = preview }
        if !stable.isEmpty { feedTranscript(fullText: stable) }
    }

    /// 新管道出错：自动回落老引擎，不让悬浮跟读停摆。
    private func handleNewBackendFailure(_ error: Error) {
        guard isListening else { return }
        lastError = "新识别引擎中断，已切回本机识别：\(error.localizedDescription)"
        altBackend = nil
        audioTarget.setAlt(nil)
        committer.reset()
        guard let recognizer = Self.recognizer(for: scriptText) else {
            stop()
            status = .unavailable("本机语音识别不可用")
            return
        }
        self.recognizer = recognizer
        engineLabel = "老引擎 · 新引擎中断后自动兜底"
        beginRecognition()
    }

    @available(iOS 26.0, *)
    private static func makeNewBackend(
        words: [String],
        onUpdate: @escaping (String, String) -> Void,
        onFailure: @escaping (Error) -> Void
    ) async throws -> SpeechBackend {
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw NewBackendError.unsupportedLocale
        }
        let transcriber = DictationTranscriber(locale: locale, preset: .progressiveShortDictation)
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        let context = AnalysisContext()
        context.contextualStrings = [.general: words]
        do {
            try await analyzer.setContext(context)
        } catch {
            // 词表约束挂不上不致命
        }

        let (stream, builder) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])

        let backend = NewDictationBackend(
            transcriber: transcriber,
            analyzer: analyzer,
            inputBuilder: builder,
            targetFormat: targetFormat
        )
        backend.onUpdate = onUpdate
        backend.onFailure = onFailure
        backend.startCollecting()
        return backend
    }

    private func restartEngine() async {
        guard isListening else { return }
        let session = listeningSince
        do {
            try await microphone.restart()
        } catch {
            guard listeningSince == session else { return }
            stop()
            lastError = "麦克风被中断，请点播放重试"
        }
    }

    // MARK: - 权限与识别器

    private static func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
        guard speech else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }

    private static func recognizer(for text: String) -> SFSpeechRecognizer? {
        let language = NLLanguageRecognizer.dominantLanguage(for: text).map { Locale.Language(identifier: $0.rawValue) }
            ?? Locale.current.language
        let script = writing(of: language)
        let preferred = Locale.preferredLanguages.map { Locale.Language(identifier: $0) }
        let region = Locale.current.region
        func rank(_ locale: Locale) -> Int {
            if let index = preferred.firstIndex(where: {
                $0.languageCode == locale.language.languageCode && $0.region == locale.region
            }) { return index }
            let sameLanguage = locale.language.languageCode == language.languageCode
            if sameLanguage && locale.region == region { return preferred.count }
            return preferred.count + (sameLanguage ? 1 : 2)
        }
        let ordered = SFSpeechRecognizer.supportedLocales()
            .filter { writing(of: $0.language) == script }
            .map { (locale: $0, rank: rank($0)) }
            .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.locale.identifier < $1.locale.identifier }
        for (locale, _) in ordered {
            if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition {
                return recognizer
            }
        }
        return nil
    }

    private static func writing(of language: Locale.Language) -> String {
        let full = Locale.Language(identifier: language.maximalIdentifier)
        var code = full.languageCode?.identifier ?? ""
        if code == "yue" || code == "wuu" { code = "zh" }
        return "\(code)-\(full.script?.identifier ?? "")"
    }
}

// MARK: - 音频引擎（独立串行队列）

private final class Microphone: @unchecked Sendable {
    let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "com.fuci.microphone", qos: .userInitiated)

    func start(into target: AudioTarget) async throws {
        try await perform {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
            try session.setActive(true)
            let input = self.engine.inputNode
            input.removeTap(onBus: 0)
            let format = input.outputFormat(forBus: 0)
            let tapFormat: AVAudioFormat? = format.sampleRate > 0 && format.channelCount > 0 ? format : nil
            input.installTap(onBus: 0, bufferSize: 1024, format: tapFormat) { buffer, _ in
                target.append(buffer)
            }
            self.engine.prepare()
            try self.engine.start()
        }
    }

    func restart() async throws {
        try await perform {
            guard !self.engine.isRunning else { return }
            self.engine.prepare()
            try self.engine.start()
        }
    }

    func stop() {
        queue.async {
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
        }
    }

    private func perform(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { continuation.resume(with: Result(catching: work)) }
        }
    }
}

private final class AudioTarget: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var alt: SpeechBackend?

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.withLock { self.request = request }
    }

    func setAlt(_ backend: SpeechBackend?) {
        lock.withLock { self.alt = backend }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        if let alt = lock.withLock({ self.alt }) {
            alt.append(buffer)
        } else {
            lock.withLock { request }?.append(buffer)
        }
    }
}

// MARK: - 稳定前缀提交

private struct TranscriptCommitter {
    /// 已经交给对齐器的字符数
    private var submitted = 0
    /// 上一次识别回流的规范化全文，用来求公共前缀
    private var lastFull: [Character] = []

    mutating func reset() {
        submitted = 0
        lastFull.removeAll()
    }

    /// 只提交「这次和上次完全一致的前缀」里新增的部分。
    /// 临时结果尾部被改写时不会重复提交，也不用像固定截尾那样等一整句才更新。
    mutating func feed(fullRaw: String) -> [Character] {
        let chars = VoiceTracker.normalizedCharacters(fullRaw)
        let limit = min(lastFull.count, chars.count)
        var common = 0
        while common < limit, lastFull[common] == chars[common] { common += 1 }
        lastFull = chars
        guard common > submitted else { return [] }
        let start = submitted
        submitted = common
        return Array(chars[start..<common])
    }
}

// MARK: - 字级对齐（朗读字符流坐标系）

struct VoiceTracker {
    let text: String
    private let spoken: [Character]
    private var cursor = 0
    private var pending: [Character] = []
    private var pinyinCache: [Character: String] = [:]

    init(text: String) {
        self.text = text
        self.spoken = Script.spokenCharacters(in: text)
    }

    var progress: Double {
        spoken.isEmpty ? 0 : Double(cursor) / Double(spoken.count)
    }

    mutating func reset() {
        cursor = 0
        pending.removeAll()
    }

    mutating func seek(to index: Int) {
        cursor = min(max(index, 0), spoken.count)
        pending.removeAll()
    }

    /// 提交新说出口的字；仅在位置前进时返回新的朗读字符下标。
    mutating func consume(_ delta: [Character]) -> Int? {
        guard !delta.isEmpty, !spoken.isEmpty else { return nil }
        pending.append(contentsOf: delta)
        guard pending.count >= 3 else { return nil }

        if let end = align(), end > cursor {
            pending.removeAll()
            cursor = end
            return cursor
        }

        // 卡住自救：丢掉最前面一半，保留尾部继续找。
        if pending.count > 48 {
            pending.removeFirst(pending.count - 24)
        }
        return nil
    }

    private mutating func align() -> Int? {
        let phrase = pending
        let n = phrase.count
        let minStart = max(0, cursor - 2)
        let maxStart = min(spoken.count - 1, cursor + 120)
        guard minStart <= maxStart else { return nil }

        let maxDistance = max(1, n / 3)
        var best: (end: Int, cost: Int)?

        for start in minStart...maxStart {
            let lo = max(2, n - 2)
            let hi = min(spoken.count - start, n + 2)
            guard lo <= hi else { continue }
            for len in lo...hi {
                let window = Array(spoken[start..<(start + len)])
                let distance = editDistance(phrase, window)
                let threshold = maxDistance + abs(len - n)
                guard distance <= threshold else { continue }
                let penalty = max(0, start - cursor) / 8
                let cost = distance * 4 + penalty
                if let b = best, cost >= b.cost { continue }
                best = (start + len, cost)
            }
        }
        guard let best else { return nil }
        return best.end
    }

    private mutating func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var row = [Int](repeating: i, count: b.count + 1)
            for j in 1...b.count {
                let sub = prev[j - 1] + (same(a[i - 1], b[j - 1]) ? 0 : 1)
                row[j] = min(sub, prev[j] + 1, row[j - 1] + 1)
            }
            prev = row
        }
        return prev[b.count] ?? a.count
    }

    private mutating func same(_ a: Character, _ b: Character) -> Bool {
        if a == b { return true }
        return phoneticKey(a) == phoneticKey(b)
    }

    private mutating func phoneticKey(_ ch: Character) -> String {
        if let cached = pinyinCache[ch] { return cached }
        var key = String(ch).lowercased()
        if let scalar = ch.unicodeScalars.first, Self.isCJK(scalar.value),
           let latin = String(ch).applyingTransform(.mandarinToLatin, reverse: false) {
            let stripped = latin.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .filter { $0.isLetter }
            if !stripped.isEmpty { key = "py:" + stripped }
        }
        pinyinCache[ch] = key
        return key
    }

    private static func isCJK(_ value: UInt32) -> Bool {
        (0x4E00...0x9FFF).contains(value)
            || (0x3400...0x4DBF).contains(value)
            || (0xF900...0xFAFF).contains(value)
    }

    static func normalizedCharacters(_ s: String) -> [Character] {
        var out: [Character] = []
        for ch in s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil) {
            if ch.isLetter || ch.isNumber { out.append(ch) }
        }
        return out
    }

    static func distinctivePhrases(in text: String) -> [String] {
        var counts: [String: Int] = [:]
        for line in Script.spokenLines(in: text) {
            for seg in line.split(whereSeparator: { $0.isPunctuation || $0.isWhitespace }) {
                let s = String(seg)
                guard s.count >= 2 else { continue }
                if s.count <= 12 {
                    counts[s, default: 0] += 1
                } else {
                    let chars = Array(s)
                    var i = 0
                    while i + 6 <= chars.count {
                        counts[String(chars[i..<(i + 6)]), default: 0] += 1
                        i += 6
                    }
                }
            }
        }
        return counts.sorted { l, r in
            l.value == r.value ? l.key < r.key : l.value < r.value
        }.prefix(100).map(\.key)
    }
}

private enum NewBackendError: Error {
    case unsupportedLocale
}
