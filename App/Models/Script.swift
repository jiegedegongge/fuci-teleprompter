//
//  Script.swift
//  浮词提词器
//

import Foundation

/// 一篇口播稿件
struct Script: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var content: String
    var createdAt: Date
    var updatedAt: Date
    var lastUsedAt: Date?

    init(
        id: UUID = UUID(),
        title: String,
        content: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
    }

    /// 正文字数（去掉空白与换行）
    var characterCount: Int {
        content.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
    }

    /// 按给定语速（字/秒）估算朗读秒数
    func estimatedSeconds(wordsPerSecond: Double) -> Int {
        guard wordsPerSecond > 0 else { return 0 }
        return Int(ceil(Double(characterCount) / wordsPerSecond))
    }

    /// 摘要（列表预览）
    var preview: String {
        let cleaned = content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(60))
    }

    /// 去掉 Markdown 标记后的纯正文
    var plainContent: String {
        Self.stripMarkdown(content)
    }

    static func stripMarkdown(_ text: String) -> String {
        var out = text
        // 标题 # 、列表 - * 、引用 > 、加粗/斜体/行内代码符号
        let patterns = [
            "^#{1,6}\\s*", "^\\s*>\\s*", "^\\s*[-*+]\\s+", "^\\s*\\d+[.)]\\s+",
            "\\*\\*", "\\*", "`", "\\[", "\\]", "\\(#.*?\\)",
        ]
        for p in patterns {
            out = out.replacingOccurrences(of: p, with: "", options: .regularExpression)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Character {
    /// 是否为需要朗读 / 计入进度与变灰的字符。
    /// 空白、换行、中英文标点及 Markdown 标记符号一律不计入。
    var isSpokenChar: Bool {
        if self.isWhitespace || self.isNewline { return false }
        let punctuation: Set<Character> = Set(
            "，。、：；？！“”‘’（）【】《》〈〉—…·～·" +
            ",.!?;:'\"()[]{}<>-/#*_~|`"
        )
        return !punctuation.contains(self)
    }
}

// MARK: - 提词渲染与语音对齐共用的坐标系

extension Script {
    /// 朗读行切分：提词视图、进度索引、语音对齐三方必须调用同一个函数，
    /// 否则「原始文本位置」与「去空白后的朗读字符位置」会错位，
    /// 表现为没读的字提前变灰、读到一半自动暂停、识别位置反复回跳。
    static func spokenLines(in text: String) -> [String] {
        let split = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return split.isEmpty ? [text] : split
    }

    /// 朗读字符流：与 PromptViewModel.flat 逐字变灰使用的索引严格一致。
    static func spokenCharacters(in text: String) -> [Character] {
        spokenLines(in: text).flatMap { $0.filter { $0.isSpokenChar } }
    }
}
