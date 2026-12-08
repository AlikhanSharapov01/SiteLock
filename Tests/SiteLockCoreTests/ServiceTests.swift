import XCTest
@testable import SiteLockCore

private struct FakeHasher: PasswordHashing {
    func makeRecord(password: String) throws -> PasswordRecord {
        guard password.count >= 6 else { throw PasswordError.tooShort(6) }
        return PasswordRecord(algorithm: "fake", iterations: 1, salt: Data(), hash: Data(password.utf8))
    }

    func verify(password: String, against record: PasswordRecord) throws -> Bool {
        record.hash == Data(password.utf8)
    }
}

private struct DiskFull: Error {}

private final class Harness {
    var savedStates: [BlockState] = []
    var savedPasswords: [PasswordRecord] = []
    var enforceCalls: [(changed: Bool, only: String?)] = []
    var quitCalls: [[String]] = []
    var quitResult: [String] = []
    var failSaves = false
    var uninstalls = 0
    private(set) var service: SiteLockService!

    init(state: BlockState = BlockState(), password: String? = "secret1", passwordUnreadable: Bool = false) {
        var record: PasswordRecord?
        if let password { record = try? FakeHasher().makeRecord(password: password) }
        service = SiteLockService(
            state: state, password: record, passwordUnreadable: passwordUnreadable,
            hasher: FakeHasher(),
            saveState: { [unowned self] s in
                if failSaves { throw DiskFull() }
                savedStates.append(s)
            },
            savePassword: { [unowned self] r in
                if failSaves { throw DiskFull() }
                savedPasswords.append(r)
            },
            enforce: { [unowned self] changed, only in enforceCalls.append((changed, only)) },
            quit: { [unowned self] ids in
                quitCalls.append(ids)
                return quitResult
            },
            uninstall: { [unowned self] in uninstalls += 1 })
    }
}

final class ServiceTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    let pw = "secret1"
    let admin = Client(uid: 501, isAdmin: true)
    let chrome = "com.google.Chrome"

    private func send(_ h: Harness, _ command: Request.Command, domain: String? = nil, minutes: Int? = nil,
                      password: String? = "secret1", now: Date? = nil) -> Response {
        h.service.handle(Request(command, password: password, domain: domain, minutes: minutes), from: admin, now: now ?? t0)
    }

    private func setBrowser(_ h: Harness, _ id: String, enabled: Bool) -> Response {
        var request = Request(.setBrowser, password: pw)
        request.browser = id
        request.enabled = enabled
        return h.service.handle(request, from: admin, now: t0)
    }

    func testHelloBeforeAndAfterSetup() {
        let h = Harness(password: nil)
        let before = send(h, .hello, password: nil)
        XCTAssertTrue(before.ok)
        XCTAssertEqual(before.initialized, false)
        XCTAssertEqual(before.version, SiteLockVersion.current)
        XCTAssertTrue(send(h, .setup, password: "secret1").ok)
        XCTAssertEqual(send(h, .hello, password: nil).initialized, true)
    }

    func testStatusWithoutPasswordShowsOnlyCountsAndActiveUnblocks() {
        let state = BlockState(domains: ["a.com", "b.com", "c.com"],
                               unblocks: ["a.com": t0.addingTimeInterval(60), "b.com": t0.addingTimeInterval(-60)],
                               browsers: [chrome])
        let h = Harness(state: state)
        let r = send(h, .status, password: nil)
        XCTAssertTrue(r.ok)
        XCTAssertNil(r.state)
        var expected = Status(domainCount: 3, browsers: [chrome],
                              unblocks: ["a.com": t0.addingTimeInterval(60)], initialized: true)
        expected.profileName = "Default"
        expected.profileColor = "blue"
        expected.freeUnblocks = [:]
        XCTAssertEqual(r.status, expected)
        XCTAssertEqual(send(Harness(password: nil), .status, password: nil).status?.initialized, false)
        XCTAssertTrue(h.savedStates.isEmpty)
    }

    func testReblockNowWithoutPasswordEnforces() {
        let h = Harness(state: BlockState(domains: ["a.com"], unblocks: ["a.com": t0.addingTimeInterval(600)]))
        let r = send(h, .reblockNow, domain: "a.com", password: nil)
        XCTAssertTrue(r.ok)
        XCTAssertNil(r.state)
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.savedStates[0].unblocks, [:])
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertTrue(h.enforceCalls[0].changed)
    }

    func testReblockNowOfABlockedOrExpiredDomainFailsWithoutSaving() {
        let h = Harness(state: BlockState(domains: ["a.com", "b.com"], unblocks: ["b.com": t0.addingTimeInterval(-1)]))
        XCTAssertFalse(send(h, .reblockNow, domain: "a.com", password: nil).ok)
        XCTAssertFalse(send(h, .reblockNow, domain: "b.com", password: nil).ok)
        XCTAssertFalse(send(h, .reblockNow, domain: "zzz.com", password: nil).ok)
        XCTAssertTrue(h.savedStates.isEmpty)
        XCTAssertTrue(h.enforceCalls.isEmpty)
    }

    func testUnreadablePasswordCountsAsInitializedAndBlocksSetup() {
        let h = Harness(password: nil, passwordUnreadable: true)
        XCTAssertEqual(send(h, .hello, password: nil).initialized, true)
        XCTAssertFalse(send(h, .setup, password: "secret1").ok)
        XCTAssertFalse(send(h, .list).ok)
    }

    func testSetupOnlyOnceAndMinimumLength() {
        let h = Harness(password: nil)
        let short = send(h, .setup, password: "abc")
        XCTAssertFalse(short.ok)
        XCTAssertEqual(short.error, "\(PasswordError.tooShort(6))")
        XCTAssertTrue(h.savedPasswords.isEmpty)
        let ok = send(h, .setup, password: "secret1")
        XCTAssertTrue(ok.ok)
        XCTAssertEqual(ok.initialized, true)
        XCTAssertEqual(h.savedPasswords.count, 1)
        XCTAssertEqual(send(h, .setup, password: "another1").error, "A password is already set")
        XCTAssertEqual(h.savedPasswords.count, 1)
    }

    func testEveryCommandNeedsThePassword() {
        let commands: [Request.Command] = [.list, .add, .remove, .unblock, .reblock, .edit, .setBrowser,
                                           .changePassword, .uninstall, .setAllowance, .saveProfile, .removeProfile,
                                           .activateProfile, .copyList]
        for command in commands {
            let h = Harness(state: BlockState(domains: ["a.com"]))
            XCTAssertEqual(send(h, command, domain: "a.com", minutes: 5, password: nil).error, "Wrong password", "\(command)")
            XCTAssertEqual(send(h, command, domain: "a.com", minutes: 5, password: "nope").error, "Wrong password", "\(command)")
            XCTAssertTrue(h.savedStates.isEmpty)
            XCTAssertTrue(h.savedPasswords.isEmpty)
            XCTAssertTrue(h.enforceCalls.isEmpty)
            XCTAssertEqual(h.uninstalls, 0)
        }
        XCTAssertEqual(send(Harness(password: nil), .list).error, "No password set yet")
    }

    func testLockoutAfterFiveWrongPasswordsAndSuccessResets() {
        let h = Harness()
        for _ in 0..<4 { XCTAssertEqual(send(h, .list, password: "bad").error, "Wrong password") }
        XCTAssertTrue(send(h, .list).ok)  // success resets the failure count
        for _ in 0..<5 { XCTAssertEqual(send(h, .list, password: "bad").error, "Wrong password") }
        let locked = send(h, .list)  // even the right password is refused now
        XCTAssertTrue(locked.error?.hasPrefix("Too many wrong passwords") == true)
        XCTAssertTrue(send(h, .list, now: t0.addingTimeInterval(61)).ok)
    }

    func testSetupNeedsAnAdministrator() {
        let h = Harness(password: nil)
        let other = Client(uid: 502, isAdmin: false)
        let refused = h.service.handle(Request(.setup, password: "secret1"), from: other, now: t0)
        XCTAssertEqual(refused.error, "Only an administrator of this Mac can set the SiteLock password.")
        XCTAssertTrue(h.savedPasswords.isEmpty)
        XCTAssertFalse(h.service.hasPassword)
        XCTAssertEqual(h.service.handle(Request(.hello), from: other, now: t0).initialized, false)
        XCTAssertTrue(h.service.handle(Request(.setup, password: "secret1"), from: admin, now: t0).ok)
        XCTAssertEqual(h.savedPasswords.count, 1)
    }

    func testNonAdminCanUseOtherCommandsWithThePassword() {
        let h = Harness()
        let other = Client(uid: 502, isAdmin: false)
        let added = h.service.handle(Request(.add, password: pw, domain: "a.com"), from: other, now: t0)
        XCTAssertEqual(added.state?.domains, ["a.com"])
        XCTAssertTrue(h.service.handle(Request(.changePassword, password: pw, newPassword: "newsecret"),
                                       from: other, now: t0).ok)
        XCTAssertEqual(h.savedPasswords.count, 1)
    }

    func testLockoutIsPerUid() {
        let h = Harness()
        let a = Client(uid: 501, isAdmin: false), b = Client(uid: 502, isAdmin: false)
        for _ in 0..<5 { _ = h.service.handle(Request(.list, password: "bad"), from: a, now: t0) }
        XCTAssertEqual(h.service.handle(Request(.list, password: pw), from: a, now: t0).error,
                       "Too many wrong passwords. Try again in 60 s")
        XCTAssertTrue(h.service.handle(Request(.list, password: pw), from: b, now: t0).ok)
    }

    func testWrongPasswordUninstallDoesNotUninstall() {
        let h = Harness()
        XCTAssertEqual(send(h, .uninstall, password: "nope").error, "Wrong password")
        XCTAssertEqual(h.uninstalls, 0)
    }

    func testTickWithNothingExpiredDoesNotSave() {
        let h = Harness(state: BlockState(domains: ["a.com"]))
        h.service.tick(now: t0)
        h.service.tick(now: t0.addingTimeInterval(2))
        XCTAssertTrue(h.savedStates.isEmpty)
        XCTAssertEqual(h.enforceCalls.count, 2)
        XCTAssertFalse(h.enforceCalls[0].changed)
    }

    func testAddEditRemoveChangeStatePersistAndEnforce() {
        let h = Harness()
        let added = send(h, .add, domain: "https://YouTube.com/watch")
        XCTAssertTrue(added.ok)
        XCTAssertEqual(added.state?.domains, ["youtube.com"])
        XCTAssertEqual(h.savedStates.last?.domains, ["youtube.com"])
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertTrue(h.enforceCalls[0].changed)
        XCTAssertNil(h.enforceCalls[0].only)

        var editRequest = Request(.edit, password: pw, domain: "youtube.com")
        editRequest.newDomain = "x.com"
        let edit = h.service.handle(editRequest, from: admin, now: t0)
        XCTAssertEqual(edit.state?.domains, ["x.com"])
        XCTAssertEqual(h.savedStates.last?.domains, ["x.com"])
        XCTAssertEqual(h.enforceCalls.count, 2)
        XCTAssertTrue(h.enforceCalls[1].changed)

        let removed = send(h, .remove, domain: "x.com")
        XCTAssertEqual(removed.state?.domains, [])
        XCTAssertEqual(h.savedStates.last?.domains, [])
        XCTAssertEqual(h.enforceCalls.count, 3)
    }

    func testListAndFailedCommandsDoNotEnforceOrSave() {
        let h = Harness(state: BlockState(domains: ["a.com"]))
        XCTAssertEqual(send(h, .list).state?.domains, ["a.com"])
        XCTAssertFalse(send(h, .add, domain: "a.com").ok)
        XCTAssertFalse(send(h, .remove, domain: "b.com").ok)
        XCTAssertFalse(send(h, .reblock, domain: "a.com").ok)
        XCTAssertTrue(h.savedStates.isEmpty)
        XCTAssertTrue(h.enforceCalls.isEmpty)
    }

    func testUnblockAndReblockEnforceOnlyWhenEffectiveListChanges() {
        let h = Harness(state: BlockState(domains: ["a.com", "b.com"]))
        let unblocked = send(h, .unblock, domain: "a.com", minutes: 10)
        XCTAssertEqual(unblocked.state?.unblocks["a.com"], t0.addingTimeInterval(600))
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertTrue(h.enforceCalls[0].changed)

        // Extending an unblock saves the new expiry but the effective list stays the same.
        XCTAssertTrue(send(h, .unblock, domain: "a.com", minutes: 20).ok)
        XCTAssertEqual(h.savedStates.count, 2)
        XCTAssertEqual(h.enforceCalls.count, 1)

        let reblocked = send(h, .reblock, domain: "a.com")
        XCTAssertEqual(reblocked.state?.unblocks, [:])
        XCTAssertEqual(h.enforceCalls.count, 2)
        XCTAssertTrue(h.enforceCalls[1].changed)
    }

    func testSetBrowserEnforcesOnlyThatBrowser() {
        let h = Harness()
        let on = setBrowser(h, chrome, enabled: true)
        XCTAssertEqual(on.state?.browsers.contains(chrome), true)
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertTrue(h.enforceCalls[0].changed)
        XCTAssertEqual(h.enforceCalls[0].only, chrome)

        // Already on: nothing changes.
        XCTAssertTrue(setBrowser(h, chrome, enabled: true).ok)
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.enforceCalls.count, 1)

        let off = setBrowser(h, chrome, enabled: false)
        XCTAssertEqual(off.state?.browsers.contains(chrome), false)
        XCTAssertEqual(h.savedStates.count, 2)
        XCTAssertEqual(h.enforceCalls.count, 2)
        XCTAssertFalse(h.enforceCalls[1].changed)
        XCTAssertEqual(h.enforceCalls[1].only, chrome)

        XCTAssertFalse(setBrowser(h, "com.operasoftware.Opera", enabled: true).ok)
        XCTAssertEqual(h.enforceCalls.count, 2)
    }

    func testQuitBrowsersComeFromQuit() {
        let h = Harness()
        h.quitResult = [Browser.firefoxID]
        XCTAssertEqual(send(h, .add, domain: "a.com").quitBrowsers, [Browser.firefoxID])
        XCTAssertEqual(send(h, .list).quitBrowsers, [])
        h.quitResult = [chrome]
        XCTAssertEqual(setBrowser(h, chrome, enabled: true).quitBrowsers, [chrome])
    }

    func testFailingSaveLeavesStateUnchanged() {
        let h = Harness(state: BlockState(domains: ["a.com"]))
        h.failSaves = true
        let response = send(h, .add, domain: "b.com")
        XCTAssertFalse(response.ok)
        XCTAssertNotNil(response.error)
        XCTAssertEqual(h.service.state.domains, ["a.com"])
        XCTAssertFalse(setBrowser(h, chrome, enabled: true).ok)
        XCTAssertEqual(h.service.state.browsers, [Browser.firefoxID])
        XCTAssertTrue(h.enforceCalls.isEmpty)
        h.failSaves = false
        XCTAssertTrue(send(h, .add, domain: "b.com").ok)
        XCTAssertEqual(h.service.state.domains, ["a.com", "b.com"])
    }

    func testChangePasswordReplacesThePassword() {
        let h = Harness()
        let changed = h.service.handle(Request(.changePassword, password: pw, newPassword: "newsecret"), from: admin, now: t0)
        XCTAssertTrue(changed.ok)
        XCTAssertEqual(h.savedPasswords.count, 1)
        XCTAssertEqual(send(h, .list).error, "Wrong password")
        XCTAssertTrue(send(h, .list, password: "newsecret").ok)

        let short = h.service.handle(Request(.changePassword, password: "newsecret", newPassword: "x"), from: admin, now: t0)
        XCTAssertFalse(short.ok)
        XCTAssertTrue(send(h, .list, password: "newsecret").ok)
    }

    func testFailingPasswordSaveKeepsOldPassword() {
        let h = Harness()
        h.failSaves = true
        let response = h.service.handle(Request(.changePassword, password: pw, newPassword: "newsecret"), from: admin, now: t0)
        XCTAssertFalse(response.ok)
        h.failSaves = false
        XCTAssertTrue(send(h, .list).ok)
        XCTAssertEqual(send(h, .list, password: "newsecret").error, "Wrong password")
    }

    func testUninstallRepliesOkAndCallsCallback() {
        let h = Harness()
        let response = send(h, .uninstall)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(h.uninstalls, 1)
    }

    func testTickPrunesExpiredUnblockAndEnforcesChanged() {
        var state = BlockState(domains: ["a.com"])
        try? state.unblock("a.com", minutes: 5, now: t0)
        let h = Harness(state: state)

        h.service.tick(now: t0.addingTimeInterval(60))  // still unblocked: periodic re-check only
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertFalse(h.enforceCalls[0].changed)
        XCTAssertTrue(h.savedStates.isEmpty)

        h.service.tick(now: t0.addingTimeInterval(300))  // expired
        XCTAssertEqual(h.service.state.unblocks, [:])
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.enforceCalls.count, 2)
        XCTAssertTrue(h.enforceCalls[1].changed)
        XCTAssertEqual(h.quitCalls, [[Browser.firefoxID]])

        h.service.tick(now: t0.addingTimeInterval(302))
        XCTAssertEqual(h.enforceCalls.count, 3)
        XCTAssertFalse(h.enforceCalls[2].changed)
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.quitCalls.count, 1)
    }

    func testRestartsEnabledBrowsersOnChange() {
        let safari = "com.apple.Safari"
        let h = Harness(state: BlockState(domains: ["a.com", "b.com"], browsers: [Browser.firefoxID, chrome, safari]))
        let all = [safari, chrome, Browser.firefoxID]

        XCTAssertTrue(send(h, .unblock, domain: "a.com", minutes: 10).ok)
        XCTAssertEqual(h.quitCalls.last, all)
        XCTAssertTrue(send(h, .reblock, domain: "a.com").ok)
        XCTAssertEqual(h.quitCalls.last, all)
        XCTAssertTrue(send(h, .remove, domain: "b.com").ok)
        XCTAssertEqual(h.quitCalls.last, all)
        XCTAssertTrue(send(h, .add, domain: "c.com").ok)
        XCTAssertEqual(h.quitCalls.last, all)
        XCTAssertEqual(h.quitCalls.count, 4)

        h.service.tick(now: t0)
        XCTAssertEqual(h.quitCalls.count, 4)

        XCTAssertTrue(setBrowser(h, chrome, enabled: false).ok)
        XCTAssertEqual(h.quitCalls.last, [chrome])
        XCTAssertTrue(setBrowser(h, Browser.firefoxID, enabled: false).ok)
        XCTAssertEqual(h.quitCalls.last, [Browser.firefoxID])
        XCTAssertTrue(setBrowser(h, chrome, enabled: true).ok)
        XCTAssertEqual(h.quitCalls.last, [chrome])

        // A browser that is off is never restarted.
        XCTAssertTrue(send(h, .add, domain: "d.com").ok)
        XCTAssertEqual(h.quitCalls.last, [safari, chrome])
    }

    private func profileRequest(_ command: Request.Command, profile: String?, password: String? = "secret1") -> Request {
        var request = Request(command, password: password)
        request.profile = profile
        return request
    }

    func testFreeUnblockWithoutPassword() {
        var state = BlockState(domains: ["linkedin.com", "x.com"], browsers: [chrome])
        XCTAssertNoThrow(try state.setAllowance("linkedin.com", perWeek: 1))
        let h = Harness(state: state)
        h.quitResult = [chrome]
        XCTAssertEqual(send(h, .status, password: nil).status?.freeUnblocks, ["linkedin.com": FreeUnblocks(left: 1, perWeek: 1, maxMinutes: 60)])

        let r = send(h, .freeUnblock, domain: "LinkedIn.com", minutes: 20, password: nil)
        XCTAssertTrue(r.ok, r.error ?? "")
        XCTAssertNil(r.state, "no list without the password")
        XCTAssertEqual(r.quitBrowsers, [chrome])
        XCTAssertEqual(h.service.state.effectiveBlocked(now: t0), ["x.com"])
        XCTAssertEqual(h.savedStates.count, 1)
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertEqual(send(h, .status, password: nil).status?.freeUnblocks, ["linkedin.com": FreeUnblocks(left: 0, perWeek: 1, maxMinutes: 60)])

        // Used up (after the unblock ended), or a site without free unblocks: refused, nothing saved.
        h.service.tick(now: t0 + 21 * 60)
        let saved = h.savedStates.count
        XCTAssertFalse(send(h, .freeUnblock, domain: "linkedin.com", minutes: 5, password: nil, now: t0 + 22 * 60).ok)
        XCTAssertFalse(send(h, .freeUnblock, domain: "x.com", minutes: 5, password: nil).ok)
        XCTAssertEqual(h.savedStates.count, saved)
    }

    func testFreeUnblockLengthIsSetWithTheAllowance() {
        let h = Harness(state: BlockState(domains: ["instagram.com"], browsers: [chrome]))
        var request = profileRequest(.setAllowance, profile: nil)
        request.domain = "instagram.com"
        request.count = 3
        request.minutes = 15
        XCTAssertTrue(h.service.handle(request, from: admin, now: t0).ok)
        XCTAssertEqual(send(h, .status, password: nil).status?.freeUnblocks,
                       ["instagram.com": FreeUnblocks(left: 3, perWeek: 3, maxMinutes: 15)])
        let saved = h.savedStates.count
        XCTAssertFalse(send(h, .freeUnblock, domain: "instagram.com", minutes: 30, password: nil).ok)
        XCTAssertEqual(h.savedStates.count, saved, "a refused unblock saves nothing")
        XCTAssertTrue(send(h, .freeUnblock, domain: "instagram.com", minutes: 15, password: nil).ok)
    }

    func testSwitchingProfileAppliesItsListButEditingAnotherDoesNot() throws {
        let h = Harness(state: BlockState(domains: ["a.com"], browsers: [chrome]))
        var create = Request(.saveProfile, password: pw)
        create.name = "Holidays"
        create.details = "Fewer rules"
        create.color = "green"
        XCTAssertTrue(h.service.handle(create, from: admin, now: t0).ok)
        let holidays = try XCTUnwrap(h.service.state.profiles.first { $0.name == "Holidays" }?.id)
        XCTAssertTrue(h.enforceCalls.isEmpty)

        var add = profileRequest(.add, profile: holidays)
        add.domain = "b.com"
        XCTAssertTrue(h.service.handle(add, from: admin, now: t0).ok)
        var importing = profileRequest(.importDomains, profile: holidays)
        importing.domains = ["c.com"]
        XCTAssertTrue(h.service.handle(importing, from: admin, now: t0).ok)
        XCTAssertEqual(h.service.state.profile(holidays)?.domains, ["b.com", "c.com"])
        XCTAssertTrue(h.enforceCalls.isEmpty, "the active list did not change")
        XCTAssertTrue(h.quitCalls.isEmpty)

        XCTAssertTrue(h.service.handle(profileRequest(.activateProfile, profile: holidays), from: admin, now: t0).ok)
        XCTAssertEqual(h.service.state.effectiveBlocked(now: t0), ["b.com", "c.com"])
        XCTAssertEqual(h.enforceCalls.count, 1)
        XCTAssertEqual(h.quitCalls, [[chrome]])

        XCTAssertFalse(h.service.handle(profileRequest(.removeProfile, profile: holidays), from: admin, now: t0).ok)
        XCTAssertTrue(h.service.handle(profileRequest(.removeProfile, profile: Profile.defaultID), from: admin, now: t0).ok)
        XCTAssertEqual(h.service.state.profiles.map(\.name), ["Holidays"])
        var missing = profileRequest(.importDomains, profile: "missing")
        missing.domains = ["d.com"]
        XCTAssertEqual(h.service.handle(missing, from: admin, now: t0).error, "\(BlockStateError.profileNotFound)")
    }
}
