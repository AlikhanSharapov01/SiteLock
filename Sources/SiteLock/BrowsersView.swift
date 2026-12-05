import AppKit
import SwiftUI
import SiteLockCore

/// Full page for turning SiteLock's blocking on or off in each browser.
struct BrowsersView: View {
    @EnvironmentObject private var model: AppModel

    private var supported: [Browser] { model.installedBrowsers.filter { $0.isSupported } }
    private var unsupported: [Browser] { model.installedBrowsers.filter { !$0.isSupported } }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Browsers")
                        .font(.title2)
                        .fontWeight(.semibold)
                    Text("SiteLock blocks the active profile's sites in the browsers turned on here. Turning a browser on or off quits and reopens it so it loads the list.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.bottom, 4)
            }

            if model.state.browsers.isEmpty {
                Section {
                    Label {
                        Text("No browser is turned on, so nothing is blocked.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section("Supported") {
                ForEach(supported) { browser in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            browserIcon(browser)
                            Text(browser.name)
                            Spacer()
                            Toggle(browser.name, isOn: Binding(
                                get: { model.state.browsers.contains(browser.id) },
                                set: { enabled in Task { await model.setBrowser(browser.id, enabled: enabled) } }))
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .disabled(model.busy)
                        }
                        if case .hostsFile = browser.engine {
                            // Verbatim: as a localized key, "www." would be turned into a link.
                            Text(verbatim: "Apple gives Safari no way to block sites without device management, so SiteLock blocks your list in /etc/hosts instead. That applies to the whole Mac — every browser and app — and covers each site plus its www. and m. addresses only; other subdomains stay open. iCloud Private Relay bypasses it, so turn Private Relay off for this to work.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if !unsupported.isEmpty {
                Section("Not supported") {
                    ForEach(unsupported) { browser in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(browser.name)
                                .foregroundStyle(.secondary)
                            Text(browser.unsupportedReason ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if model.error != nil {
                Section {
                    ErrorText(message: model.error)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func browserIcon(_ browser: Browser) -> some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.appID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "globe")
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
        }
    }
}
