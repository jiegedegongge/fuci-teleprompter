//
//  SettingsStore.swift
//  设置本地持久化（宽松解码：旧版本残留数据里某个枚举非法时，
//  只回退对应字段为默认值，不把整组设置顶回默认）。
//

import Foundation
import Combine

@MainActor
final class SettingsStore: ObservableObject {
    @Published var settings: AppSettings {
        didSet { persist() }
    }

    private static let key = "fuci.settings.v1"

    init() {
        settings = Self.load()
    }

    private static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key) else { return AppSettings() }

        // 优先整体解码成功
        if let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            return decoded
        }

        // 整体失败：逐字段宽松回填，非法枚举/缺失字段用默认值
        guard let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return AppSettings()
        }
        var s = AppSettings()
        if let raw = dict["mode"] as? String, let v = PromptMode(rawValue: raw) { s.mode = v }
        if let v = dict["speed"] as? Double { s.speed = v }
        if let v = dict["fontSize"] as? Double { s.fontSize = CGFloat(v) }
        if let raw = dict["scheme"] as? String, let v = PromptScheme(rawValue: raw) { s.scheme = v }
        if let raw = dict["spacing"] as? String, let v = LineSpacing(rawValue: raw) { s.spacing = v }
        if let raw = dict["align"] as? String, let v = TextAlign(rawValue: raw) { s.align = v }
        if let raw = dict["mirror"] as? String, let v = Mirror(rawValue: raw) { s.mirror = v }
        if let raw = dict["guide"] as? String, let v = GuideStyle(rawValue: raw) { s.guide = v }
        if let v = dict["guidePosition"] as? Double { s.guidePosition = v }
        if let raw = dict["countdown"] as? String, let v = Countdown(rawValue: raw) { s.countdown = v }
        if let raw = dict["ratio"] as? String, let v = FloatRatio(rawValue: raw) { s.ratio = v }
        return s
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }
}
