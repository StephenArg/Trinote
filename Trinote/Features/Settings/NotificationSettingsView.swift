import SwiftUI
import UIKit
import UserNotifications

/// Settings → Notifications (Trilium sync 42+ servers): the server's options, which every device shares, and what
/// this device does with them.
struct NotificationSettingsSection: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if appState.showsNotificationEntryPoints {
            Section {
                NavigationLink {
                    NotificationSettingsView()
                } label: {
                    Label(String(localized: "Notifications", comment: "Main tab: Trilium's notification list"), systemImage: "bell")
                }
            }
        }
    }
}

struct NotificationSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.openURL) private var openURL

    @State private var options: NotificationOptions?
    @State private var isLoading = false
    @State private var isWriting = false
    @State private var errorMessage: String?
    @State private var snoozeText = ""
    @State private var remindersOnDevice = true

    private var profileId: String? { appState.activeProfile?.id }
    private var canEdit: Bool { appState.isOnline && options != nil && !isWriting }
    private var alerts: NotificationAlertCenter { NotificationAlertCenter.shared }

    var body: some View {
        Form {
            if !appState.isOnline {
                Section {
                    Label(
                        String(localized: "Offline — the server’s options can’t be changed now.", comment: "Notification settings: offline"),
                        systemImage: "wifi.slash"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
            deviceSection
            if let options {
                categoriesSection(options)
                alertsSection(options)
                remindersSection(options)
            } else if isLoading {
                Section {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                }
            }
        }
        .navigationTitle(String(localized: "Notifications", comment: "Main tab: Trilium's notification list"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { await alerts.refreshAuthorizationStatus() }
        }
    }

    // MARK: - This device

    private var deviceSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { appState.notificationCenter.isSilent },
                set: { appState.notificationCenter.setSilent($0) }
            )) {
                Text(String(localized: "Silent", comment: "Notifications: silent mode (no banners on this device)"))
            }
            bannerPermissionRow
            Toggle(isOn: Binding(
                get: { remindersOnDevice },
                set: { setRemindersOnDevice($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Reminders on This Device", comment: "Notification settings: set up reminders as iOS notifications"))
                    Text(String(localized: "Reminders ring at their time even while Trinote is closed.", comment: "Notification settings: reminders on device explanation"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(alerts.authorizationStatus == .denied)
        } header: {
            Text(String(localized: "This Device", comment: "Notification settings: section for this device's own choices"))
        } footer: {
            Text(String(localized: "Silent shows no banners and plays no sound for notifications on this device. The list and its badge stay.", comment: "Notification settings: Silent explanation"))
        }
    }

    @ViewBuilder
    private var bannerPermissionRow: some View {
        switch alerts.authorizationStatus {
        case .notDetermined:
            Button(String(localized: "Allow Banners…", comment: "Notification settings: ask iOS for permission to show banners")) {
                Task {
                    await alerts.requestAuthorizationIfNeeded()
                    await appState.rescheduleReminders()
                }
            }
        case .denied:
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(
                    String(localized: "Banners", comment: "Notification settings: iOS permission row"),
                    value: String(localized: "Off in iOS Settings", comment: "Notification settings: banners turned off for Trinote in iOS")
                )
                Button(String(localized: "Open iOS Settings", comment: "Notification settings: open Trinote's page in the Settings app")) {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                }
                .font(.footnote)
            }
        default:
            LabeledContent(
                String(localized: "Banners", comment: "Notification settings: iOS permission row"),
                value: String(localized: "Allowed", comment: "Notification settings: banners allowed")
            )
        }
    }

    // MARK: - Server options

    private var categories: [String] {
        TriliumNotificationConstants.categories(isV0109: TriliumServerCompatibility.usesV0109(appState.serverAppInfo))
    }

    private func categoriesSection(_ options: NotificationOptions) -> some View {
        Section {
            ForEach(categories, id: \.self) { category in
                Toggle(Self.categoryName(category), isOn: Binding(
                    get: { !options.disabledCategories.contains(category) },
                    set: { isOn in
                        var disabled = options.disabledCategories.filter { $0 != category && categories.contains($0) }
                        if !isOn { disabled.append(category) }
                        write(NotificationOptions.disabledCategoriesName, NotificationOptions.categoriesJSON(disabled)) {
                            $0.disabledCategories = disabled
                        }
                    }
                ))
                .disabled(!canEdit)
            }
        } header: {
            Text(String(localized: "Notification Categories", comment: "Notification settings section (Trilium's wording)"))
        } footer: {
            Text(String(localized: "Choose which categories of notifications you want to receive. These options apply on every device.", comment: "Notification settings: categories explanation (Trilium's wording)"))
        }
    }

    private func alertsSection(_ options: NotificationOptions) -> some View {
        Section {
            Toggle(String(localized: "Sound Alerts", comment: "Notification settings (Trilium's wording)"), isOn: Binding(
                get: { options.soundEnabled },
                set: { isOn in
                    write(NotificationOptions.soundEnabledName, isOn ? "true" : "false") { $0.soundEnabled = isOn }
                }
            ))
            .disabled(!canEdit)
        } header: {
            Text(String(localized: "Alerts", comment: "Notification settings section (Trilium's wording)"))
        } footer: {
            Text(String(localized: "Plays a sound with a notification’s banner, on every device. To silence one device, turn on Silent.", comment: "Notification settings: sound explanation (adapted from Trilium)"))
        }
    }

    private func remindersSection(_ options: NotificationOptions) -> some View {
        Section {
            NavigationLink {
                ReminderTimeZonePicker(selection: options.reminderTimeZone) { zone in
                    write(NotificationOptions.reminderTimeZoneName, zone) { $0.reminderTimeZone = zone }
                }
            } label: {
                LabeledContent(
                    String(localized: "Time Zone", comment: "Notification settings: reminder time zone (Trilium's wording)"),
                    value: options.reminderTimeZone.isEmpty
                        ? String(localized: "Not set", comment: "Notification settings: no reminder time zone (Trilium's wording)")
                        : options.reminderTimeZone
                )
            }
            .disabled(!canEdit)
            if options.reminderTimeZone != TimeZone.current.identifier {
                Button(String(localized: "Use This Device’s Time Zone", comment: "Notification settings: set the reminder zone to the device's")) {
                    let zone = TimeZone.current.identifier
                    write(NotificationOptions.reminderTimeZoneName, zone) { $0.reminderTimeZone = zone }
                }
                .disabled(!canEdit)
            }
            DatePicker(
                String(localized: "All-Day Reminders", comment: "Notification settings: time of reminders without a time (Trilium's wording)"),
                selection: Binding(
                    get: { Self.date(fromClock: options.reminderAllDayTime) },
                    set: { date in
                        let clock = Self.clock(from: date)
                        guard clock != options.reminderAllDayTime else { return }
                        write(NotificationOptions.reminderAllDayTimeName, clock) { $0.reminderAllDayTime = clock }
                    }
                ),
                displayedComponents: .hourAndMinute
            )
            .disabled(!canEdit)
            if options.hasDefaultSnooze == true { defaultSnoozeRows(options) }
        } header: {
            Text(String(localized: "Reminders", comment: "Notification category title (Trilium's wording)"))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if options.reminderTimeZone.isEmpty {
                    Text(String(localized: "No reminder is shown until a time zone is set.", comment: "Notification settings (Trilium's wording)"))
                } else if options.timeZone == nil {
                    Text(String(localized: "This time zone is unknown, so no reminder is shown. Choose another one.", comment: "Notification settings (Trilium's wording)"))
                } else {
                    Text(String(localized: "Reminders follow this time zone on every device.", comment: "Notification settings (Trilium's wording)"))
                }
                if options.hasDefaultSnooze == true {
                    Text(String(localized: "All-day reminders show at this time. Snooze offers the default snooze when a reminder sets none.", comment: "Notification settings: all-day time and default snooze explanation (adapted from Trilium)"))
                } else {
                    Text(String(localized: "All-day reminders show at this time.", comment: "Notification settings: all-day time explanation"))
                }
            }
        }
    }

    /// Only servers that have the option (see `NotificationOptions.reminderDefaultSnoozeName`).
    @ViewBuilder
    private func defaultSnoozeRows(_ options: NotificationOptions) -> some View {
        HStack {
            Text(String(localized: "Default Snooze", comment: "Notification settings (Trilium's wording)"))
            Spacer()
            TextField(NotificationOptions.defaultSnooze, text: $snoozeText)
                .multilineTextAlignment(.trailing)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { saveSnooze(options) }
                .frame(maxWidth: 140)
        }
        .disabled(!canEdit)
        if !snoozeText.isEmpty, ReminderDuration.parse(snoozeText, kind: .snooze) == nil {
            Text(String(localized: "Enter a delay such as 10m, 1h 30m or 1d.", comment: "Snooze refused: unreadable delay (Trilium's wording)"))
                .font(.footnote)
                .foregroundStyle(.red)
        } else if snoozeText.trimmingCharacters(in: .whitespaces) != options.reminderDefaultSnooze, !snoozeText.isEmpty {
            Button(String(localized: "Save Default Snooze", comment: "Notification settings: save the typed default snooze")) {
                saveSnooze(options)
            }
            .disabled(!canEdit)
        }
    }

    // MARK: - Reading and writing

    private func load() async {
        guard let profileId else { return }
        remindersOnDevice = ReminderScheduler.isEnabled(profileId: profileId)
        await alerts.refreshAuthorizationStatus()
        // The last reading first, so the screen isn't empty offline.
        if options == nil, UserDefaults.standard.object(forKey: "notifications.options.\(profileId)") != nil {
            options = NotificationOptions.cached(profileId: profileId)
            snoozeText = options?.reminderDefaultSnooze ?? ""
        }
        guard appState.isOnline else { return }
        isLoading = true
        defer { isLoading = false }
        if let fresh = await appState.refreshNotificationOptions() {
            options = fresh
            snoozeText = fresh.reminderDefaultSnooze
            errorMessage = nil
        } else if options == nil {
            errorMessage = String(localized: "Couldn’t read the notification options.", comment: "Notification settings: options read failed")
        }
    }

    private func write(_ name: String, _ value: String, apply: @escaping (inout NotificationOptions) -> Void) {
        guard let client = appState.client, let profileId, var updated = options else { return }
        let previous = updated
        apply(&updated)
        options = updated
        isWriting = true
        errorMessage = nil
        Task {
            defer { isWriting = false }
            do {
                try await client.updateOptions([name: value])
                updated.save(profileId: profileId)
                if [NotificationOptions.reminderTimeZoneName, NotificationOptions.reminderAllDayTimeName, NotificationOptions.disabledCategoriesName].contains(name) {
                    await appState.rescheduleReminders()
                }
            } catch {
                options = previous
                errorMessage = APIError.from(error).localizedDescription
            }
        }
    }

    private func saveSnooze(_ options: NotificationOptions) {
        let text = snoozeText.trimmingCharacters(in: .whitespaces)
        guard ReminderDuration.parse(text, kind: .snooze) != nil, text != options.reminderDefaultSnooze else { return }
        write(NotificationOptions.reminderDefaultSnoozeName, text) { $0.reminderDefaultSnooze = text }
    }

    private func setRemindersOnDevice(_ enabled: Bool) {
        guard let profileId else { return }
        remindersOnDevice = enabled
        ReminderScheduler.setEnabled(enabled, profileId: profileId)
        Task {
            if enabled {
                await appState.rescheduleReminders()
            } else {
                await ReminderScheduler.shared.removeScheduled(profileId: profileId, keeping: [])
            }
        }
    }

    static func categoryName(_ category: String) -> String {
        switch category {
        case "reminder": String(localized: "Reminders", comment: "Notification category title (Trilium's wording)")
        case "security": String(localized: "Security", comment: "Notification category in settings (Trilium's wording)")
        case "softwareUpdate": String(localized: "Software Updates", comment: "Notification category in settings (Trilium's wording)")
        default: String(localized: "General", comment: "Notification category in settings (Trilium's wording)")
        }
    }

    /// `HH:mm` on today's date in this device's calendar (only the hour and minute are read back).
    static func date(fromClock clock: String) -> Date {
        let parts = clock.split(separator: ":").compactMap { Int($0) }
        let hour = parts.first ?? 9
        let minute = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now) ?? .now
    }

    static func clock(from date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 9, parts.minute ?? 0)
    }
}

/// The reminder zone: every zone this device knows, searchable.
private struct ReminderTimeZonePicker: View {
    let selection: String
    let onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var zones: [String] {
        let all = (TimeZone.knownTimeZoneIdentifiers + ["UTC"]).reduce(into: [String]()) { list, zone in
            if !list.contains(zone) { list.append(zone) }
        }
        let filtered = query.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(query.replacingOccurrences(of: " ", with: "_")) }
        return filtered.sorted()
    }

    var body: some View {
        List(zones, id: \.self) { zone in
            Button {
                onPick(zone)
                dismiss()
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(zone.replacingOccurrences(of: "_", with: " "))
                            .foregroundStyle(.primary)
                        if let name = TimeZone(identifier: zone)?.localizedName(for: .generic, locale: .current) {
                            Text(name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if zone == selection {
                        Image(systemName: "checkmark")
                            .foregroundStyle(Color.accentColor)
                    }
                }
            }
        }
        .searchable(text: $query)
        .navigationTitle(String(localized: "Time Zone", comment: "Notification settings: reminder time zone (Trilium's wording)"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
