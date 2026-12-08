import XCTest
@testable import SiteLockCore

final class FreeUnblockTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let day: TimeInterval = 24 * 3600

    private func state(allowance: Int) throws -> BlockState {
        var s = BlockState(domains: ["linkedin.com", "x.com"])
        try s.setAllowance("linkedin.com", perWeek: allowance)
        return s
    }

    func testThreeAWeekThenNoneUntilTheOldestIsSevenDaysOld() throws {
        var s = try state(allowance: 3)
        for i in 0..<3 {
            let now = t0 + Double(i) * day
            XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: now), 3 - i)
            try s.freeUnblock("linkedin.com", minutes: 15, now: now)
            XCTAssertEqual(s.effectiveBlocked(now: now), ["x.com"])
        }
        let later = t0 + 3 * day
        XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: later), 0)
        XCTAssertThrowsError(try s.freeUnblock("linkedin.com", minutes: 15, now: later)) {
            XCTAssertEqual($0 as? BlockStateError, .freeUnblocksUsedUp("linkedin.com", 3))
        }
        // The first use is 7 days old: one is back.
        XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: t0 + 7 * day + 1), 1)
        XCTAssertNoThrow(try s.freeUnblock("linkedin.com", minutes: 15, now: t0 + 7 * day + 1))
        XCTAssertEqual(s.freeUses["linkedin.com"]?.count, 3, "uses older than 7 days are dropped")
    }

    func testSettingTheClockBackGivesNoneBack() throws {
        var s = try state(allowance: 1)
        try s.freeUnblock("linkedin.com", minutes: 5, now: t0)
        XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: t0 - 30 * day), 0)
    }

    func testValidation() throws {
        var s = try state(allowance: 2)
        XCTAssertThrowsError(try s.freeUnblock("x.com", minutes: 5, now: t0)) {
            XCTAssertEqual($0 as? BlockStateError, .noFreeUnblocks("x.com"))
        }
        XCTAssertThrowsError(try s.freeUnblock("nope.com", minutes: 5, now: t0)) {
            XCTAssertEqual($0 as? BlockStateError, .notInList("nope.com"))
        }
        XCTAssertThrowsError(try s.freeUnblock("linkedin.com", minutes: 0, now: t0))
        XCTAssertThrowsError(try s.freeUnblock("linkedin.com", minutes: BlockState.maxFreeUnblockMinutes + 1, now: t0)) {
            XCTAssertEqual($0 as? BlockStateError, .invalidFreeDuration(BlockState.maxFreeUnblockMinutes + 1))
        }
        try s.freeUnblock("linkedin.com", minutes: BlockState.maxFreeUnblockMinutes, now: t0)
        XCTAssertThrowsError(try s.freeUnblock("linkedin.com", minutes: 5, now: t0 + 60)) {
            XCTAssertEqual($0 as? BlockStateError, .alreadyUnblocked("linkedin.com"))
        }
        XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: t0 + 60), 1, "a refused unblock uses none")
        XCTAssertThrowsError(try s.setAllowance("linkedin.com", perWeek: -1))
        XCTAssertThrowsError(try s.setAllowance("linkedin.com", perWeek: BlockState.maxFreeUnblocksPerWeek + 1))
        XCTAssertThrowsError(try s.setAllowance("nope.com", perWeek: 1))
    }

    func testAllowanceFollowsEditsAndGoesWithRemoval() throws {
        var s = try state(allowance: 2)
        try s.rename("linkedin.com", to: "www.linkedin.com")
        XCTAssertEqual(s.activeProfile.allowances, ["www.linkedin.com": 2])
        try s.setAllowance("www.linkedin.com", perWeek: 0)
        XCTAssertEqual(s.activeProfile.allowances, [:])
        try s.setAllowance("www.linkedin.com", perWeek: 1)
        try s.remove("www.linkedin.com")
        XCTAssertEqual(s.activeProfile.allowances, [:])
    }

    func testEachSiteHasItsOwnLongestFreeUnblock() throws {
        var s = BlockState(domains: ["instagram.com", "youtube.com"])
        try s.setAllowance("instagram.com", perWeek: 3, minutes: 15)
        try s.setAllowance("youtube.com", perWeek: 2)
        XCTAssertEqual(s.activeProfile.freeUnblockLimit("instagram.com"), 15)
        XCTAssertEqual(s.activeProfile.freeUnblockLimit("youtube.com"), BlockState.maxFreeUnblockMinutes)
        XCTAssertThrowsError(try s.freeUnblock("instagram.com", minutes: 16, now: t0)) {
            XCTAssertEqual($0 as? BlockStateError, .freeDurationOverLimit("instagram.com", 15))
        }
        XCTAssertEqual(s.freeUnblocksLeft("instagram.com", now: t0), 3, "a refused unblock uses none")
        try s.freeUnblock("instagram.com", minutes: 15, now: t0)
        try s.freeUnblock("youtube.com", minutes: 60, now: t0)
        XCTAssertThrowsError(try s.setAllowance("instagram.com", perWeek: 3, minutes: 0))
        XCTAssertThrowsError(try s.setAllowance("instagram.com", perWeek: 3, minutes: BlockState.maxFreeUnblockMinutes + 1))
    }

    func testLongestFreeUnblockFollowsEditsCopiesAndRemoval() throws {
        var s = BlockState(domains: ["instagram.com"])
        try s.setAllowance("instagram.com", perWeek: 3, minutes: 15)
        try s.rename("instagram.com", to: "www.instagram.com")
        XCTAssertEqual(s.activeProfile.freeMinutes, ["www.instagram.com": 15])
        let other = try s.addProfile(name: "Other", details: "", color: "teal")
        try s.copyList(from: Profile.defaultID, to: other)
        XCTAssertEqual(s.profile(other)?.freeMinutes, ["www.instagram.com": 15])
        try s.setAllowance("www.instagram.com", perWeek: 0, minutes: 15)
        XCTAssertEqual(s.activeProfile.freeMinutes, [:], "no free unblocks, no length")
        try s.setAllowance("www.instagram.com", perWeek: 1, minutes: 10)
        try s.remove("www.instagram.com")
        XCTAssertEqual(s.activeProfile.freeMinutes, [:])
    }

    func testProfilesSavedBeforeFreeUnblockLengthsAllowAnHour() throws {
        let json = Data(#"{"domains":[],"unblocks":{},"profiles":[{"id":"p","name":"P","details":"","color":"blue","domains":["a.com"],"allowances":{"a.com":2}}],"activeProfile":"p"}"#.utf8)
        let s = try Wire.decode(BlockState.self, from: json)
        XCTAssertEqual(s.activeProfile.freeMinutes, [:])
        XCTAssertEqual(s.activeProfile.freeUnblockLimit("a.com"), BlockState.maxFreeUnblockMinutes)
    }
}

final class ProfileTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func testOnlyTheActiveProfileIsEnforced() throws {
        var s = BlockState(domains: ["youtube.com", "x.com"])
        let holidays = try s.addProfile(name: "Holidays", details: "More social media", color: "green")
        try s.add("x.com", profile: holidays)
        XCTAssertEqual(s.domains, ["x.com", "youtube.com"], "editing another profile leaves the blocked list alone")
        try s.unblock("youtube.com", minutes: 30, now: t0)
        try s.unblock("x.com", minutes: 30, now: t0)
        try s.activateProfile(holidays)
        XCTAssertEqual(s.activeProfile.name, "Holidays")
        XCTAssertEqual(s.domains, ["x.com"])
        XCTAssertEqual(Array(s.unblocks.keys), ["x.com"], "unblocks of sites the new profile lacks end")
        XCTAssertThrowsError(try s.activateProfile("missing")) { XCTAssertEqual($0 as? BlockStateError, .profileNotFound) }
    }

    func testFreeUnblocksComeFromTheActiveProfile() throws {
        var s = BlockState(domains: ["linkedin.com"])
        let holidays = try s.addProfile(name: "Holidays", details: "", color: "green")
        try s.copyList(from: Profile.defaultID, to: holidays)
        try s.setAllowance("linkedin.com", perWeek: 5, profile: holidays)
        XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: t0), 0)
        try s.activateProfile(holidays)
        XCTAssertEqual(s.freeUnblocksLeft("linkedin.com", now: t0), 5)
    }

    func testDescribeValidation() throws {
        var s = BlockState()
        XCTAssertThrowsError(try s.addProfile(name: "  ", details: "", color: "blue")) {
            XCTAssertEqual($0 as? BlockStateError, .invalidProfileName)
        }
        XCTAssertThrowsError(try s.addProfile(name: String(repeating: "a", count: Profile.maxNameLength + 1), details: "", color: "blue"))
        XCTAssertThrowsError(try s.addProfile(name: "Work", details: String(repeating: "a", count: Profile.maxDetailsLength + 1),
                                              color: "blue")) {
            XCTAssertEqual($0 as? BlockStateError, .invalidProfileDetails)
        }
        XCTAssertThrowsError(try s.addProfile(name: "Work", details: "", color: "beige")) {
            XCTAssertEqual($0 as? BlockStateError, .invalidProfileColor("beige"))
        }
        XCTAssertEqual(s.profiles.count, 1)
        try s.editProfile(Profile.defaultID, name: " Work ", details: "Weekdays", color: "red")
        XCTAssertEqual(s.activeProfile.name, "Work")
        XCTAssertEqual(s.activeProfile.details, "Weekdays")
        XCTAssertEqual(s.activeProfile.color, "red")
    }

    func testProfileLimitAndRemoval() throws {
        var s = BlockState()
        var ids: [String] = []
        for i in 1..<BlockState.maxProfiles { ids.append(try s.addProfile(name: "P\(i)", details: "", color: "gray")) }
        XCTAssertThrowsError(try s.addProfile(name: "One more", details: "", color: "gray")) {
            XCTAssertEqual($0 as? BlockStateError, .tooManyProfiles(BlockState.maxProfiles))
        }
        XCTAssertThrowsError(try s.removeProfile(Profile.defaultID)) {
            XCTAssertEqual($0 as? BlockStateError, .cannotRemoveActiveProfile)
        }
        try s.removeProfile(ids[0])
        XCTAssertEqual(s.profiles.count, BlockState.maxProfiles - 1)
    }

    func testCopyListAddsMissingSitesWithTheirAllowances() throws {
        var s = BlockState(domains: ["a.com", "b.com"])
        try s.setAllowance("b.com", perWeek: 3)
        let other = try s.addProfile(name: "Other", details: "", color: "teal")
        try s.add("b.com", profile: other)
        try s.add("c.com", profile: other)
        try s.setAllowance("b.com", perWeek: 1, profile: other)
        XCTAssertEqual(try s.copyList(from: Profile.defaultID, to: other), 1)
        let copied = try XCTUnwrap(s.profile(other))
        XCTAssertEqual(copied.domains, ["a.com", "b.com", "c.com"])
        XCTAssertEqual(copied.allowances, ["b.com": 1], "the target keeps its own allowance")
        XCTAssertThrowsError(try s.copyList(from: "missing", to: other))
    }

    func testRoundTripAndOlderReaders() throws {
        var s = BlockState(domains: ["a.com"])
        let work = try s.addProfile(name: "Work", details: "", color: "red")
        try s.add("w.com", profile: work)
        try s.activateProfile(work)
        try s.setAllowance("w.com", perWeek: 2)
        try s.freeUnblock("w.com", minutes: 5, now: t0)
        let data = try Wire.encode(s)
        XCTAssertEqual(try Wire.decode(BlockState.self, from: data), s)
        // A SiteLock without profiles reads `domains`: the active list.
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["domains"] as? [String], ["w.com"])
    }

    func testUnknownActiveProfileFallsBackToTheFirst() throws {
        let json = Data(#"{"domains":[],"unblocks":{},"profiles":[{"id":"p","name":"P","details":"","color":"blue","domains":["a.com"],"allowances":{}}],"activeProfile":"gone"}"#.utf8)
        let s = try Wire.decode(BlockState.self, from: json)
        XCTAssertEqual(s.activeProfileID, "p")
        XCTAssertEqual(s.domains, ["a.com"])
    }
}

#if canImport(Darwin)
final class LargeStateTests: XCTestCase {
    /// Two full profiles no longer fit the 64 KiB request limit; the app must still read the reply.
    func testAResponseWithTwoFullProfilesIsReadBack() throws {
        var state = BlockState(domains: (0..<BlockState.maxDomains).map { "site-number-\($0).example.com" })
        let other = try state.addProfile(name: "Other", details: "", color: "gray")
        try state.copyList(from: Profile.defaultID, to: other)
        let data = try Wire.encode(Response(ok: true, state: state))
        XCTAssertGreaterThan(data.count, Wire.maxMessageBytes)

        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        let writer = Thread { _ = UnixSocket.writeAll(fds[0], data) }
        writer.start()
        let line = try XCTUnwrap(UnixSocket.readLine(fds[1], maxBytes: Wire.maxResponseBytes))
        XCTAssertEqual(try Wire.decode(Response.self, from: line).state, state)
    }

    func testTheLargestPossibleStateFitsAResponse() throws {
        let host = String(repeating: "a", count: 240)
        var state = BlockState(domains: (0..<BlockState.maxDomains).map { "\($0).\(host).com" })
        for i in 1..<BlockState.maxProfiles {
            let id = try state.addProfile(name: "P\(i)", details: String(repeating: "d", count: Profile.maxDetailsLength),
                                          color: "gray")
            try state.copyList(from: Profile.defaultID, to: id)
        }
        XCTAssertLessThan(try Wire.encode(Response(ok: true, state: state)).count, Wire.maxResponseBytes)
    }
}
#endif

extension FreeUnblockTests {
    func testRenamingKeepsTheUsedFreeUnblocks() throws {
        var s = try state(allowance: 1)
        try s.freeUnblock("linkedin.com", minutes: 5, now: t0)
        try s.reblock("linkedin.com")
        try s.rename("linkedin.com", to: "www.linkedin.com")
        XCTAssertEqual(s.freeUnblocksLeft("www.linkedin.com", now: t0 + 60), 0)
    }

    func testOldUsesOfRemovedSitesAreDropped() throws {
        var s = BlockState(domains: ["a.com", "b.com"])
        try s.setAllowance("a.com", perWeek: 1)
        try s.setAllowance("b.com", perWeek: 1)
        try s.freeUnblock("a.com", minutes: 5, now: t0)
        try s.remove("a.com")
        try s.freeUnblock("b.com", minutes: 5, now: t0 + 8 * day)
        XCTAssertEqual(Array(s.freeUses.keys), ["b.com"])
    }
}

extension ProfileTests {
    func testProfileNamesAreUnique() throws {
        var s = BlockState()
        let work = try s.addProfile(name: "Work", details: "", color: "red")
        XCTAssertThrowsError(try s.addProfile(name: "work", details: "", color: "blue")) {
            XCTAssertEqual($0 as? BlockStateError, .duplicateProfileName("work"))
        }
        XCTAssertThrowsError(try s.editProfile(Profile.defaultID, name: "WORK", details: "", color: "blue"))
        XCTAssertNoThrow(try s.editProfile(work, name: "Work", details: "Weekdays", color: "red"), "keeping its own name")
    }
}
