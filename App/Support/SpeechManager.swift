//
//  SpeechManager.swift
//  本机语音跟随（跟读用），不联网、不录音保存。
//  路线对照 CueCard VoiceFollower：音频引擎跑在独立串行队列（避免主线程
//  installTap 抛 NSException），词级 VoiceTracker 把听到的词对齐到文稿字符位置，
//  识别全程本机完成。已剥离 Firebase 埋点与内置相机判断。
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
    /// 旧接口兼容：识别出的整句文本（词级匹配改用 onProgress 字符位置）
    @Published var recognizedText: String = ""
    @Published var isListening: Bool = false
    @Published var authorization: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @Published var micAuthorized: Bool = false
    @Published var lastError: String?
    /// 当前实际使用的识别引擎（用于真机诊断：新引擎 / 老引擎兜底 / 失败原因）。
    @Published private(set) var engineLabel: String = "未启动"

    /// 语音已读到文稿的哪个字符位置（0..<字符数）。
    var onProgress: ((Double) -> Void)?
    /// 当前阅读行所在字符位置，手动拖动后跟随从这里接续。
    var readingCharacter: (() -> Double)?

    private let microphone = Microphone()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tracker: VoiceTracker?
    private var contextualWords: [String] = []
    /// iOS26+ 新听写管道后端；为 nil 时走老 SFSpeechRecognizer 兜底。
    private var altBackend: SpeechBackend?
    private var listeningSince: Date?
    private var configurationObserver: NSObjectProtocol?
    /// 每次 start/stop/换任务自增，作废迟到的旧回调。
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

    /// 开始监听 `text`（提词文稿纯文本）。
    func start(text: String) async {
        guard !isListening else { return }
        scriptText = text
        generation += 1
        let current = generation

        if tracker?.text != text {
            tracker = VoiceTracker(text: text)
            contextualWords = VoiceTracker.distinctiveWords(in: text)
        }

        guard await Self.requestPermissions() else {
            status = .unavailable("请在设置中允许麦克风与语音识别")
            lastError = "语音/麦克风权限未开启"
            return
        }
        guard current == generation else { return }

        // 优先 iOS26 新听写管道（DictationTranscriber，与系统听写同模型且支持台本词表）；
        // 不可用或启动失败时回退老 SFSpeechRecognizer 本机识别。
        var useNew = false
        if #available(iOS 26.0, *) {
            do {
                let backend = try await Self.makeNewBackend(
                    words: contextualWords,
                    onResult: { [weak self] piece in
                        Task { @MainActor in self?.heardText(piece) }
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

        // 相机等其他 App 抢占音频会话后，引擎被系统停掉时自动重启。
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
        }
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

    /// 回到文稿开头：下次匹配从开头找。
    func restart() { tracker?.reset() }

    // MARK: - 识别

    private let audioTarget = AudioTarget()

    /// 一个识别任务结束（一句话说完）后再开一个，保持持续监听。
    private func beginRecognition() {
        guard isListening, let recognizer else { return }
        generation += 1
        let current = generation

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
                let words = result?.bestTranscription.segments.map(\.substring) ?? []
                let isOver = (result?.isFinal ?? false) || error != nil
                if !words.isEmpty { self.heard(words) }
                if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                    self.recognizedText = text
                }
                if isOver {
                    self.task = nil
                    self.request?.endAudio()
                    self.beginRecognition()
                }
            }
        }
    }

    private func heard(_ words: [String]) {
        guard var tracker else { return }
        if let reading = readingCharacter?() { tracker.sync(toCharacter: reading) }
        if let character = tracker.advance(heard: words) {
            onProgress?(character)
        }
        self.tracker = tracker
    }

    /// 新管道回流的整段文本：切成词/字后交给同一套 VoiceTracker 对齐。
    private func heardText(_ text: String) {
        let tokens = Self.tokens(from: text)
        guard !tokens.isEmpty else { return }
        recognizedText = text
        heard(tokens)
    }

    /// 新管道运行中出错：记录原因，不在这里擅自再起第二个识别引擎。
    private func handleNewBackendFailure(_ error: Error) {
        guard isListening else { return }
        lastError = "新识别引擎中断：\(error.localizedDescription)"
    }

    /// 按空白与标点切段；中文等无空格语言逐字展开，英文/数字整段保留。
    private static func tokens(from text: String) -> [String] {
        var result: [String] = []
        for seg in text.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }) {
            let s = String(seg)
            if s.contains(where: isCJK) {
                for ch in s where ch.isLetter || ch.isNumber { result.append(String(ch)) }
            } else {
                result.append(s)
            }
        }
        return result
    }

    private static func isCJK(_ ch: Character) -> Bool {
        guard let u = ch.unicodeScalars.first else { return false }
        return (u.value >= 0x4E00 && u.value <= 0x9FFF)
            || (u.value >= 0x3400 && u.value <= 0x4DBF)
            || (u.value >= 0xF900 && u.value <= 0xFAFF)
    }

    @available(iOS 26.0, *)
    private static func makeNewBackend(
        words: [String],
        onResult: @escaping (String) -> Void,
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
            // 词表约束挂不上不致命，继续用无词表模式。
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
        backend.onResult = onResult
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

    /// 按文稿语言与简繁文字选本机识别器：优先系统偏好语言和地区，避免简稿被繁体识别器带偏。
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

    /// 语言对应的文字体系，如 zh-Hans；粤语/吴语按中文计。
    private static func writing(of language: Locale.Language) -> String {
        let full = Locale.Language(identifier: language.maximalIdentifier)
        var code = full.languageCode?.identifier ?? ""
        if code == "yue" || code == "wuu" { code = "zh" }
        return "\(code)-\(full.script?.identifier ?? "")"
    }
}

// MARK: - 音频引擎（独立串行队列）

/// 音频会话与引擎一次只在自己的队列上操作，避免卡住主线程；start 总排在 stop 之后。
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

/// 主线程设置 request / 后端，音频线程读取。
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

// MARK: - 词级匹配（对照 CueCard VoiceTracker）

/// 在文稿里定位刚听到的词：从当前位置前后一小段范围内按顺序匹配，
/// 允许漏词、听错、读错；后退或大幅前进需要更多词吻合，避免常见词把文稿带偏。
struct VoiceTracker {
    let text: String
    private let words: [(word: String, range: NSRange)]
    private var current = -1

    init(text: String) {
        self.text = text
        var words: [(String, NSRange)] = []
        let string = text as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byWords) { word, range, _, _ in
            guard let word else { return }
            let normalized = Self.normalized(word)
            if !normalized.isEmpty { words.append((normalized, range)) }
        }
        self.words = words
    }

    var progress: Double {
        words.isEmpty ? 0 : Double(current + 1) / Double(words.count)
    }

    mutating func reset() { current = -1 }

    /// 阅读行被手动拖动后，从该行所在词继续。
    mutating func sync(toCharacter character: Double) {
        let expected = characterAfterCurrent
        guard abs(expected - character) > 2 else { return }
        current = words.lastIndex { Double($0.range.location) < character } ?? -1
    }

    private var characterAfterCurrent: Double {
        if current + 1 < words.count { return Double(words[current + 1].range.location) }
        guard let last = words.last else { return 0 }
        return Double(NSMaxRange(last.range))
    }

    /// 匹配最近听到的词；若语音有推进，返回要带到阅读行的字符位置。
    mutating func advance(heard: [String]) -> Double? {
        let tail = heard.suffix(8).map(Self.normalized).filter { !$0.isEmpty }
        guard !tail.isEmpty, !words.isEmpty else { return nil }

        let low = max(0, current - 12)
        let high = min(words.count - 1, current + 60)
        guard low <= high else { return nil }

        var best: (index: Int, score: Int)?
        for end in low...high where Self.matches(words[end].word, tail[tail.count - 1]) {
            let start = max(0, end - tail.count - 3)
            let score = Self.agreement(tail, Array(words[start...end].map(\.word)))
            let needed = end < current || end > current + 20
                ? min(4, tail.count)
                : min(3, tail.count)
            guard score >= needed else { continue }
            if let previous = best {
                let closer = abs(end - (current + 1)) < abs(previous.index - (current + 1))
                guard score > previous.score || (score == previous.score && closer) else { continue }
            }
            best = (end, score)
        }

        guard let best, tail.count >= 3 || best.index <= current + 3 else { return nil }
        guard best.index != current else { return nil }
        current = best.index
        return characterAfterCurrent
    }

    private static func agreement(_ heard: [String], _ script: [String]) -> Int {
        var previous = [Int](repeating: 0, count: script.count + 1)
        for word in heard {
            var row = [Int](repeating: 0, count: script.count + 1)
            for j in 1...script.count {
                row[j] = matches(script[j - 1], word) ? previous[j - 1] + 1 : max(previous[j], row[j - 1])
            }
            previous = row
        }
        return previous.last ?? 0
    }

    private static func matches(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 4, b.count >= 4 else { return false }
        if a.hasPrefix(b) || b.hasPrefix(a) { return true }
        return a.count == b.count && zip(a, b).filter { $0 != $1 }.count <= 1
    }

    private static func normalized(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .filter { $0.isLetter || $0.isNumber }
    }

    /// 告诉识别器优先留意文稿里较长、较生僻的词（如人名），减少误听。
    static func distinctiveWords(in text: String) -> [String] {
        var counts: [String: Int] = [:]
        (text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: (text as NSString).length),
                                              options: .byWords) { word, _, _, _ in
            guard let word, word.count >= 5 else { return }
            counts[word, default: 0] += 1
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }
            .prefix(100).map(\.key)
    }
}

/// 新听写后端启动失败原因。
private enum NewBackendError: Error {
    case unsupportedLocale
}
