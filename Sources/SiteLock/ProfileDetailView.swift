import SwiftUI
import SiteLockCore

/// The page for one profile: header, status card, add field and the list of sites.
struct ProfileDetailView: View {
    @EnvironmentObject private var model: AppModel
    let onChooseBrowsers: () -> Void

    @State private var newDomain = ""
    @State private var profileSheet: ProfileSheetItem?
    @State private var deleteProfile: Profile?

    private var viewed: Profile { model.viewedProfile }
    /// Installed browsers the active profile's sites stay open in.
    private var unprotected: [Browser] { model.unprotectedBrowsers(enabled: model.state.browsers) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            // Re-render every 15 s so the counts change when a temporary unblock ends.
            TimelineView(.periodic(from: .now, by: 15)) { context in
                statusCard(now: context.date)
            }

            HStack {
                TextField("Add a site, e.g. youtube.com", text: $newDomain)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy || newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("A site also blocks its subdomains: youtube.com covers music.youtube.com.")
                .font(.caption)
                .foregroundStyle(.secondary)
            ErrorText(message: model.error)
            if let summary = model.importSummary {
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if viewed.domains.isEmpty {
                emptyState
            } else {
                // Re-render every 15 s so "Open until" turns back into "Blocked" on time.
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    List(viewed.domains, id: \.self) { domain in
                        SiteRow(domain: domain, now: context.date)
                    }
                    .listStyle(.inset)
                }
            }
        }
        .padding()
        .disabled(model.busy)
        .sheet(item: $profileSheet) { item in ProfileSheet(profile: item.profile) }
        .confirmationDialog("Delete the profile \(deleteProfile?.name ?? "") and its list?",
                            isPresented: Binding(get: { deleteProfile != nil }, set: { if !$0 { deleteProfile = nil } })) {
            Button("Delete", role: .destructive) {
                if let profile = deleteProfile { Task { await model.removeProfile(profile.id) } }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(ProfileColor.color(viewed.color))
                .frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(viewed.name)
                    .font(.title2)
                    .fontWeight(.semibold)
                if !viewed.details.isEmpty {
                    Text(viewed.details)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Menu {
                Button("Edit Profile…") {
                    profileSheet = ProfileSheetItem(profile: viewed)
                }
                Button("Import List…") { Task { await model.importList() } }
                    .disabled(model.busy)
                Button("Export List…") { model.exportList() }
                // `.disabled` does not grey out a submenu on macOS: show a disabled item instead.
                if model.state.profiles.count < 2 {
                    Button("Copy List From") {}.disabled(true)
                } else {
                    Menu("Copy List From") {
                        ForEach(model.state.profiles.filter { $0.id != viewed.id }) { profile in
                            Button(profile.name) { Task { await model.copyList(from: profile.id) } }
                        }
                    }
                }
                Divider()
                Button("Delete Profile…") { deleteProfile = viewed }
                    .disabled(model.viewingActiveProfile)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Profile actions")
        }
    }

    @ViewBuilder
    private func statusCard(now: Date) -> some View {
        let active = model.viewingActiveProfile
        let tint: Color = !active ? .gray
            : (model.state.browsers.isEmpty || !unprotected.isEmpty ? .orange : .green)
        HStack(spacing: 12) {
            icon(for: active)
                .foregroundStyle(tint)
                .font(.system(size: 24))
            VStack(alignment: .leading, spacing: 2) {
                Text(title(for: active, now: now))
                    .font(.headline)
                Text(subtitle(for: active, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            button(for: active)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(tint.opacity(0.12)))
    }

    private func icon(for active: Bool) -> Image {
        if !active { return Image(systemName: "pause.circle.fill") }
        if model.state.browsers.isEmpty { return Image(systemName: "exclamationmark.triangle.fill") }
        return Image(systemName: "lock.shield.fill")
    }

    private func title(for active: Bool, now: Date) -> String {
        if !active { return "This profile is not active" }
        if model.state.browsers.isEmpty { return "Nothing is blocked" }
        let count = model.state.effectiveBlocked(now: now).count
        return count == 1 ? "Blocking 1 site" : "Blocking \(count) sites"
    }

    private func subtitle(for active: Bool, now: Date) -> String {
        if !active {
            return "Its sites are not blocked. Make it active to block them instead of \(model.state.activeProfile.name)'s."
        }
        if model.state.browsers.isEmpty { return "No browser is turned on." }
        let names = model.state.browsers.compactMap { Browser.byID($0)?.name }.joined(separator: ", ")
        let open = viewed.domains.filter { model.state.isTemporarilyUnblocked($0, now: now) }.count
        let gap = unprotected.isEmpty ? "" : " Not blocked in \(unprotected.map(\.name).joined(separator: ", "))."
        return "In \(names)." + gap + (open > 0 ? " \(open) open for now." : "")
    }

    @ViewBuilder
    private func button(for active: Bool) -> some View {
        if !active {
            Button("Make Active") { Task { await model.activateProfile(viewed.id) } }
                .buttonStyle(.borderedProminent)
        } else if model.state.browsers.isEmpty {
            Button("Choose Browsers…") { onChooseBrowsers() }
                .buttonStyle(.borderedProminent)
        } else if !unprotected.isEmpty {
            Button("Choose Browsers…") { onChooseBrowsers() }
        } else {
            EmptyView()
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "list.bullet.rectangle")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("No sites yet")
                .font(.headline)
            Text("Add a site above, or use Import List or Copy List From in the ⋯ menu.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func add() {
        let domain = newDomain
        guard !domain.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task { if await model.add(domain) { newDomain = "" } }
    }
}

/// A plain string wrapper so sheets can be presented by `item`.
private struct IdentifiableString: Identifiable {
    var id: String
}

/// One row in the site list.
struct SiteRow: View {
    @EnvironmentObject private var model: AppModel
    let domain: String
    let now: Date

    @State private var editDomain: String?
    @State private var removeDomain: String?
    @State private var freeDomain: String?
    @State private var unblockDomain: String?

    private var profile: Profile { model.viewedProfile }
    private var active: Bool { model.viewingActiveProfile }
    private var unblockedUntil: Date? {
        active && model.state.isTemporarilyUnblocked(domain, now: now)
            ? model.state.unblocks[domain] : nil
    }

    var body: some View {
        HStack(spacing: 12) {
            let letter = domain.hasPrefix("www.") ? String(domain.dropFirst(4).prefix(1)).uppercased() : String(domain.prefix(1)).uppercased()
            RoundedRectangle(cornerRadius: 6)
                .fill(ProfileColor.color(profile.color).opacity(0.25))
                .frame(width: 28, height: 28)
                .overlay(Text(letter).font(.headline))

            VStack(alignment: .leading, spacing: 2) {
                Text(domain)
                    .font(.body)
                    .fontWeight(.medium)
                statusLine
            }
            Spacer()
            trailing
        }
        .padding(.vertical, 4)
        .sheet(item: Binding(get: { editDomain.map(IdentifiableString.init) },
                             set: { editDomain = $0?.id })) { item in
            EditSiteSheet(domain: item.id)
        }
        .sheet(item: Binding(get: { unblockDomain.map(IdentifiableString.init) },
                             set: { unblockDomain = $0?.id })) { item in
            UnblockSheet(domain: item.id) { minutes in
                Task { await model.unblock(item.id, minutes: minutes) }
            }
        }
        .sheet(item: Binding(get: { freeDomain.map(IdentifiableString.init) },
                             set: { freeDomain = $0?.id })) { item in
            FreeUnblocksSheet(domain: item.id, current: profile.allowances[item.id] ?? 0,
                              currentMinutes: profile.freeUnblockLimit(item.id))
        }
        .confirmationDialog("Remove \(removeDomain ?? "")?",
                            isPresented: Binding(get: { removeDomain != nil }, set: { if !$0 { removeDomain = nil } })) {
            Button("Remove", role: .destructive) {
                if let domain = removeDomain { Task { await model.remove(domain) } }
            }
        } message: {
            Text("It will no longer be blocked in this profile.")
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        let freePerWeek = profile.allowances[domain] ?? 0
        HStack(spacing: 0) {
            if !active {
                Text("Not blocked: profile not active")
                    .foregroundStyle(.secondary)
            } else if let until = unblockedUntil {
                (Text(Image(systemName: "lock.open.fill")) + Text(" Open until \(until.formatted(date: .omitted, time: .shortened))"))
                    .foregroundStyle(.orange)
            } else {
                (Text(Image(systemName: "lock.fill")) + Text(" Blocked"))
                    .foregroundStyle(.secondary)
            }
            if freePerWeek > 0 {
                let limit = profile.freeUnblockLimit(domain)
                Text(" · \(freePerWeek) free unblock\(freePerWeek == 1 ? "" : "s") a week, up to \(limit == 60 ? "1 hour" : "\(limit) min")")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    @ViewBuilder
    private var trailing: some View {
        if active {
            if unblockedUntil != nil {
                Button("Re-block") { Task { await model.reblock(domain) } }
                    .buttonStyle(.bordered)
            } else {
                Button("Unblock…") { unblockDomain = domain }
                    .buttonStyle(.bordered)
            }
        }
        Menu {
            Button("Edit…") { editDomain = domain }
            Button("Free Unblocks…") { freeDomain = domain }
            Divider()
            Button("Remove…") { removeDomain = domain }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More actions for \(domain)")
    }
}
