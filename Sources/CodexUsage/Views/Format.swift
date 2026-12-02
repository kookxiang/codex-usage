import Foundation
import CodexUsageCore

enum UsageFormat {
    static func tokens(_ value: Int64) -> String {
        if value >= 100_000_000 { return String(format: "%.1f 亿", Double(value) / 100_000_000).replacingOccurrences(of: ".0 ", with: " ") }
        if value >= 10_000 { return String(format: value >= 1_000_000 ? "%.0f 万" : "%.1f 万", Double(value) / 10_000).replacingOccurrences(of: ".0 ", with: " ") }
        return value.formatted()
    }
    static func countdown(_ date: Date?, now: Date) -> String {
        guard let date else { return "过期时间未知" }
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        if date <= now { return "已到期，等待同步" }
        if minutes >= 1440 { return "还剩 \(minutes / 1440) 天 \(minutes % 1440 / 60) 小时" }
        if minutes >= 60 { return "还剩 \(minutes / 60) 小时 \(minutes % 60) 分" }
        return "还剩 \(minutes) 分钟"
    }
    static func resetTime(_ signal: ResetSignal, now: Date) -> String? {
        guard let target = signal.targetAt else { return nil }
        let time: String
        if signal.targetKind == "deadline" {
            let nextMinute = ceil(target.timeIntervalSince1970 / 60) * 60
            time = localDate(Date(timeIntervalSince1970: nextMinute)) + " 前"
        } else {
            time = localDate(target)
        }
        if target <= now { return "原定于 " + time }
        return (signal.announced ? "预计 " : "可能在 ") + time
    }
    static func localDate(_ date: Date) -> String { date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(Locale(identifier: "zh_CN"))) }
    static func weekdayTime(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).hour(.twoDigits(amPM: .omitted)).minute().locale(Locale(identifier: "zh_CN")))
    }
    static func day(_ date: Date) -> String { date.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN"))) }
}
