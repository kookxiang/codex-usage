import Foundation
import CodexUsageCore

enum UsageFormat {
    static func cost(_ estimate: CostEstimate) -> String {
        guard estimate.hasAmount else { return "未计价" }
        let usd = NSDecimalNumber(decimal: estimate.usd).doubleValue.formatted(.number.precision(.fractionLength(2)))
        return "US$ " + usd + (estimate.partial ? "+" : "")
    }

    static func tokens(_ value: Int64) -> String {
        if value >= 100_000_000 { return String(format: "%.1f 亿", Double(value) / 100_000_000).replacingOccurrences(of: ".0 ", with: " ") }
        if value >= 10_000 { return String(format: value >= 1_000_000 ? "%.0f 万" : "%.1f 万", Double(value) / 10_000).replacingOccurrences(of: ".0 ", with: " ") }
        return value.formatted()
    }
    static func countdown(_ date: Date?, now: Date) -> String {
        guard let date else { return "过期时间未知" }
        guard date > now else { return "已到期，等待同步" }
        return "还剩 " + duration(until: date, now: now)
    }
    static func duration(until date: Date, now: Date, showMinutesWithHours: Bool = true) -> String {
        let minutes = Int(date.timeIntervalSince(now) / 60)
        if minutes >= 1440 {
            let hours = minutes % 1440 / 60
            return "\(minutes / 1440) 天" + (hours == 0 ? "" : " \(hours) 小时")
        }
        if minutes >= 60 {
            let rest = showMinutesWithHours ? minutes % 60 : 0
            return "\(minutes / 60) 小时" + (rest == 0 ? "" : " \(rest) 分")
        }
        return minutes > 0 ? "\(minutes) 分钟" : "不到 1 分钟"
    }
    static func deadlineMinute(_ date: Date) -> Date {
        Date(timeIntervalSince1970: ceil(date.timeIntervalSince1970 / 60) * 60)
    }
    static func resetTime(_ signal: ResetSignal, now: Date, relative: Bool = false) -> String? {
        if let start = signal.accountResetAt { return "新周期始于 " + localDate(start) }
        guard let target = signal.targetAt else { return nil }
        let deadline = signal.targetKind == "deadline"
        if relative && target > now {
            return (signal.announced ? "预计 " : "可能在 ") + duration(until: target, now: now) + (deadline ? "内" : "后")
        }
        let time: String
        if deadline {
            time = localDate(deadlineMinute(target)) + " 前"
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
