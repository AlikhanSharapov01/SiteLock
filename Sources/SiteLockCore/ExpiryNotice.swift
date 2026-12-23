import Foundation

/// The warning shown a minute before a temporary unblock ends. At that moment the site is blocked
/// again and the browsers restart, which would otherwise come without notice.
public struct ExpiryNotice: Equatable, Sendable {
    /// How long before the unblock ends the warning appears.
    public static let lead: TimeInterval = 60

    public let domain: String
    public let fireAt: Date
    public let title: String
    public let body: String

    /// The warnings still to come for `status`, soonest first. None for an unblock that ends
    /// within the lead time, and none while no browser is turned on (nothing restarts then).
    public static func pending(for status: Status, now: Date) -> [ExpiryNotice] {
        let names = Browser.catalog.filter { status.browsers.contains($0.id) }.map(\.name)
        guard !names.isEmpty else { return [] }
        let body = names.count == 1 ? "\(names[0]) will restart." : "Your browsers will restart."
        return status.unblocks
            .map { ExpiryNotice(domain: $0.key, fireAt: $0.value.addingTimeInterval(-lead),
                                title: "\($0.key) is blocked again in 1 minute", body: body) }
            .filter { $0.fireAt > now }
            .sorted { ($0.fireAt, $0.domain) < ($1.fireAt, $1.domain) }
    }
}
