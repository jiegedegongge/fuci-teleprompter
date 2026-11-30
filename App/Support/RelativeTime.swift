//
//  RelativeTime.swift
//

import Foundation

extension Date {
    /// 相对描述：几分钟前 / 几小时前 / 几天前
    func relativeDescription() -> String {
        let interval = Date().timeIntervalSince(self)
        if interval < 60 { return "刚刚" }
        if interval < 3600 { return "\(Int(interval / 60)) 分钟前" }
        if interval < 86400 { return "\(Int(interval / 3600)) 小时前" }
        if interval < 86400 * 7 { return "\(Int(interval / 86400)) 天前" }
        let f = DateFormatter()
        f.dateFormat = "yyyy/M/d"
        return f.string(from: self)
    }
}
