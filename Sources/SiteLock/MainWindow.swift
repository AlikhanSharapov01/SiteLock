import SwiftUI
import SiteLockCore

/// The resizable sidebar window: profiles + Browsers + Settings on the left, a profile (or page)
/// on the right.
struct MainWindow: View {
    enum SidebarItem: Hashable {
        case profile(String)
        case browsers
        case settings
    }

    @EnvironmentObject private var model: AppModel
    /// Browsers or Settings; nil shows the viewed profile (`model.viewedProfileID`).
    @State private var page: SidebarItem?
    @State private var profileSheet: ProfileSheetItem?
    @State private var deleteProfile: Profile?

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 320)
        } detail: {
            // A minimum width keeps wrapped text short; without it the window's minimum height
            // is measured at a very narrow width and the page is pushed under the toolbar.
            detail
                .frame(minWidth: 480)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.busy {
                    ProgressView().controlSize(.small)
                }
                Button {
                    model.lock()
                } label: {
                    Label("Lock", systemImage: "lock.fill")
                }
                .help("Lock SiteLock. The password is needed to open it again.")
            }
        }
        .sheet(item: $profileSheet) { item in ProfileSheet(profile: item.profile) }
        .confirmationDialog("Delete the profile \(deleteProfile?.name ?? "") and its list?",
                            isPresented: Binding(get: { deleteProfile != nil }, set: { if !$0 { deleteProfile = nil } })) {
            Button("Delete", role: .destructive) {
                if let profile = deleteProfile { Task { await model.removeProfile(profile.id) } }
            }
        }
    }

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            Section("Profiles") {
                ForEach(model.state.profiles) { profile in
                    row(for: profile)
                        .contextMenu { menu(for: profile) }
                }
            }
            Section("SiteLock") {
                Label("Browsers", systemImage: "globe").tag(SidebarItem.browsers)
                Label("Settings", systemImage: "gearshape").tag(SidebarItem.settings)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    page = nil
                    profileSheet = ProfileSheetItem(profile: nil)
                } label: {
                    Label("New Profile", systemImage: "plus")
                }
                .buttonStyle(.borderless)
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private func row(for profile: Profile) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(ProfileColor.color(profile.color))
                .frame(width: 10, height: 10)
            Text(profile.name)
            Spacer()
            if profile.id == model.state.activeProfileID {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .help("Active: this profile's sites are blocked")
            }
        }
        .tag(SidebarItem.profile(profile.id))
    }

    @ViewBuilder
    private func menu(for profile: Profile) -> some View {
        let isActive = profile.id == model.state.activeProfileID
        Button("Make Active") {
            Task { await model.activateProfile(profile.id) }
        }
        .disabled(isActive)
        Button("Edit Profile…") {
            profileSheet = ProfileSheetItem(profile: profile)
        }
        // `.disabled` does not grey out a submenu on macOS: show a disabled item instead.
        if model.state.profiles.count < 2 {
            Button("Copy List From") {}.disabled(true)
        } else {
            Menu("Copy List From") {
                ForEach(model.state.profiles.filter { $0.id != profile.id }) { other in
                    Button(other.name) {
                        page = nil
                        model.viewedProfileID = profile.id
                        Task { await model.copyList(from: other.id) }
                    }
                }
            }
        }
        Button("Delete Profile…") {
            deleteProfile = profile
        }
        .disabled(isActive)
    }

    @ViewBuilder
    private var detail: some View {
        switch page {
        case .browsers: BrowsersView()
        case .settings: SettingsView()
        default: ProfileDetailView(onChooseBrowsers: { page = .browsers })
        }
    }

    /// A profile row selects that profile; the highlighted profile is always the one shown, also
    /// after it is created, deleted or changed elsewhere.
    private var sidebarSelection: Binding<SidebarItem?> {
        Binding(
            get: { page ?? .profile(model.viewedProfile.id) },
            set: { newValue in
                if case .profile(let id) = newValue {
                    model.viewedProfileID = id
                    page = nil
                } else {
                    page = newValue
                }
            }
        )
    }
}
