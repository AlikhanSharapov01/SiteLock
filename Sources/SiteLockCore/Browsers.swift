import Foundation

public enum BrowserEngine: Sendable {
    case firefox
    case chromium
    /// Blocked through a managed block in /etc/hosts (Safari has no policy mechanism).
    case hostsFile
    /// SiteLock cannot enforce on this browser; the text tells the user why.
    case unsupported(String)
}

public struct Browser: Hashable, Sendable, Identifiable {
    /// SiteLock's key for the browser and its policy domain; the bundle identifier unless `appID` differs.
    public let id: String
    public let name: String
    public let engine: BrowserEngine
    /// Exact process name of the main process (for `pkill -x`).
    public let processName: String
    /// The app's bundle identifier, for finding and opening it.
    public let appID: String

    init(id: String, name: String, engine: BrowserEngine, processName: String, appID: String? = nil) {
        self.id = id
        self.name = name
        self.engine = engine
        self.processName = processName
        self.appID = appID ?? id
    }

    public var isSupported: Bool {
        if case .unsupported = engine { return false }
        return true
    }

    /// Why SiteLock cannot enforce on this browser, nil if it can.
    public var unsupportedReason: String? {
        if case .unsupported(let reason) = engine { return reason }
        return nil
    }

    public static func == (a: Browser, b: Browser) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    public static let firefoxID = "org.mozilla.firefox"

    public static let catalog: [Browser] = [
        Browser(id: firefoxID, name: "Firefox", engine: .firefox, processName: "firefox"),
        Browser(id: "com.google.Chrome", name: "Google Chrome", engine: .chromium, processName: "Google Chrome"),
        // Every Edge channel reads policies from com.microsoft.Edge; the app itself is com.microsoft.edgemac.
        Browser(id: "com.microsoft.Edge", name: "Microsoft Edge", engine: .chromium, processName: "Microsoft Edge",
                appID: "com.microsoft.edgemac"),
        Browser(id: "com.brave.Browser", name: "Brave", engine: .chromium, processName: "Brave Browser"),
        Browser(id: "com.vivaldi.Vivaldi", name: "Vivaldi", engine: .chromium, processName: "Vivaldi"),
        Browser(id: "org.chromium.Chromium", name: "Chromium", engine: .chromium, processName: "Chromium"),
        Browser(id: "com.apple.Safari", name: "Safari",
                engine: .hostsFile, processName: "Safari"),
        Browser(id: "com.operasoftware.Opera", name: "Opera",
                engine: .unsupported("Opera does not support browser policies."), processName: "Opera"),
        Browser(id: "company.thebrowser.Browser", name: "Arc",
                engine: .unsupported("Arc does not support browser policies."), processName: "Arc"),
    ]

    public static func byID(_ id: String) -> Browser? {
        catalog.first { $0.id == id }
    }

    /// The installed browsers that stay open while SiteLock blocks only in `enabled`: installed
    /// ones that are not turned on, in catalog order. None while a hosts-file browser (Safari) is
    /// on, because that block applies to the whole Mac.
    public static func unprotected(installed: [String], enabled: [String]) -> [Browser] {
        let coversEveryBrowser = catalog.contains { browser in
            if case .hostsFile = browser.engine { return enabled.contains(browser.id) }
            return false
        }
        if coversEveryBrowser { return [] }
        return catalog.filter { installed.contains($0.id) && !enabled.contains($0.id) }
    }
}
