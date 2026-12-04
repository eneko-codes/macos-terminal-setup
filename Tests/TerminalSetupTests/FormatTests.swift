import Foundation
import Testing

@testable import TerminalKit

struct FormatTests {
    @Test(arguments: [
        (UInt64(0), "0 B"), (999, "999 B"), (1000, "1 kB"), (99_940, "99.9 kB"),
        // Rounds up to a figure that belongs to the next unit.
        (99_950, "100 kB"), (999_949, "1 MB"), (999_960, "1 MB"),
        (250_000_000_000, "250 GB"), (UInt64.max, "18447 PB"),
    ] as [(UInt64, String)])
    func bytesCountInPowersOfAThousand(count: UInt64, text: String) {
        #expect(Format.bytes(count) == text)
    }

    @Test(arguments: [
        (UInt64(8) << 30, "8 GB"), (10_200_547_328, "9.5 GB"), (1023, "1023 B"), (1024, "1 KB"),
        (1_048_535, "1 MB"),
    ] as [(UInt64, String)])
    func memoryCountsInPowersOf1024(count: UInt64, text: String) {
        #expect(Format.memory(count) == text)
    }

    @Test(arguments: [
        (0.0, "0s"), (0.9, "0s"), (-5, "0s"), (.nan, "0s"), (.infinity, "0s"), (59, "59s"), (60, "1m"),
        (1980, "33m"), (3601, "1h"), (3660, "1h 1m"), (1_177_200, "13d 15h"), (1e300, "11574074074d 1h"),
    ] as [(Double, String)])
    func durationShowsTheLargestUnitAndTheOneBelowIt(interval: Double, text: String) {
        #expect(Format.duration(interval) == text)
    }

    @Test func datesFollowTheTimeZoneTheyAreShownIn() throws {
        // 2027-01-15 05:00 UTC: still the 14th in Los Angeles.
        let moment = Date(timeIntervalSince1970: 1_799_989_200)
        #expect(Format.moment(moment, in: try #require(TimeZone(identifier: "UTC"))) == "2027-01-15 05:00")
        #expect(Format.day(moment, in: try #require(TimeZone(identifier: "America/Los_Angeles"))) == "2027-01-14")
        #expect(Format.moment(moment, in: try #require(TimeZone(identifier: "Pacific/Kiritimati"))) == "2027-01-15 19:00")
    }

    @Test func pairNamesTheUnitOnceWhenBothSidesShareIt() {
        #expect(Format.pair(10_200_547_328, 32 << 30, Format.memory) == "9.5 / 32 GB")
        #expect(Format.pair(900_000_000, 1_200_000_000, Format.bytes) == "900 MB / 1.2 GB")
        #expect(Format.pair(0, 0, Format.bytes) == "0 / 0 B")
    }

    @Test func percentRoundsAndSurvivesAnEmptyWhole() {
        #expect(Format.percent(4100, of: 5000) == "82%")
        #expect(Format.percent(1, of: 0) == "0%")
        #expect(Format.percent(.nan, of: 1) == "0%")
    }

    @Test func pluralPicksTheFormByCount() {
        #expect(Format.plural(1, "core") == "1 core")
        #expect(Format.plural(0, "core") == "0 cores")
        #expect(Format.plural(2, "stash", "stashes") == "2 stashes")
    }

    @Test func clippingEndsWithAnEllipsisOnlyWhenSomethingWasCut() {
        #expect("abcdef".clipped(to: 4) == "abc…")
        #expect("abcdef".clipped(to: 6) == "abcdef")
        #expect("abcdef".clipped(to: 1) == "…")
        // No width: output that is not a terminal is never cut.
        #expect("abcdef".clipped(to: 0) == "abcdef")
    }

    @Test func processorUseSurvivesCountersThatWrapped() {
        let before: Machine.Ticks = (UInt32.max - 9, 100)
        let after: Machine.Ticks = (10, 120)
        #expect(Machine.busyShare(before: before, after: after) == 0.5)
        #expect(Machine.busyShare(before: after, after: after) == nil)
    }

    @Test(arguments: [
        ([UInt8]([255, 255, 255, 0]), 24), ([255, 255, 240, 0], 20), ([0, 0, 0, 0], 0), ([255, 255, 255, 255], 32),
        ([UInt8](repeating: 255, count: 8) + [UInt8](repeating: 0, count: 8), 64), ([UInt8](repeating: 255, count: 16), 128),
    ] as [([UInt8], Int)])
    func prefixLengthCountsTheLeadingOnesOfAMask(mask: [UInt8], length: Int) {
        #expect(Network.prefixLength(mask: mask) == length)
    }
}
