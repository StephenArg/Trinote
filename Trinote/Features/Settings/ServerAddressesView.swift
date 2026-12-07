import SwiftUI
import UIKit

/// A server's External URL and optional Internal URL, with the home Wi-Fi networks the Internal URL is used on
/// (issue #6, like Home Assistant's companion app). Without an Internal URL nothing here changes how the app
/// connects, and Location access is never asked for.
struct ServerAddressesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppState.self) private var appState

    let profile: ServerProfile

    @State private var scheme: AuthViewModel.URLScheme = .http
    @State private var internalAddress = ""
    @State private var networkNames: [String] = []
    @State private var newNetworkName = ""
    @State private var useOnVPN = false
    @State private var wifiAccess: WiFiNameAccess = .notAsked
    @State private var currentNetworkMessage: String?
    @State private var isTesting = false
    @State private var testResult: AppState.InternalAddressTestResult?
    @State private var errorMessage: String?
    @State private var didLoad = false

    private var networkInfo: CurrentNetworkReading { appState.networkInfo }

    private var trimmedInternalAddress: String {
        internalAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasInternalAddress: Bool { !trimmedInternalAddress.isEmpty }

    /// The Internal URL as it will be saved, or nil while the field is empty.
    private var internalURLString: String? {
        guard hasInternalAddress else { return nil }
        return ServerProfile.normalize(scheme.rawValue + trimmedInternalAddress)
    }

    var body: some View {
        NavigationStack {
            Form {
                externalSection
                internalSection
                networksSection
                vpnSection
                testSection
            }
            .navigationTitle(String(localized: "Server Addresses", comment: "Server Addresses settings title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", comment: "Dismiss sheet")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save", comment: "Save server addresses")) { save() }
                }
            }
            .onAppear(perform: loadIfNeeded)
            .onChange(of: scenePhase) { _, phase in
                // Back from iOS Settings with Location access changed.
                if phase == .active, hasInternalAddress { wifiAccess = networkInfo.wifiNameAccess }
            }
            .onChange(of: internalAddress) { _, _ in testResult = nil }
            .onChange(of: hasInternalAddress) { _, has in
                if has { wifiAccess = networkInfo.wifiNameAccess }
            }
            .onChange(of: scheme) { _, _ in testResult = nil }
            .alert(
                String(localized: "Error", comment: "Settings error"),
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button(String(localized: "OK", comment: "Dismiss alert")) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    // MARK: - Sections

    private var externalSection: some View {
        Section {
            Text(profile.normalizedBaseURL)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        } header: {
            Text(String(localized: "External URL", comment: "Server Addresses section: the address used away from home"))
        } footer: {
            Text(String(
                localized: "Used everywhere except on your home networks, and whenever the Internal URL doesn't answer.",
                comment: "Server Addresses: External URL footer"
            ))
        }
    }

    private var internalSection: some View {
        Section {
            HStack(spacing: 8) {
                Picker(String(localized: "Scheme", comment: "Server Addresses: http or https picker"), selection: $scheme) {
                    ForEach(AuthViewModel.URLScheme.allCases, id: \.self) { scheme in
                        Text(scheme.rawValue).tag(scheme)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()

                TextField(
                    String(localized: "192.168.1.100:8080", comment: "Server Addresses: Internal URL placeholder"),
                    text: $internalAddress
                )
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: internalAddress) { _, value in stripPastedScheme(value) }
            }
        } header: {
            Text(String(localized: "Internal URL", comment: "Server Addresses section: the address used at home"))
        } footer: {
            Text(String(
                localized: "Optional. The same Trilium server's address on your home network. Leave empty to always use the External URL.",
                comment: "Server Addresses: Internal URL footer"
            ))
        }
    }

    private var networksSection: some View {
        Section {
            ForEach(networkNames, id: \.self) { name in
                Label(name, systemImage: "wifi")
            }
            .onDelete { networkNames.remove(atOffsets: $0) }

            HStack {
                TextField(
                    String(localized: "Network Name", comment: "Server Addresses: Wi-Fi network name field"),
                    text: $newNetworkName
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit(addTypedNetwork)
                Button(String(localized: "Add", comment: "Server Addresses: add a typed Wi-Fi network")) {
                    addTypedNetwork()
                }
                .disabled(newNetworkName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            Button {
                Task { await addCurrentNetwork() }
            } label: {
                Label(
                    String(localized: "Add Current Network", comment: "Server Addresses: add the Wi-Fi network the phone is on"),
                    systemImage: "wifi.circle"
                )
            }

            if let currentNetworkMessage {
                Text(currentNetworkMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if hasInternalAddress, wifiAccess == .denied || wifiAccess == .approximate {
                Button(String(localized: "Open Settings", comment: "Server Addresses: open iOS Settings for Location access")) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
        } header: {
            Text(String(localized: "Home Wi-Fi Networks", comment: "Server Addresses section: networks the Internal URL is used on"))
        } footer: {
            Text(networksFooter)
        }
        .disabled(!hasInternalAddress)
    }

    private var networksFooter: String {
        guard hasInternalAddress else {
            return String(
                localized: "Add an Internal URL to use it on these networks.",
                comment: "Server Addresses: footer while the Internal URL is empty"
            )
        }
        switch wifiAccess {
        case .denied:
            return String(
                localized: "Location access is off, so Trinote can't see the Wi-Fi network's name and uses the External URL.",
                comment: "Server Addresses: footer when Location access is denied"
            )
        case .approximate:
            return String(
                localized: "Trinote has only approximate location, so iOS hides the Wi-Fi network's name and Trinote uses the External URL. Turn on Precise Location for Trinote in Settings.",
                comment: "Server Addresses: footer when only approximate location is allowed"
            )
        case .notAsked, .allowed:
            return String(
                localized: "On these networks Trinote tries the Internal URL first. iOS shares the Wi-Fi network's name only with apps that have Location access; Trinote uses it for nothing else.",
                comment: "Server Addresses: footer explaining home networks and Location access"
            )
        }
    }

    private var vpnSection: some View {
        Section {
            Toggle(
                String(localized: "Use Internal URL While a VPN Is On", comment: "Server Addresses: VPN toggle"),
                isOn: $useOnVPN
            )
        } footer: {
            Text(String(
                localized: "iOS doesn't tell apps whether a VPN is on, so Trinote guesses from the phone's network connections. When the Internal URL doesn't answer, the External URL is used.",
                comment: "Server Addresses: VPN toggle footer"
            ))
        }
        .disabled(!hasInternalAddress)
    }

    private var testSection: some View {
        Section {
            Button {
                Task { await testInternalURL() }
            } label: {
                HStack {
                    Text(String(localized: "Test Internal URL", comment: "Server Addresses: test button"))
                    if isTesting {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isTesting || !appState.hasNetwork)

            if let testResult {
                Label(testResultText(testResult), systemImage: testResult == .signedIn ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(testResult == .signedIn ? .green : .orange)
            }
        }
        .disabled(!hasInternalAddress)
    }

    // MARK: - Actions

    private func loadIfNeeded() {
        guard !didLoad else { return }
        didLoad = true
        let stored = profile.normalizedInternalBaseURL ?? ""
        if stored.lowercased().hasPrefix("https://") {
            scheme = .https
            internalAddress = String(stored.dropFirst(8))
        } else if stored.lowercased().hasPrefix("http://") {
            scheme = .http
            internalAddress = String(stored.dropFirst(7))
        } else {
            scheme = .http
            internalAddress = stored
        }
        networkNames = profile.homeWiFiNames
        useOnVPN = profile.useInternalURLOnVPN
        // Without an Internal URL Core Location isn't touched; the status is read once one is typed.
        if hasInternalAddress { wifiAccess = networkInfo.wifiNameAccess }
    }

    /// A pasted `http://…` or `https://…` sets the picker instead of staying in the field.
    private func stripPastedScheme(_ value: String) {
        let lower = value.lowercased()
        if lower.hasPrefix("https://") {
            scheme = .https
            internalAddress = String(value.dropFirst(8))
        } else if lower.hasPrefix("http://") {
            scheme = .http
            internalAddress = String(value.dropFirst(7))
        }
    }

    private func addTypedNetwork() {
        addNetwork(newNetworkName)
        newNetworkName = ""
    }

    private func addNetwork(_ raw: String) {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !networkNames.contains(name) else { return }
        networkNames.append(name)
    }

    private func addCurrentNetwork() async {
        currentNetworkMessage = nil
        var access = networkInfo.wifiNameAccess
        if access == .notAsked {
            access = await networkInfo.requestWiFiNameAccess()
        }
        wifiAccess = access
        guard access == .allowed else { return }
        if let name = await networkInfo.currentWiFiName() {
            addNetwork(name)
        } else {
            currentNetworkMessage = String(
                localized: "The phone isn't on a Wi-Fi network right now.",
                comment: "Server Addresses: Add Current Network found no Wi-Fi name"
            )
        }
    }

    private func testInternalURL() async {
        guard let string = internalURLString, let url = URL(string: string), url.host != nil else {
            errorMessage = invalidAddressMessage
            return
        }
        isTesting = true
        testResult = nil
        testResult = await appState.testInternalAddress(url, for: profile)
        isTesting = false
    }

    private func testResultText(_ result: AppState.InternalAddressTestResult) -> String {
        switch result {
        case .signedIn:
            return String(
                localized: "Reached the server and the sign-in works there.",
                comment: "Server Addresses: Internal URL test succeeded"
            )
        case .refused:
            return String(
                localized: "A server answered but didn't accept this sign-in. Check that it's the same Trilium server.",
                comment: "Server Addresses: Internal URL test reached a server that refused the session"
            )
        case .unreachable(let message):
            return String(
                format: String(
                    localized: "Couldn't reach the Internal URL: %@",
                    comment: "Server Addresses: Internal URL test failed; %@ is the error"
                ),
                locale: .current,
                message
            )
        case .noSession:
            return String(
                localized: "Sign in to this server first.",
                comment: "Server Addresses: Internal URL test without a stored session"
            )
        }
    }

    private var invalidAddressMessage: String {
        String(
            localized: "Enter a valid Internal URL, such as 192.168.1.100:8080.",
            comment: "Server Addresses: invalid Internal URL"
        )
    }

    private func save() {
        let newInternal: String?
        if let string = internalURLString {
            guard let url = URL(string: string), url.host != nil else {
                errorMessage = invalidAddressMessage
                return
            }
            guard string != profile.normalizedBaseURL else {
                errorMessage = String(
                    localized: "The Internal URL is the same as the External URL.",
                    comment: "Server Addresses: Internal URL equals External URL"
                )
                return
            }
            newInternal = string
        } else {
            newInternal = nil
        }
        let pendingName = newNetworkName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !pendingName.isEmpty { addNetwork(pendingName) }

        let changed = profile.normalizedInternalBaseURL != newInternal
            || profile.homeWiFiNames != networkNames
            || profile.useInternalURLOnVPN != useOnVPN
        guard changed else {
            dismiss()
            return
        }
        profile.internalBaseURL = newInternal
        // Kept while the Internal URL is empty, so typing it again brings them back.
        profile.homeWiFiNames = networkNames
        profile.useInternalURLOnVPN = useOnVPN
        do {
            try PersistenceManager.shared.saveProfile(profile)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        if profile.id == appState.activeProfile?.id {
            Task { await appState.serverAddressesChanged() }
        }
        dismiss()
    }
}
