import Foundation

/// Password hashing as the service needs it. The daemon passes an adapter over `PasswordHasher`
/// (CommonCrypto, macOS only); tests pass a fake.
public protocol PasswordHashing {
    func makeRecord(password: String) throws -> PasswordRecord
    func verify(password: String, against record: PasswordRecord) throws -> Bool
}

/// Who is talking to the daemon: the uid of the socket peer and whether it is an administrator
/// of the Mac (the daemon only determines that for `setup`).
public struct Client: Equatable, Sendable {
    public var uid: UInt32
    public var isAdmin: Bool

    public init(uid: UInt32, isAdmin: Bool) {
        self.uid = uid
        self.isAdmin = isAdmin
    }
}

/// The daemon's request handling and periodic work, free of sockets, files, browsers and
/// timers: all of those are injected. Not thread-safe; the caller serializes every call.
public final class SiteLockService {
    /// Applies the state in the browsers. `onlyBrowser` limits it to one browser; together with
    /// `changed == false` it means that browser was just switched off.
    public typealias Enforce = (_ changed: Bool, _ onlyBrowser: String?) -> Void
    /// Quits the given browsers (and reopens them); returns the bundle ids that were running.
    public typealias Quit = (_ bundleIDs: [String]) -> [String]

    public private(set) var state: BlockState
    private var password: PasswordRecord?
    /// auth.json exists but could not be read: never offer first-launch setup (it would overwrite it).
    private let passwordUnreadable: Bool
    private var throttle = AuthThrottle()

    private let hasher: PasswordHashing
    private let saveState: (BlockState) throws -> Void
    private let savePassword: (PasswordRecord) throws -> Void
    private let enforce: Enforce
    private let quit: Quit
    private let uninstall: () -> Void
    private let log: (String) -> Void

    public init(state: BlockState = BlockState(), password: PasswordRecord? = nil, passwordUnreadable: Bool = false,
                hasher: PasswordHashing,
                saveState: @escaping (BlockState) throws -> Void,
                savePassword: @escaping (PasswordRecord) throws -> Void,
                enforce: @escaping Enforce,
                quit: @escaping Quit,
                uninstall: @escaping () -> Void,
                log: @escaping (String) -> Void = { _ in }) {
        self.state = state
        self.password = password
        self.passwordUnreadable = passwordUnreadable
        self.hasher = hasher
        self.saveState = saveState
        self.savePassword = savePassword
        self.enforce = enforce
        self.quit = quit
        self.uninstall = uninstall
        self.log = log
    }

    public var hasPassword: Bool { password != nil }

    // MARK: - Periodic work

    /// An unblock that expired (also while the Mac slept or the daemon was down) re-blocks now.
    public func tick(now: Date) {
        let expired = state.pruneExpired(now: now)
        if expired {
            log("temporary unblock expired; re-blocking")
            do { try saveState(state) } catch { log("saving state failed: \(error)") }
        }
        enforce(expired, nil)
        // Every browser needs a restart to load a changed list (Chrome did not pick up a changed
        // policy file within 30 s in CI).
        if expired { _ = quit(state.browsers) }
    }

    // MARK: - Requests

    public func handle(_ request: Request, from client: Client, now: Date) -> Response {
        switch request.command {
        case .hello:
            var response = Response(ok: true, initialized: password != nil || passwordUnreadable)
            response.version = SiteLockVersion.current
            return response
        case .setup:
            guard client.isAdmin else {
                return .failure("Only an administrator of this Mac can set the SiteLock password.")
            }
            return setup(request.password ?? "")
        case .status:
            var response = Response(ok: true, initialized: password != nil || passwordUnreadable)
            var status = Status(
                domainCount: state.domains.count, browsers: state.browsers,
                unblocks: state.unblocks.filter { $0.value > now },
                initialized: password != nil || passwordUnreadable)
            let profile = state.activeProfile
            status.profileName = profile.name
            status.profileColor = profile.color
            status.freeUnblocks = profile.allowances.reduce(into: [:]) { result, entry in
                result[entry.key] = FreeUnblocks(left: state.freeUnblocksLeft(entry.key, now: now), perWeek: entry.value,
                                                 maxMinutes: profile.freeUnblockLimit(entry.key))
            }
            response.status = status
            return response
        case .reblockNow:
            return reblockNow(request.domain ?? "", now: now)
        case .freeUnblock:
            return freeUnblock(request.domain ?? "", minutes: request.minutes ?? 0, now: now)
        default:
            break
        }
        if let error = authenticate(request.password, uid: client.uid, now: now) { return .failure(error) }
        if request.command == .uninstall {
            log("uninstall requested from the app")
            uninstall()
            return Response(ok: true)
        }
        if request.command == .changePassword { return changePassword(request.newPassword ?? "") }
        if request.command == .setBrowser { return setBrowser(request) }
        if request.command == .importDomains { return importDomains(request, now: now) }

        var next = state
        do {
            let domain = { try Domain.normalize(request.domain ?? "") }
            switch request.command {
            case .list, .hello, .setup, .changePassword, .uninstall, .setBrowser, .importDomains, .status, .reblockNow,
                 .freeUnblock: break
            case .add: try next.add(domain(), profile: request.profile)
            case .remove: try next.remove(domain(), profile: request.profile)
            case .unblock: try next.unblock(domain(), minutes: request.minutes ?? 0, now: now)
            case .reblock: try next.reblock(domain())
            case .edit: try next.rename(domain(), to: Domain.normalize(request.newDomain ?? ""), profile: request.profile)
            case .setAllowance:
                try next.setAllowance(domain(), perWeek: request.count ?? 0,
                                      minutes: request.minutes ?? BlockState.maxFreeUnblockMinutes, profile: request.profile)
            case .saveProfile:
                let (name, details, color) = (request.name ?? "", request.details ?? "", request.color ?? "")
                if let id = request.profile {
                    try next.editProfile(id, name: name, details: details, color: color)
                } else {
                    try next.addProfile(name: name, details: details, color: color)
                }
            case .removeProfile: try next.removeProfile(request.profile ?? "")
            case .activateProfile: try next.activateProfile(request.profile ?? "")
            case .copyList: try next.copyList(from: request.sourceProfile ?? "", to: request.profile ?? state.activeProfileID)
            }
            if next != state { try saveState(next) }
        } catch {
            return .failure("\(error)")
        }
        let changed = next.effectiveBlocked(now: now) != state.effectiveBlocked(now: now)
        if next.activeProfileID != state.activeProfileID { log("profile \(next.activeProfile.name) is now active") }
        state = next
        var quitIDs: [String] = []
        if changed {
            log("\(request.command.rawValue) \(request.domain ?? ""): applying new list")
            enforce(true, nil)
            quitIDs = quit(state.browsers)
        }
        return Response(ok: true, state: state, quitBrowsers: quitIDs)
    }

    /// No password needed: ending an unblock early only tightens blocking. The response carries
    /// no list, since the caller is not authenticated.
    private func reblockNow(_ rawDomain: String, now: Date) -> Response {
        var next = state
        do {
            let domain = try Domain.normalize(rawDomain)
            guard next.isTemporarilyUnblocked(domain, now: now) else { throw BlockStateError.notUnblocked(domain) }
            try next.reblock(domain)
            try saveState(next)
        } catch {
            return .failure("\(error)")
        }
        state = next
        log("reblockNow \(rawDomain): applying new list")
        enforce(true, nil)
        return Response(ok: true, quitBrowsers: quit(state.browsers))
    }

    /// No password needed: uses one of the free unblocks a week the password holder gave `domain`.
    /// The response carries no list, since the caller is not authenticated.
    private func freeUnblock(_ rawDomain: String, minutes: Int, now: Date) -> Response {
        var next = state
        do {
            let domain = try Domain.normalize(rawDomain)
            try next.freeUnblock(domain, minutes: minutes, now: now)
            try saveState(next)
        } catch {
            return .failure("\(error)")
        }
        state = next
        log("freeUnblock \(rawDomain) for \(minutes) min: applying new list")
        enforce(true, nil)
        return Response(ok: true, quitBrowsers: quit(state.browsers))
    }

    /// The caller is authenticated. Adds all entries in one change: one save, one enforcement pass.
    private func importDomains(_ request: Request, now: Date) -> Response {
        guard state.profile(request.profile) != nil else { return .failure("\(BlockStateError.profileNotFound)") }
        var next = state
        let report = next.importDomains(request.domains ?? [], profile: request.profile)
        do {
            if next != state { try saveState(next) }
        } catch {
            return .failure("\(error)")
        }
        let changed = next.effectiveBlocked(now: now) != state.effectiveBlocked(now: now)
        state = next
        var quitIDs: [String] = []
        if changed {
            log("import: \(report.summary); applying new list")
            enforce(true, nil)
            quitIDs = quit(state.browsers)
        }
        var response = Response(ok: true, state: state, quitBrowsers: quitIDs)
        response.importReport = report
        return response
    }

    /// The caller is authenticated. Turns enforcement in one browser on or off and restarts that
    /// browser so it picks up (or drops) the policy.
    private func setBrowser(_ request: Request) -> Response {
        let id = request.browser ?? ""
        var next = state
        do {
            try next.setBrowser(id, enabled: request.enabled ?? false)
            if next != state { try saveState(next) }
        } catch {
            return .failure("\(error)")
        }
        guard next != state else { return Response(ok: true, state: state, quitBrowsers: []) }
        state = next
        log("\(id): enforcement \(request.enabled == true ? "on" : "off")")
        enforce(request.enabled == true, id)
        let quitIDs = quit([id])
        return Response(ok: true, state: state, quitBrowsers: quitIDs)
    }

    private func setup(_ newPassword: String) -> Response {
        guard password == nil, !passwordUnreadable else { return .failure("A password is already set") }
        do {
            let record = try hasher.makeRecord(password: newPassword)
            try savePassword(record)
            password = record
            log("password set")
            return Response(ok: true, initialized: true, state: state)
        } catch {
            return .failure("\(error)")
        }
    }

    /// The caller is already authenticated with the current password.
    private func changePassword(_ newPassword: String) -> Response {
        do {
            let record = try hasher.makeRecord(password: newPassword)
            try savePassword(record)
            password = record
            log("password changed")
            return Response(ok: true, state: state)
        } catch {
            return .failure("\(error)")
        }
    }

    /// Nil on success, otherwise a message for the user.
    private func authenticate(_ candidate: String?, uid: UInt32, now: Date) -> String? {
        guard let record = password else {
            return passwordUnreadable ? "The password file cannot be read; see the system log (subsystem local.sitelock)" : "No password set yet"
        }
        if let wait = throttle.lockedFor(uid: uid, now: now) {
            return AuthThrottle.message(waiting: wait)
        }
        let ok = (try? hasher.verify(password: candidate ?? "", against: record)) ?? false
        throttle.record(uid: uid, success: ok, now: now)
        return ok ? nil : "Wrong password"
    }
}
