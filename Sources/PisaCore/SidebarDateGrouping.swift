import Foundation

public struct SidebarDateSection: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let meetings: [Meeting]
    public let isCollapsible: Bool

    public init(id: String, title: String, meetings: [Meeting], isCollapsible: Bool) {
        self.id = id
        self.title = title
        self.meetings = meetings
        self.isCollapsible = isCollapsible
    }
}

public enum SidebarDateGrouping {
    private enum Bucket: Hashable {
        case today, yesterday, week, month, olderMonth(year: Int, month: Int)

        var id: String {
            switch self {
            case .today: "today"
            case .yesterday: "yesterday"
            case .week: "this-week"
            case .month: "this-month"
            case let .olderMonth(year, month): "month-\(year)-\(month)"
            }
        }

        var isCollapsible: Bool {
            if case .olderMonth(_, _) = self { return true }
            return false
        }

        func title(calendar: Calendar, currentYear: Int) -> String {
            switch self {
            case .today: return "СЕГОДНЯ"
            case .yesterday: return "ВЧЕРА"
            case .week: return "НА ЭТОЙ НЕДЕЛЕ"
            case .month: return "В ЭТОМ МЕСЯЦЕ"
            case let .olderMonth(year, month):
                var components = DateComponents()
                components.year = year
                components.month = month
                components.day = 1
                let date = calendar.date(from: components) ?? .distantPast
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "ru_RU")
                formatter.calendar = calendar
                formatter.timeZone = calendar.timeZone
                formatter.dateFormat = "LLLL"
                let monthTitle = formatter.string(from: date).uppercased(with: Locale(identifier: "ru_RU"))
                return year == currentYear ? monthTitle : "\(monthTitle) \(year)"
            }
        }
    }

    public static func sections(for meetings: [Meeting], now: Date, calendar: Calendar) -> [SidebarDateSection] {
        var order: [Bucket] = []
        var grouped: [Bucket: [Meeting]] = [:]

        for meeting in meetings {
            let bucket = bucket(for: meeting.date, now: now, calendar: calendar)
            if grouped[bucket] == nil { order.append(bucket) }
            grouped[bucket, default: []].append(meeting)
        }

        return order.compactMap { bucket in
            guard let meetings = grouped[bucket] else { return nil }
            return SidebarDateSection(id: bucket.id, title: bucket.title(calendar: calendar,
                                                                         currentYear: calendar.component(.year, from: now)),
                                      meetings: meetings, isCollapsible: bucket.isCollapsible)
        }
    }

    public static func rowDateLabel(for meeting: Meeting, in section: SidebarDateSection, now: Date,
                                    calendar: Calendar, compact: Bool = false) -> String {
        let date = meeting.date
        if section.id == "today" || section.id == "yesterday" {
            var style = Date.FormatStyle().hour().minute().locale(Locale(identifier: "ru_RU"))
            style.calendar = calendar
            style.timeZone = calendar.timeZone
            return date.formatted(style)
        }
        return meetingDateLabel(date, now: now, calendar: calendar, compact: compact)
    }

    private static func bucket(for date: Date, now: Date, calendar: Calendar) -> Bucket {
        if calendar.isDate(date, inSameDayAs: now) { return .today }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
           calendar.isDate(date, inSameDayAs: yesterday) { return .yesterday }
        if calendar.dateInterval(of: .weekOfYear, for: now)?.contains(date) == true { return .week }

        let dateMonth = calendar.dateComponents([.year, .month], from: date)
        let nowMonth = calendar.dateComponents([.year, .month], from: now)
        if dateMonth.year == nowMonth.year, dateMonth.month == nowMonth.month { return .month }
        return .olderMonth(year: dateMonth.year ?? 0, month: dateMonth.month ?? 0)
    }
}
