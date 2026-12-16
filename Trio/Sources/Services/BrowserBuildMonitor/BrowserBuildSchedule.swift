import Foundation

/// When the browser build monitor may start or re-run a build.
///
/// Builds started by the monitor are kept out of US business hours, defined here as Monday to Friday
/// from 08:00 in New York to 18:00 in Los Angeles (so 08:00 to 21:00 US Eastern). That covers the
/// working day in every mainland US time zone. Weekends are off-hours from the end of Friday's
/// window to 08:00 Eastern on Monday. Both ends follow daylight saving time through the named
/// time zones.
///
/// The reasoning is load spreading, not a documented GitHub rule: hosted macOS runners are a shared
/// pool, and a fleet of phones that all ask for a build at the same moment would make the shortage
/// this monitor is trying to work around worse. Each start time is therefore picked at random within
/// the first hours of the next off-hours window.
enum BrowserBuildSchedule {
    static let businessStartZone = TimeZone(identifier: "America/New_York")!
    static let businessEndZone = TimeZone(identifier: "America/Los_Angeles")!
    static let businessStartHour = 8
    static let businessEndHour = 18

    /// The earliest a scheduled action may run after it is planned.
    static let minimumLead: TimeInterval = 10 * 60
    /// A window shorter than this is skipped in favour of the next one.
    static let minimumUsableWindow: TimeInterval = 60 * 60
    /// Start times are never picked in the last half hour of a window.
    static let windowTailMargin: TimeInterval = 30 * 60
    /// Start times are spread over at most this much of a window, so a weekend does not push a
    /// build back by two days.
    static let maximumSpread: TimeInterval = 8 * 60 * 60

    /// US business-hours intervals for the Eastern calendar days from one day before `date` to
    /// `days` days after it.
    static func businessIntervals(around date: Date, days: Int = 9) -> [DateInterval] {
        var eastern = Calendar(identifier: .gregorian)
        eastern.timeZone = businessStartZone
        var pacific = Calendar(identifier: .gregorian)
        pacific.timeZone = businessEndZone

        let today = eastern.startOfDay(for: date)
        var intervals: [DateInterval] = []
        for offset in -1 ... days {
            guard let day = eastern.date(byAdding: .day, value: offset, to: today) else { continue }
            // 1 is Sunday and 7 is Saturday in the Gregorian calendar.
            let weekday = eastern.component(.weekday, from: day)
            guard (2 ... 6).contains(weekday) else { continue }

            let ymd = eastern.dateComponents([.year, .month, .day], from: day)
            var startComponents = ymd
            startComponents.hour = businessStartHour
            var endComponents = ymd
            endComponents.hour = businessEndHour

            guard let start = eastern.date(from: startComponents),
                  let end = pacific.date(from: endComponents),
                  end > start
            else { continue }
            intervals.append(DateInterval(start: start, end: end))
        }
        return intervals.sorted { $0.start < $1.start }
    }

    static func isBusinessHours(_ date: Date) -> Bool {
        businessIntervals(around: date, days: 1).contains { $0.start <= date && date < $0.end }
    }

    /// The next stretch of off-hours, starting at `date` or later, with at least
    /// `minimumUsableWindow` left in it.
    static func nextOffHoursWindow(startingAt date: Date) -> DateInterval {
        var cursor = date
        for busy in businessIntervals(around: date) {
            if busy.end <= cursor { continue }
            if busy.start > cursor {
                let window = DateInterval(start: cursor, end: busy.start)
                if window.duration >= minimumUsableWindow {
                    return window
                }
            }
            cursor = max(cursor, busy.end)
        }
        // Not reached with nine days of intervals, which always include a weekend.
        return DateInterval(start: cursor, duration: maximumSpread)
    }

    /// A random time in the next off-hours window that starts at least `minimumLead` after `date`.
    static func jitteredStart<G: RandomNumberGenerator>(after date: Date, using generator: inout G) -> Date {
        let window = nextOffHoursWindow(startingAt: date.addingTimeInterval(minimumLead))
        let earliest = window.start
        let latest = min(window.end.addingTimeInterval(-windowTailMargin), earliest.addingTimeInterval(maximumSpread))
        guard latest > earliest else { return earliest }
        let offset = Double.random(in: 0 ..< latest.timeIntervalSince(earliest), using: &generator)
        return earliest.addingTimeInterval(offset)
    }
}

/// A concrete random number generator that wraps any other one.
///
/// The monitor keeps its generator in a stored property so tests can pass a seeded one.
/// Handing that `any RandomNumberGenerator` property straight to the generic, `inout`
/// jitter functions made the Swift compiler crash while generating code (Xcode 27), so
/// the generic functions always get this concrete type instead.
struct BrowserBuildRandomSource: RandomNumberGenerator {
    private var base: any RandomNumberGenerator

    init(_ base: any RandomNumberGenerator) {
        self.base = base
    }

    mutating func next() -> UInt64 {
        base.next()
    }
}
