//
//  PromptViewModel.swift
//  提词运行时：滚动、暂停、速度、行导航、跟读对齐
//

import Foundation
import Combine
import SwiftUI

@MainActor
final class PromptViewModel: ObservableObject {
    @Published var lines: [String] = []
    @Published var playing: Bool = false
    @Published var currentLine: Int = 0
    @Published var progress: Double = 0
    @Published var speed: Double
    @Published var mode: PromptMode
    @Published var elapsed: TimeInterval = 0

    private var lineStart: [Int] = []
    private var flat: [Character] = []
    private var match: Int = 0
    /// 当前已读到的文稿字符偏移（去空白后的 flat 索引），供逐字变灰使用。
    private(set) var currentCharIndex: Int = 0
    private var timer: Timer?
    private var lastTick: Date?

    var totalLines: Int { lines.count }
    var currentLineText: String {
        guard lines.indices.contains(currentLine) else { return "" }
        return lines[currentLine]
    }
    var remainingSeconds: Int {
        guard speed > 0, !flat.isEmpty else { return 0 }
        let left = flat.count - Int(progress * Double(flat.count))
        return max(0, Int(ceil(Double(left) / speed)))
    }

    init(script: Script, settings: AppSettings) {
        let raw = script.plainContent
        let split = raw.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        self.lines = split.isEmpty ? [raw] : split
        self.speed = settings.speed
        self.mode = settings.mode
        buildIndex()
    }

    private func buildIndex() {
        flat = []
        lineStart = []
        for line in lines {
            lineStart.append(flat.count)
            flat.append(contentsOf: line.filter { !$0.isWhitespace })
        }
    }

    // MARK: - 播放控制
    func play() {
        guard !playing else { return }
        playing = true
        lastTick = Date()
        startTimer()
    }

    func pause() {
        playing = false
        stopTimer()
    }

    func toggle() { playing ? pause() : play() }

    func restart() {
        currentLine = 0
        currentCharIndex = 0
        progress = 0
        elapsed = 0
        pause()
    }

    func setSpeed(_ value: Double) {
        speed = min(10, max(0.5, value))
    }

    // MARK: - 行导航
    func goLine(_ index: Int) {
        currentLine = min(max(index, 0), totalLines - 1)
        updateProgressFromLine()
    }

    func backLines(_ n: Int) { goLine(currentLine - n) }
    func forwardLines(_ n: Int) { goLine(currentLine + n) }

    private func updateProgressFromLine() {
        guard !flat.isEmpty else { progress = 0; currentCharIndex = 0; return }
        let start = lineStart.indices.contains(currentLine) ? lineStart[currentLine] : 0
        currentCharIndex = start
        progress = Double(start) / Double(flat.count)
    }

    /// 拖动进度条后按比例定位
    func applyProgress(_ value: Double) {
        guard !flat.isEmpty else { return }
        let clamped = min(max(value, 0), 1)
        progress = clamped
        let char = Int((clamped * Double(flat.count)).rounded())
        currentCharIndex = char
        var line = 0
        for (i, start) in lineStart.enumerated() {
            if char >= start { line = i }
        }
        currentLine = line
    }

    /// 语音跟随：按文稿字符偏移定位到对应行（对齐 CueCard characterPosition）
    func goToCharacter(_ offset: Double) {
        guard !flat.isEmpty else { return }
        applyCharPosition(min(max(Int(offset), 0), flat.count))
    }

    /// 当前朗读位置的字符偏移（供语音跟随从手动拖动处接续）
    var currentCharacter: Double {
        Double(currentCharIndex)
    }

    /// 当前行内已读到第几个非空白字符（逐字变灰用）。
    var currentLineReadCount: Int {
        guard lines.indices.contains(currentLine) else { return 0 }
        let start = lineStart[currentLine]
        let nextStart = currentLine + 1 < lineStart.count ? lineStart[currentLine + 1] : flat.count
        let inLine = currentCharIndex - start
        return min(max(inLine, 0), max(nextStart - start, 0))
    }

    // MARK: - 匀速滚动
    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            Task { @MainActor in
                self?.tick()
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard playing else { return }
        let now = Date()
        let dt = lastTick?.timeIntervalSince(now) ?? 0
        lastTick = now
        elapsed += abs(dt)

        if mode == .auto {
            let advance = speed * abs(dt)
            let chars = Int((progress * Double(flat.count)).rounded()) + Int(advance)
            applyCharPosition(chars)
        }
    }

    private func applyCharPosition(_ charIndex: Int) {
        guard !flat.isEmpty else { return }
        let clamped = min(max(charIndex, 0), flat.count)
        currentCharIndex = clamped
        progress = Double(clamped) / Double(flat.count)
        // 反推行号
        var line = 0
        for (i, start) in lineStart.enumerated() {
            if clamped >= start { line = i }
        }
        currentLine = line
        if clamped >= flat.count { pause() }
    }

    // MARK: - 跟读对齐
    func followUpdate(recognized: String) {
        guard mode == .follow, playing else { return }
        let target = Script.stripMarkdown(recognized).filter { !$0.isWhitespace }
        guard !target.isEmpty else { return }
        let chars = Array(target)
        match = 0
        for i in 0..<min(chars.count, flat.count) {
            if chars[i] == flat[i] {
                match = i + 1
            } else {
                break
            }
        }
        applyCharPosition(match)
    }
}
