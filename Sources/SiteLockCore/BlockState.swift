import Foundation

public enum BlockStateError: Error, Equatable, CustomStringConvertible {
    case alreadyBlocked(String)
    case notInList(String)
    case notUnblocked(String)
    case invalidDuration(Int)
    case tooManyDomains(Int)
    case unsupportedBrowser(String)
    case alreadyUnblocked(String)
    case noFreeUnblocks(String)
    case freeUnblocksUsedUp(String, Int)
    case invalidFreeDuration(Int)
    case freeDurationOverLimit(String, Int)
    case invalidAllowance(Int)
    case profileNotFound
    case invalidProfileName
    case invalidProfileDetails
    case invalidProfileColor(String)
    case tooManyProfiles(Int)
    case cannotRemoveActiveProfile
    case duplicateProfileName(String)

    public var description: String {
        switch self {
        case .alreadyBlocked(let d): return "\(d) is already in the list"
        case .notInList(let d): return "\(d) is not in the list"
        case .notUnblocked(let d): return "\(d) is not temporarily unblocked"
        case .invalidDuration(let m): return "Unblock duration must be 1–\(BlockState.maxUnblockMinutes) minutes (got \(m))"
        case .tooManyDomains(let n): return "Firefox accepts at most \(n) blocked domains"
        case .unsupportedBrowser(let b): return "SiteLock cannot block in \(b)"
        case .alreadyUnblocked(let d): return "\(d) is already unblocked"
        case .noFreeUnblocks(let d): return "\(d) has no free unblocks"
        case .freeUnblocksUsedUp(let d, let n):
            return "All \(n) free unblock\(n == 1 ? "" : "s") of \(d) in the last 7 days are used"
        case .invalidFreeDuration(let m):
            return "A free unblock lasts 1–\(BlockState.maxFreeUnblockMinutes) minutes (got \(m))"
        case .freeDurationOverLimit(let d, let m): return "A free unblock of \(d) lasts at most \(m) minutes"
        case .invalidAllowance(let n): return "Free unblocks a week must be 0–\(BlockState.maxFreeUnblocksPerWeek) (got \(n))"
        case .profileNotFound: return "That profile does not exist"
        case .invalidProfileName: return "A profile name must be 1–\(Profile.maxNameLength) characters"
        case .invalidProfileDetails: return "A profile description must be at most \(Profile.maxDetailsLength) characters"
        case .invalidProfileColor(let c): return "Unknown profile color \(c)"
        case .tooManyProfiles(let n): return "At most \(n) profiles"
        case .cannotRemoveActiveProfile: return "The active profile cannot be deleted; make another profile active first"
        case .duplicateProfileName(let n): return "There is already a profile called \(n)"
        }
    }
}

/// A named blocklist. Only the active profile is enforced; switching profiles needs the password.
public struct Profile: Codable, Equatable, Sendable, Identifiable {
    public static let colors = ["blue", "green", "orange", "red", "purple", "pink", "teal", "gray"]
    public static let maxNameLength = 40
    public static let maxDetailsLength = 200
    public static let defaultID = "default"

    public let id: String
    public fileprivate(set) var name: String
    public fileprivate(set) var details: String
    /// One of `Profile.colors`.
    public fileprivate(set) var color: String
    /// Sorted hosts.
    public fileprivate(set) var domains: [String]
    /// Free unblocks a week per domain (in `domains`): unblocks anyone can use without the password.
    public fileprivate(set) var allowances: [String: Int]
    /// The longest free unblock per domain, in minutes; a domain without one gets
    /// `BlockState.maxFreeUnblockMinutes` (see `freeUnblockLimit`).
    public fileprivate(set) var freeMinutes: [String: Int]

    public init(id: String, name: String, details: String = "", color: String = "blue",
                domains: [String] = [], allowances: [String: Int] = [:], freeMinutes: [String: Int] = [:]) {
        self.id = id
        self.name = name
        self.details = details
        self.color = color
        self.domains = domains.sorted()
        self.allowances = allowances
        self.freeMinutes = freeMinutes
    }

    private enum CodingKeys: String, CodingKey { case id, name, details, color, domains, allowances, freeMinutes }

    /// Profiles saved before 1.8.0 have no `freeMinutes`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        details = try c.decode(String.self, forKey: .details)
        color = try c.decode(String.self, forKey: .color)
        domains = try c.decode([String].self, forKey: .domains)
        allowances = try c.decode([String: Int].self, forKey: .allowances)
        freeMinutes = try c.decodeIfPresent([String: Int].self, forKey: .freeMinutes) ?? [:]
    }

    /// The longest free unblock of `domain`, in minutes.
    public func freeUnblockLimit(_ domain: String) -> Int {
        freeMinutes[domain] ?? BlockState.maxFreeUnblockMinutes
    }
}

/// The profiles with their blocklists, the active profile, temporary unblocks (domain -> expiry)
/// and the free unblocks used. All time-dependent functions take `now` so the timing logic is testable.
public struct BlockState: Codable, Equatable, Sendable {
    public static let maxUnblockMinutes = 24 * 60
    /// Firefox's WebsiteFilter reads at most 1000 patterns per list.
    public static let maxDomains = 1000
    public static let maxProfiles = 20
    public static let maxFreeUnblockMinutes = 60
    public static let maxFreeUnblocksPerWeek = 50
    /// Free unblocks are counted over the last 7 days.
    public static let freeWindow: TimeInterval = 7 * 24 * 3600

    public private(set) var profiles: [Profile]
    public private(set) var activeProfileID: String
    public private(set) var unblocks: [String: Date]
    /// When each domain was unblocked for free (only uses inside `freeWindow` are kept).
    public private(set) var freeUses: [String: [Date]]

    /// Bundle ids of the browsers SiteLock enforces on (sorted).
    public private(set) var browsers: [String]

    /// The state of a single profile, "Default", holding `domains`.
    public init(domains: [String] = [], unblocks: [String: Date] = [:], browsers: [String] = [Browser.firefoxID]) {
        profiles = [Profile(id: Profile.defaultID, name: "Default", domains: domains)]
        activeProfileID = Profile.defaultID
        self.unblocks = unblocks
        freeUses = [:]
        self.browsers = browsers.sorted()
    }

    private enum CodingKeys: String, CodingKey { case domains, unblocks, browsers, profiles, activeProfile, freeUses }

    /// state.json from versions before 1.3.0 has no `browsers`: Firefox was the only browser.
    /// Before profiles, the list was `domains`: it becomes the "Default" profile.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unblocks = try c.decode([String: Date].self, forKey: .unblocks)
        browsers = (try c.decodeIfPresent([String].self, forKey: .browsers) ?? [Browser.firefoxID]).sorted()
        freeUses = try c.decodeIfPresent([String: [Date]].self, forKey: .freeUses) ?? [:]
        let saved = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
        if saved.isEmpty {
            profiles = [Profile(id: Profile.defaultID, name: "Default",
                                domains: try c.decode([String].self, forKey: .domains))]
        } else {
            profiles = saved
        }
        let active = try c.decodeIfPresent(String.self, forKey: .activeProfile)
        activeProfileID = profiles.contains { $0.id == active } ? active! : profiles[0].id
    }

    /// Also writes the active list as `domains`, so an older SiteLock still reads the file.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(domains, forKey: .domains)
        try c.encode(unblocks, forKey: .unblocks)
        try c.encode(browsers, forKey: .browsers)
        try c.encode(profiles, forKey: .profiles)
        try c.encode(activeProfileID, forKey: .activeProfile)
        try c.encode(freeUses, forKey: .freeUses)
    }

    public var activeProfile: Profile { profiles[activeIndex] }

    /// The active profile's list: the one the browsers enforce.
    public var domains: [String] { activeProfile.domains }

    public func profile(_ id: String?) -> Profile? {
        profiles.first { $0.id == (id ?? activeProfileID) }
    }

    private var activeIndex: Int { profiles.firstIndex { $0.id == activeProfileID } ?? 0 }

    /// The index of profile `id` (nil: the active one).
    private func index(_ id: String?) throws -> Int {
        guard let id else { return activeIndex }
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { throw BlockStateError.profileNotFound }
        return i
    }

    /// Turns enforcement in a browser on or off. Only supported catalog browsers are accepted.
    public mutating func setBrowser(_ id: String, enabled: Bool) throws {
        guard let browser = Browser.byID(id), browser.isSupported else { throw BlockStateError.unsupportedBrowser(id) }
        if enabled {
            guard !browsers.contains(id) else { return }
            browsers.append(id)
            browsers.sort()
        } else {
            browsers.removeAll { $0 == id }
        }
    }

    /// Adds `domain` to profile `profileID` (nil: the active one).
    public mutating func add(_ domain: String, profile profileID: String? = nil) throws {
        let i = try index(profileID)
        guard !profiles[i].domains.contains(domain) else { throw BlockStateError.alreadyBlocked(domain) }
        guard profiles[i].domains.count < Self.maxDomains else { throw BlockStateError.tooManyDomains(Self.maxDomains) }
        profiles[i].domains.append(domain)
        profiles[i].domains.sort()
    }

    public mutating func remove(_ domain: String, profile profileID: String? = nil) throws {
        let i = try index(profileID)
        guard let d = profiles[i].domains.firstIndex(of: domain) else { throw BlockStateError.notInList(domain) }
        profiles[i].domains.remove(at: d)
        profiles[i].allowances[domain] = nil
        profiles[i].freeMinutes[domain] = nil
        if i == activeIndex { unblocks[domain] = nil }
    }

    /// Unblocks `domain` (in the active list) until now + minutes. Calling it again replaces the expiry.
    public mutating func unblock(_ domain: String, minutes: Int, now: Date) throws {
        guard domains.contains(domain) else { throw BlockStateError.notInList(domain) }
        guard (1...Self.maxUnblockMinutes).contains(minutes) else { throw BlockStateError.invalidDuration(minutes) }
        unblocks[domain] = now.addingTimeInterval(TimeInterval(minutes * 60))
    }

    /// Ends a temporary unblock early.
    public mutating func reblock(_ domain: String) throws {
        guard unblocks.removeValue(forKey: domain) != nil else { throw BlockStateError.notUnblocked(domain) }
    }

    /// Replaces `old` with `new` (an edit in the list). The edited entry starts blocked: any
    /// temporary unblock of `old` is dropped, because the edit changes what is blocked. Its free
    /// unblocks a week, and those already used, carry over.
    public mutating func rename(_ old: String, to new: String, profile profileID: String? = nil) throws {
        let i = try index(profileID)
        guard let d = profiles[i].domains.firstIndex(of: old) else { throw BlockStateError.notInList(old) }
        guard new != old else { return }
        guard !profiles[i].domains.contains(new) else { throw BlockStateError.alreadyBlocked(new) }
        profiles[i].domains[d] = new
        profiles[i].domains.sort()
        profiles[i].allowances[new] = profiles[i].allowances.removeValue(forKey: old)
        profiles[i].freeMinutes[new] = profiles[i].freeMinutes.removeValue(forKey: old)
        if let used = freeUses.removeValue(forKey: old) { freeUses[new, default: []] += used }
        if i == activeIndex { unblocks[old] = nil }
    }

    /// Drops unblocks whose expiry is at or before `now`. Returns true if any were dropped.
    @discardableResult
    public mutating func pruneExpired(now: Date) -> Bool {
        let before = unblocks.count
        unblocks = unblocks.filter { $0.value > now }
        return unblocks.count != before
    }

    public func isTemporarilyUnblocked(_ domain: String, now: Date) -> Bool {
        guard let until = unblocks[domain] else { return false }
        return until > now
    }

    /// Domains the browsers must block right now.
    public func effectiveBlocked(now: Date) -> [String] {
        domains.filter { !isTemporarilyUnblocked($0, now: now) }
    }

    /// Earliest future expiry, i.e. when the policy next has to change.
    public func nextExpiry(now: Date) -> Date? {
        unblocks.values.filter { $0 > now }.min()
    }

    // MARK: - Free unblocks

    /// Sets how many free unblocks a week `domain` gets in profile `profileID` (0: none), and
    /// how many minutes each may last at most.
    public mutating func setAllowance(_ domain: String, perWeek count: Int, minutes: Int = maxFreeUnblockMinutes,
                                      profile profileID: String? = nil) throws {
        let i = try index(profileID)
        guard profiles[i].domains.contains(domain) else { throw BlockStateError.notInList(domain) }
        guard (0...Self.maxFreeUnblocksPerWeek).contains(count) else { throw BlockStateError.invalidAllowance(count) }
        guard (1...Self.maxFreeUnblockMinutes).contains(minutes) else { throw BlockStateError.invalidFreeDuration(minutes) }
        profiles[i].allowances[domain] = count == 0 ? nil : count
        profiles[i].freeMinutes[domain] = count == 0 ? nil : minutes
    }

    /// Free unblocks of `domain` left in the active profile. Uses dated after `now` (the clock
    /// was set back) still count, so moving the clock back gives none back.
    public func freeUnblocksLeft(_ domain: String, now: Date) -> Int {
        let allowed = activeProfile.allowances[domain] ?? 0
        let since = now.addingTimeInterval(-Self.freeWindow)
        let used = (freeUses[domain] ?? []).filter { $0 > since }.count
        return max(0, allowed - used)
    }

    /// Unblocks `domain` without the password, using one of its free unblocks this week.
    public mutating func freeUnblock(_ domain: String, minutes: Int, now: Date) throws {
        guard domains.contains(domain) else { throw BlockStateError.notInList(domain) }
        guard !isTemporarilyUnblocked(domain, now: now) else { throw BlockStateError.alreadyUnblocked(domain) }
        guard (1...Self.maxFreeUnblockMinutes).contains(minutes) else { throw BlockStateError.invalidFreeDuration(minutes) }
        let allowed = activeProfile.allowances[domain] ?? 0
        guard allowed > 0 else { throw BlockStateError.noFreeUnblocks(domain) }
        let limit = activeProfile.freeUnblockLimit(domain)
        guard minutes <= limit else { throw BlockStateError.freeDurationOverLimit(domain, limit) }
        guard freeUnblocksLeft(domain, now: now) > 0 else { throw BlockStateError.freeUnblocksUsedUp(domain, allowed) }
        try unblock(domain, minutes: minutes, now: now)
        // Keep only uses that still count, for every site (also removed ones), so the file stays small.
        let since = now.addingTimeInterval(-Self.freeWindow)
        freeUses = freeUses.compactMapValues { uses in
            let recent = uses.filter { $0 > since }
            return recent.isEmpty ? nil : recent
        }
        freeUses[domain, default: []].append(now)
    }

    // MARK: - Profiles

    /// Creates an empty profile; returns its id.
    @discardableResult
    public mutating func addProfile(name: String, details: String, color: String) throws -> String {
        guard profiles.count < Self.maxProfiles else { throw BlockStateError.tooManyProfiles(Self.maxProfiles) }
        var profile = Profile(id: UUID().uuidString, name: "")
        try describe(&profile, name: name, details: details, color: color)
        profiles.append(profile)
        return profile.id
    }

    public mutating func editProfile(_ id: String, name: String, details: String, color: String) throws {
        let i = try index(id)
        var profile = profiles[i]
        try describe(&profile, name: name, details: details, color: color)
        profiles[i] = profile
    }

    private func describe(_ profile: inout Profile, name: String, details: String, color: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = details.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...Profile.maxNameLength).contains(name.count) else { throw BlockStateError.invalidProfileName }
        guard !profiles.contains(where: { $0.id != profile.id && $0.name.lowercased() == name.lowercased() }) else {
            throw BlockStateError.duplicateProfileName(name)
        }
        guard details.count <= Profile.maxDetailsLength else { throw BlockStateError.invalidProfileDetails }
        guard Profile.colors.contains(color) else { throw BlockStateError.invalidProfileColor(color) }
        profile.name = name
        profile.details = details
        profile.color = color
    }

    public mutating func removeProfile(_ id: String) throws {
        let i = try index(id)
        guard id != activeProfileID else { throw BlockStateError.cannotRemoveActiveProfile }
        profiles.remove(at: i)
    }

    /// Makes `id` the enforced profile. Temporary unblocks of sites not in its list end.
    public mutating func activateProfile(_ id: String) throws {
        let i = try index(id)
        activeProfileID = id
        unblocks = unblocks.filter { profiles[i].domains.contains($0.key) }
    }

    /// Adds the sites of profile `source` that `target` lacks, with their free unblocks a week.
    /// Returns how many were added; sites over `maxDomains` are left out.
    @discardableResult
    public mutating func copyList(from source: String, to target: String) throws -> Int {
        let s = try index(source), t = try index(target)
        var added = 0
        for domain in profiles[s].domains where !profiles[t].domains.contains(domain) {
            guard profiles[t].domains.count < Self.maxDomains else { break }
            profiles[t].domains.append(domain)
            profiles[t].allowances[domain] = profiles[s].allowances[domain]
            profiles[t].freeMinutes[domain] = profiles[s].freeMinutes[domain]
            added += 1
        }
        profiles[t].domains.sort()
        return added
    }
}
