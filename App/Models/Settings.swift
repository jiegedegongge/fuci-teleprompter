//
//  Settings.swift
//  浮词提词器
//

import Foundation
import SwiftUI

enum PromptMode: String, Codable, CaseIterable {
    case follow      // 语音跟读
    case auto        // 匀速滚动

    var title: String {
        switch self {
        case .follow: return "语音跟读"
        case .auto: return "匀速滚动"
        }
    }
}

enum PromptScheme: String, Codable, CaseIterable {
    case blackWhite     // 黑底白字
    case blackYellow    // 黑底黄字
    case transparentWhite // 透明底白字
    case whiteBlack     // 白底黑字

    var title: String {
        switch self {
        case .blackWhite: return "黑底白字"
        case .blackYellow: return "黑底黄字"
        case .transparentWhite: return "透明底白字"
        case .whiteBlack: return "白底黑字"
        }
    }

    var background: Color {
        switch self {
        case .blackWhite, .blackYellow: return .black
        case .transparentWhite: return Color.black.opacity(0.35)
        case .whiteBlack: return .white
        }
    }

    var textColor: Color {
        switch self {
        case .blackWhite, .transparentWhite: return .white
        case .blackYellow: return .yellow
        case .whiteBlack: return .black
        }
    }

    var highlightColor: Color {
        switch self {
        case .blackWhite: return Color.white.opacity(0.18)
        case .blackYellow: return Color.yellow.opacity(0.22)
        case .transparentWhite: return Color.white.opacity(0.18)
        case .whiteBlack: return Color.black.opacity(0.10)
        }
    }

    var accent: Color { .yellow }
}

enum LineSpacing: String, Codable, CaseIterable {
    case compact, standard, relaxed
    var title: String {
        switch self {
        case .compact: return "紧凑"
        case .standard: return "标准"
        case .relaxed: return "宽松"
        }
    }
    var multiplier: CGFloat {
        switch self {
        case .compact: return 1.25
        case .standard: return 1.55
        case .relaxed: return 1.9
        }
    }
}

enum TextAlign: String, Codable, CaseIterable {
    case leading, center, trailing
    var title: String {
        switch self {
        case .leading: return "靠左"
        case .center: return "居中"
        case .trailing: return "靠右"
        }
    }
    var alignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

enum Mirror: String, Codable, CaseIterable {
    case off, horizontal, vertical, both
    var title: String {
        switch self {
        case .off: return "关"
        case .horizontal: return "水平"
        case .vertical: return "垂直"
        case .both: return "双向"
        }
    }
}

enum GuideStyle: String, Codable, CaseIterable {
    case off, highlight, triangle, both
    var title: String {
        switch self {
        case .off: return "关"
        case .highlight: return "高亮行"
        case .triangle: return "三角"
        case .both: return "两者"
        }
    }
}

enum FloatRatio: String, Codable, CaseIterable {
    case r16_9, r9_16, r1_1
    var title: String {
        switch self {
        case .r16_9: return "横 16:9"
        case .r9_16: return "竖 9:16"
        case .r1_1: return "方 1:1"
        }
    }
    var ratio: CGFloat {
        switch self {
        case .r16_9: return 16.0/9.0
        case .r9_16: return 9.0/16.0
        case .r1_1: return 1.0
        }
    }
}

enum Countdown: String, Codable, CaseIterable {
    case manual, s3, s5, s10
    var title: String {
        switch self {
        case .manual: return "手动"
        case .s3: return "3 秒"
        case .s5: return "5 秒"
        case .s10: return "10 秒"
        }
    }
    var seconds: Int? {
        switch self {
        case .manual: return nil
        case .s3: return 3
        case .s5: return 5
        case .s10: return 10
        }
    }
}

/// 全局可持久化设置
struct AppSettings: Codable, Equatable {
    var mode: PromptMode = .auto
    var speed: Double = 5.0          // 字/秒（匀速）
    var fontSize: CGFloat = 28
    var scheme: PromptScheme = .blackWhite
    var spacing: LineSpacing = .standard
    var align: TextAlign = .center
    var mirror: Mirror = .off
    var guide: GuideStyle = .highlight
    var guidePosition: Double = 0.5  // 0 上 ~ 1 下
    var countdown: Countdown = .s5
    var ratio: FloatRatio = .r16_9

    enum CodingKeys: String, CodingKey {
        case mode, speed, fontSize, scheme, spacing, align, mirror, guide,
             guidePosition, countdown, ratio
    }
}
