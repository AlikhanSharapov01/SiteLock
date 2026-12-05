import AppKit
import SwiftUI
import SiteLockCore

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Group {
            switch model.screen {
            case .connecting:
                ProgressView("Connecting to SiteLock…")
            case .unreachable(let reason):
                UnreachableView(reason: reason)
            case .setup:
                SetupView()
            case .locked:
                UnlockView()
            case .unlocked:
                MainWindow()
            case .removed:
                RemovedView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .top) {
            if model.updateAvailable && model.screen != .removed { UpdateBanner() }
        }
        .sheet(isPresented: $model.showingUninstall) { UninstallSheet() }
        .sheet(isPresented: $model.showingUpdates) { UpdatesSheet() }
        .task { await model.connect() }
        // The app keeps running in the menu bar after the window closes: forget the password.
        .onDisappear { if model.screen == .unlocked { model.lock() } }
    }
}

/// Shown when the running service is a different version than the one inside this app.
struct UpdateBanner: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        HStack {
            Text("The installed service is \(model.installedVersion.map { "version \($0)" } ?? "an older version"); this app has \(SiteLockVersion.current).")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Update") { Task { await model.install() } }
                .disabled(model.busy)
        }
        .padding(10)
        .background(Color.accentColor.opacity(0.12))
    }
}

struct UninstallSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Uninstall SiteLock")
                .font(.headline)
            Text("Removes the background service, the blocklist and your SiteLock password. Browsers stop blocking after they restart.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("SiteLock password", text: $password)
                .textFieldStyle(.roundedBorder)
            ErrorText(message: model.error)
            HStack {
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) {
                    model.error = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Uninstall", role: .destructive) {
                    Task { if await model.uninstall(password: password) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || password.isEmpty)
            }
        }
        .padding()
        .frame(width: 340)
        .onAppear { model.error = nil }
    }
}

struct UpdatesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Software Update")
                .font(.headline)
            switch model.updateCheck {
            case .idle, .checking:
                HStack { ProgressView().controlSize(.small); Text("Checking for updates…") }
            case .upToDate:
                Text("SiteLock \(SiteLockVersion.current) is the latest version.")
            case .available(let version):
                Text("SiteLock \(version) is available. You have \(SiteLockVersion.current).")
                Text("SiteLock downloads it, replaces this app and reopens. Then click Update to update the background service.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .installing:
                HStack { ProgressView().controlSize(.small); Text("Downloading and installing…") }
            case .failed(let message):
                ErrorText(message: message)
            }
            HStack {
                Spacer()
                if case .failed = model.updateCheck {
                    Button("Try Again") { Task { await model.checkForUpdates() } }
                }
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.updateCheck == .installing)
                if case .available = model.updateCheck {
                    Button("Download and Install") { Task { await model.installUpdate() } }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding()
        .frame(width: 360)
        .task { await model.checkForUpdates() }
    }
}

struct RemovedView: View {
    var body: some View {
        VStack(spacing: 12) {
            AppIconView()
            Text("SiteLock was removed")
                .font(.title2)
            Text("Restart your browsers so they stop blocking. You can now move SiteLock.app to the Trash.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut(.defaultAction)
        }
        .padding()
    }
}

/// The app's own icon (Resources/AppIcon.icns), so the windows are recognisably SiteLock.
struct AppIconView: View {
    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable()
            .frame(width: 64, height: 64)
            .accessibilityHidden(true)
    }
}

/// A card centered on the window background for the pre-unlock screens.
private struct CenteredCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(24)
            .frame(maxWidth: 380)
            .background(RoundedRectangle(cornerRadius: 12).fill(.background).shadow(color: .black.opacity(0.12), radius: 8, y: 2))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Error text shown under a form; nothing when there is no error.
struct ErrorText: View {
    let message: String?

    var body: some View {
        if let message {
            Text(message)
                .foregroundStyle(.red)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct UnreachableView: View {
    @EnvironmentObject private var model: AppModel
    let reason: String

    var body: some View {
        CenteredCard {
            VStack(spacing: 12) {
                AppIconView()
                Text("SiteLock is not installed")
                    .font(.title2)
                Text("Install the background service that blocks sites in your browsers. macOS asks for an administrator password once.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ErrorText(message: model.error)
                HStack {
                    Button("Retry") { Task { await model.connect() } }
                    Button("Install") { Task { await model.install() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.busy)
                }
            }
        }
    }
}

struct SetupView: View {
    @EnvironmentObject private var model: AppModel
    @State private var password = ""
    @State private var confirmation = ""

    var body: some View {
        CenteredCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AppIconView()
                    Text("Set your SiteLock password")
                        .font(.title2)
                }
                Text("Use a new password, not your Mac login password. You will need it to change the blocklist, unblock a site or uninstall SiteLock. At least \(PasswordHasher.minimumLength) characters.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("The password is for whoever is in control: a parent, or someone you trust. Everyone else can only use the free unblocks a week you allow, from the menu bar.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SecureField("Password", text: $password)
                SecureField("Confirm password", text: $confirmation)
                ErrorText(message: model.error)
                HStack {
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                    Button("Set Password") {
                        Task { await model.setup(password: password, confirmation: confirmation) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || password.isEmpty || confirmation.isEmpty)
                }
            }
            .textFieldStyle(.roundedBorder)
        }
    }
}

struct UnlockView: View {
    @EnvironmentObject private var model: AppModel
    @State private var password = ""

    var body: some View {
        CenteredCard {
            VStack(spacing: 12) {
                AppIconView()
                Text("SiteLock is locked")
                    .font(.title2)
                Text("Enter the SiteLock password to change the lists.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onSubmit(unlock)
                ErrorText(message: model.error)
                if model.status?.freeUnblocks?.isEmpty == false {
                    Text("Free unblocks are in the SiteLock menu bar menu, no password needed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    if model.busy { ProgressView().controlSize(.small) }
                    Button("Unlock", action: unlock)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.busy || password.isEmpty)
                }
                HStack(spacing: 16) {
                    Button("Check for Updates…") { model.showingUpdates = true }
                    Button("Uninstall SiteLock…") { model.showingUninstall = true }
                }
                .buttonStyle(.link)
                .font(.callout)
                .padding(.top, 8)
            }
        }
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        Task { await model.unlock(password: password) }
    }
}

struct ChangePasswordSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var new = ""
    @State private var confirmation = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Change SiteLock password")
                .font(.headline)
            SecureField("Current password", text: $current)
            SecureField("New password (at least \(PasswordHasher.minimumLength) characters)", text: $new)
            SecureField("Confirm new password", text: $confirmation)
            ErrorText(message: model.error)
            HStack {
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) {
                    model.error = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Change Password") {
                    Task {
                        if await model.changePassword(current: current, new: new, confirmation: confirmation) {
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || current.isEmpty || new.isEmpty || confirmation.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding()
        .frame(width: 340)
        .onAppear { model.error = nil }
    }
}
