//
//  BuildInfo.swift
//  版本信息（CI 编译时由脚本覆盖 commit / buildDate；本地默认占位）。
//

import Foundation

enum BuildInfo {
    /// 版本号（取自 Info.plist CFBundleShortVersionString）
    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    /// Build 号（取自 Info.plist CFBundleVersion）
    static var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    /// 提交短号（CI 注入）
    static let commit: String = "local"

    /// 构建时间（UTC，CI 注入）
    static let buildDate: String = "local"
}
