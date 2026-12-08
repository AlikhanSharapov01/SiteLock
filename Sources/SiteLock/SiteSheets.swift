import SwiftUI
import SiteLockCore

/// Unblocks a site for a fixed or custom number of minutes.
struct UnblockSheet: View {
    @Environment(\.dismiss) private var dismiss
    let domain: String
    let onConfirm: (Int) -> Void

    static let presets = [5, 15, 30, 60, 120]

    @State private var customText = "10"

    private var customMinutes: Int? {
        Int(customText.trimmingCharacters(in: .whitespaces)).flatMap {
            (1...BlockState.maxUnblockMinutes).contains($0) ? $0 : nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Unblock \(domain)")
                .font(.headline)
            Text("It is blocked again automatically when the time is up. Your browsers restart to apply it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                ForEach(Self.presets, id: \.self) { minutes in
                    Button(slotLabel(minutes)) {
                        onConfirm(minutes)
                        dismiss()
                    }
                    .controlSize(.large)
                }
            }

            HStack {
                Text("Custom:")
                TextField("Minutes", text: $customText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                Text("minutes (1–\(BlockState.maxUnblockMinutes))")
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Unblock") {
                    if let customMinutes { onConfirm(customMinutes) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(customMinutes == nil)
            }
        }
        .padding()
        .frame(width: 360)
    }

    private func slotLabel(_ minutes: Int) -> String {
        switch minutes {
        case 60: return "1 hour"
        case 120: return "2 hours"
        default: return "\(minutes) min"
        }
    }
}

/// Renames one entry in the current profile's list.
struct EditSiteSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let domain: String
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit \(domain)")
                .font(.headline)
            TextField("example.com", text: $text)
                .textFieldStyle(.roundedBorder)
            Text("The new entry blocks that host and its subdomains. A temporary unblock of \(domain) ends.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ErrorText(message: model.error)
            HStack {
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) {
                    model.error = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        if await model.edit(domain, to: trimmed) { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || trimmed.isEmpty || trimmed.lowercased() == domain)
            }
        }
        .padding()
        .frame(width: 360)
        .onAppear {
            text = domain
            model.error = nil
        }
    }
}

/// Sets how many password-free unblocks a site allows each week, and how long each may last.
struct FreeUnblocksSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let domain: String
    let current: Int
    let currentMinutes: Int
    @State private var count = 0
    @State private var minutes = BlockState.maxFreeUnblockMinutes

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Free unblocks for \(domain)")
                .font(.headline)
            Text("Anyone can use these from the SiteLock menu in the menu bar, without the password. They are counted over the last 7 days.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Stepper(value: $count, in: 0...BlockState.maxFreeUnblocksPerWeek) {
                Text(count == 0 ? "Off" : "\(count) a week")
            }
            Picker("Each lasts up to", selection: $minutes) {
                ForEach(MenuBarContent.freeMinutes, id: \.self) { m in
                    Text(m == 60 ? "1 hour" : "\(m) min").tag(m)
                }
            }
            .disabled(count == 0)
            ErrorText(message: model.error)
            HStack {
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) {
                    model.error = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    Task {
                        await model.setAllowance(domain, perWeek: count, minutes: minutes)
                        if model.error == nil { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy)
            }
        }
        .padding()
        .frame(width: 360)
        .onAppear {
            count = current
            minutes = currentMinutes
            model.error = nil
        }
    }
}

enum ProfileColor {
    static func color(_ name: String) -> Color {
        switch name {
        case "green": return .green
        case "orange": return .orange
        case "red": return .red
        case "purple": return .purple
        case "pink": return .pink
        case "teal": return .teal
        case "gray": return .gray
        default: return .blue
        }
    }
}

struct ProfileSheetItem: Identifiable {
    let id = UUID()
    /// Nil: a new profile.
    let profile: Profile?
}

struct ProfileSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let profile: Profile?
    @State private var name = ""
    @State private var details = ""
    @State private var color = "blue"

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(profile.map { "Edit \($0.name)" } ?? "New Profile")
                .font(.headline)
            TextField("Name", text: $name)
            TextField("Description", text: $details)
            HStack {
                ForEach(Profile.colors, id: \.self) { option in
                    Button { color = option } label: {
                        Circle()
                            .fill(ProfileColor.color(option))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().stroke(Color.primary, lineWidth: color == option ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .help(option.capitalized)
                }
            }
            if profile == nil {
                Text("A new profile starts with an empty list; fill it with Copy List From or Import List.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ErrorText(message: model.error)
            HStack {
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) {
                    model.error = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button(profile == nil ? "Create" : "Save") {
                    Task {
                        if await model.saveProfile(id: profile?.id, name: trimmedName, details: details, color: color) {
                            dismiss()
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || trimmedName.isEmpty)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding()
        .frame(width: 360)
        .onAppear {
            name = profile?.name ?? ""
            details = profile?.details ?? ""
            color = profile?.color ?? "blue"
            model.error = nil
        }
    }
}
