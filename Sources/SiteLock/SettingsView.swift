import SwiftUI
import SiteLockCore

/// Full page for the SiteLock password, updates, help and uninstalling.
struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var changingPassword = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings")
                        .font(.title2)
                        .fontWeight(.semibold)
                }
                .padding(.bottom, 4)
            }

            Section("Password") {
                Text("The SiteLock password belongs to whoever is in control: a parent, or someone you trust. Without it, lists, profiles and limits cannot be changed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent {
                    Button("Change Password…") { changingPassword = true }
                } label: {
                    Text("SiteLock password")
                }
            }

            Section("Updates") {
                LabeledContent {
                    Button("Check for Updates…") { model.showingUpdates = true }
                } label: {
                    Text("SiteLock \(SiteLockVersion.current)")
                }
            }

            Section("Help") {
                LabeledContent {
                    Button("Report a Problem…") { model.reportProblem() }
                } label: {
                    Text("Found a bug or have an idea?")
                }
            }

            Section("Remove SiteLock") {
                Text("Removes the background service, all profiles and the password. Browsers stop blocking after they restart.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent {
                    Button("Uninstall SiteLock…", role: .destructive) { model.showingUninstall = true }
                } label: {
                    Text("Uninstall")
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $changingPassword) { ChangePasswordSheet() }
    }
}
