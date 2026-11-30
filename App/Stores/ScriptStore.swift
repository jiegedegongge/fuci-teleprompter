//
//  ScriptStore.swift
//  稿件本地存储（仅本机，不联网）
//

import Foundation
import Combine

@MainActor
final class ScriptStore: ObservableObject {
    @Published private(set) var scripts: [Script] = []

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("scripts.json")
    }()

    init() {
        load()
        if scripts.isEmpty {
            seedIfEmpty()
        }
    }

    // MARK: - 读取 / 写入
    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        scripts = (try? JSONDecoder().decode([Script].self, from: data)) ?? []
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(scripts) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private func seedIfEmpty() {
        let sample = Script(
            title: "新品开箱口播稿",
            content: """
            今天这台机器我用了整整两周，聊聊真实感受。
            先说结论：如果你每天要处理大量文字，它值得。如果只是刷网页看视频，那完全没必要多花这个钱。
            外观上最直观的变化是重量，比上一代轻了差不多一百五十克。听起来不多，但单手拿着的时候差别很明显。
            """
        )
        scripts = [sample]
        save()
    }

    // MARK: - 排序
    /// 最近使用在前；无最近使用时间按更新时间
    var sorted: [Script] {
        scripts.sorted {
            ($0.lastUsedAt ?? $0.updatedAt) > ($1.lastUsedAt ?? $1.updatedAt)
        }
    }

    var recent: Script? { sorted.first }

    // MARK: - CRUD
    func add(title: String, content: String) -> Script {
        let script = Script(title: title, content: content)
        scripts.insert(script, at: 0)
        save()
        return script
    }

    func update(_ script: Script) {
        guard let idx = scripts.firstIndex(where: { $0.id == script.id }) else { return }
        var copy = script
        copy.updatedAt = Date()
        scripts[idx] = copy
        save()
    }

    func delete(_ script: Script) {
        scripts.removeAll { $0.id == script.id }
        save()
    }

    func markUsed(_ id: UUID) {
        guard let idx = scripts.firstIndex(where: { $0.id == id }) else { return }
        scripts[idx].lastUsedAt = Date()
        save()
    }

    func script(by id: UUID) -> Script? {
        scripts.first { $0.id == id }
    }
}
