import XCTest
@testable import SiteLockCore

final class ExpiryNoticeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    /// A status whose unblocks end the given number of seconds after `now`.
    private func status(browsers: [String], unblocks: [String: TimeInterval]) -> Status {
        Status(domainCount: 3, browsers: browsers,
               unblocks: unblocks.mapValues { now.addingTimeInterval($0) }, initialized: true)
    }

    func testOneNoticeAMinuteBeforeEachUnblockEnds() {
        let notices = ExpiryNotice.pending(
            for: status(browsers: ["org.mozilla.firefox"], unblocks: ["b.com": 300, "a.com": 90]), now: now)
        XCTAssertEqual(notices.map(\.domain), ["a.com", "b.com"], "soonest first")
        XCTAssertEqual(notices.map(\.fireAt), [now.addingTimeInterval(30), now.addingTimeInterval(240)])
        XCTAssertEqual(notices.first?.title, "a.com is blocked again in 1 minute")
        XCTAssertEqual(notices.first?.body, "Firefox will restart.")
    }

    func testNoNoticeForAnUnblockThatEndsWithinAMinute() {
        let soon = status(browsers: ["org.mozilla.firefox"], unblocks: ["a.com": 60, "b.com": 30, "c.com": 61])
        XCTAssertEqual(ExpiryNotice.pending(for: soon, now: now).map(\.domain), ["c.com"])
    }

    func testSeveralBrowsersAreNotNamed() {
        let two = status(browsers: ["com.google.Chrome", "org.mozilla.firefox"], unblocks: ["a.com": 300])
        XCTAssertEqual(ExpiryNotice.pending(for: two, now: now).map(\.body), ["Your browsers will restart."])
    }

    func testNoNoticeWhileNoBrowserIsOn() {
        XCTAssertEqual(ExpiryNotice.pending(for: status(browsers: [], unblocks: ["a.com": 300]), now: now), [])
        XCTAssertEqual(
            ExpiryNotice.pending(for: status(browsers: ["com.example.Nope"], unblocks: ["a.com": 300]), now: now), [])
    }

    func testUnblocksEndingTogetherAreOrderedByName() {
        let same = status(browsers: ["org.mozilla.firefox"], unblocks: ["b.com": 300, "a.com": 300])
        XCTAssertEqual(ExpiryNotice.pending(for: same, now: now).map(\.domain), ["a.com", "b.com"])
    }
}
