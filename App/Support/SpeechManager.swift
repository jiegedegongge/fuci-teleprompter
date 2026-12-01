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

    /// 是否优先尝试 iOS 26 新引擎。默认关闭：新引擎需要模型资源就绪，
    /// 在部分设备上会静默收不到音频，导致「说话没反应」。老引擎更稳。
    @Published var preferNewEngine: Bool = UserDefaults.standard.bool(forKey: "fuci.preferNewEngine") {
        didSet { UserDefaults.standard.set(preferNewEngine, forKey: "fuci.preferNewEngine") }
    }
    /// 强制只用本机模型（模型未下载时会完全识别不到）。默认关闭，允许系统按需回云端。
    @Published var forceOnDeviceRecognition: Bool = UserDefaults.standard.bool(forKey: "fuci.forceOnDevice") {
        didSet { UserDefaults.standard.set(forceOnDeviceRecognition, forKey: "fuci.forceOnDevice") }
    }
    /// 诊断用：最近一次真正听到的文字（含临时结果），界面上直接显示，
    /// 让用户能一眼看出「麦克风在听」还是「完全没进音频」。
    @Published private(set) var lastHeardText: String = ""
    /// 诊断用：识别回调次数。0 表示音频或识别任务根本没跑起来。
    @Published private(set) var heardCallbackCount: Int = 0

    var statusText: String {
        switch status {
        case .idle: return "未启动"
        case .listening: return "正在听"
        case .unavailable(let reason): return "不可用：\(reason)"
        }
    }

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
    private var restartTimer: Timer?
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
        heardCallbackCount = 0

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
        // 默认走成熟稳定的 SFSpeech 本机识别；新引擎需要用户显式开启。
        // 原实现默认启用新引擎，一旦它静默收不到音频就完全不启动老引擎，
        // 表现为「说话没反应」，且界面没有任何提示。
        if #available(iOS 26.0, *), preferNewEngine {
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

        if !useNew {
            beginRecognition()
        } else {
            scheduleSilenceWatchdog(current: current)
        }
        await restartEngine()
    }

    /// 新引擎看门狗：8 秒内一个识别回调都没有，判定为静默失败，自动切回老引擎。
    private func scheduleSilenceWatchdog(current: Int) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard self.isListening, current == self.generation, self.heardCallbackCount == 0 else { return }
            self.lastError = "新引擎 8 秒没有收到识别结果，已自动切回本机识别"
            self.handleNewBackendFailure(NewBackendError.noResult)
        }
    }

    func stop() {
        listeningSince = nil
        generation += 1
        restartTimer?.invalidate()
        restartTimer = nil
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
        // 关键：不要无条件强制本机识别。supportsOnDeviceRecognition 只代表设备
        // 有能力，不代表对应语言包已下载；强制本机而模型缺失时会「静默收不到任何
        // 结果」。默认让系统在本机可用时用本机、否则回云端，先保证听得见。
        recognitionRequest.requiresOnDeviceRecognition = forceOnDeviceRecognition
        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.taskHint = .dictation
        recognitionRequest.contextualStrings = contextualWords
        self.request = recognitionRequest
        audioTarget.set(recognitionRequest)

        // 定时收尾重启：系统识别单次请求有上限，长时间跟读会静默停住；
        // 主动 endAudio 触发 final 后重建，跟读不中断。
        restartTimer?.invalidate()
        restartTimer = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isListening, current == self.generation else { return }
                self.request?.endAudio()
            }
        }

        task = recognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            Task { @MainActor in
                guard let self, current == self.generation else { return }
                let full = result?.bestTranscription.formattedString ?? ""
                if !full.isEmpty {
                    self.recognizedText = full
                    self.lastHeardText = full
                    self.heardCallbackCount += 1
                }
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
        if !preview.isEmpty {
            recognizedText = preview
            lastHeardText = preview
            heardCallbackCount += 1
        }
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
        // 语种选择：先跟系统首选语言（中文设备必拿中文识别器）。
        // 旧实现用 NLLanguageRecognizer 猜台本语种，中英混排会被猜成英文，
        // 于是拿英文识别器听中文 → 完全识别不到，用户感觉「它听不着我说话」。
        let supported = SFSpeechRecognizer.supportedLocales()
        let preferredTags = Locale.preferredLanguages
        let dominant = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue ?? ""

        func candidates(for tag: String) -> [String] {
            let l = Locale.Language(identifier: tag)
            let code = l.languageCode?.identifier ?? ""
            let region = l.region?.identifier
            var out: [String] = []
            if !code.isEmpty {
                if let region { out.append("\(code)-\(region)") }
                out.append(code)
                if code == "zh" { out += ["zh-CN", "zh-Hans-CN", "zh-Hans"] }
            }
            return out
        }

        // 只有「几乎没有汉字、几乎全是字母」的纯外文台本才以识别出的语种优先。
        let han = text.unicodeScalars.filter {
            (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value)
        }.count
        let latin = text.unicodeScalars.filter { $0.properties.isAlphabetic }.count
        let scriptDominant = (han < 8 && latin > han * 3) ? dominant : ""

        var wanted: [String] = []
        for tag in [scriptDominant, preferredTags.first ?? "", dominant, "zh-CN", "en-US"] {
            guard !tag.isEmpty else { continue }
            for id in candidates(for: tag) where !wanted.contains(id) { wanted.append(id) }
        }

        func match(_ id: String) -> SFSpeechRecognizer? {
            if let exact = supported.first(where: { $0.identifier.lowercased() == id.lowercased() }) {
                return SFSpeechRecognizer(locale: exact)
            }
            let code = Locale.Language(identifier: id).languageCode?.identifier ?? ""
            if let any = supported.first(where: {
                $0.language.languageCode?.identifier.lowercased() == code.lowercased()
            }) {
                return SFSpeechRecognizer(locale: any)
            }
            return nil
        }

        // 先挑支持本机识别的（离线可用），没有再退到任意可用识别器。
        for id in wanted {
            if let r = match(id), r.supportsOnDeviceRecognition { return r }
        }
        for id in wanted {
            if let r = match(id), r.isAvailable { return r }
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
        // 第一帧没有上一帧可比，公共前缀长度必为 0 → 旧实现第一帧整段丢弃，
        // 起步慢一拍。首次直接提交，后续才走公共前缀防抖。
        if lastFull.isEmpty {
            lastFull = chars
            guard chars.count > submitted else { return [] }
            let start = submitted
            submitted = chars.count
            return Array(chars[start...])
        }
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
    case noResult
}
