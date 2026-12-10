import SwiftUI

/// Fetches a Trilium sync 42+ server's sync secret (`GET /api/setup/sync-seed`), which its sync routes need.
///
/// Two uses: right after a two-factor sign-in, where the password is known and only the next code is asked for
/// (Trilium takes each code once, so the sign-in's code can't be used again); and from Settings, after an SSO
/// sign-in, a skipped step or a secret the server no longer takes, where the password is asked for too.
struct FinishConnectingSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    /// The sign-in's password, when this follows a two-factor sign-in.
    let knownPassword: String?
    /// `false` when the first sync's choices follow in the same sheet (`ServerSetupSheet`): finishing or skipping then
    /// leads on to them instead of closing the sheet, and a swipe can't close it.
    var closesWhenDone = true

    @State private var password = ""
    @State private var code = ""
    /// The server asked for a code (or the sign-in had two-factor on).
    @State private var asksForCode: Bool
    /// The code field takes letters: a recovery code, or the words of `TRILIUM_RESET_SECOND_FACTOR`.
    @State private var usesRecoveryCode = false
    @State private var isWorking = false
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private enum Field { case password, code }

    init(knownPassword: String?, closesWhenDone: Bool = true) {
        self.knownPassword = knownPassword
        self.closesWhenDone = closesWhenDone
        _asksForCode = State(initialValue: knownPassword != nil)
    }

    private var canSubmit: Bool {
        guard !isWorking else { return false }
        if knownPassword == nil, password.isEmpty { return false }
        if asksForCode, code.trimmingCharacters(in: .whitespaces).isEmpty { return false }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(explanation)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if knownPassword == nil {
                    Section {
                        SecureField(
                            String(localized: "Trilium Password", comment: "Finish Connecting: password field"),
                            text: $password
                        )
                        .textContentType(.password)
                        .focused($focusedField, equals: .password)
                        .submitLabel(asksForCode ? .next : .go)
                        .onSubmit { asksForCode ? (focusedField = .code) : submit() }
                    }
                }

                if asksForCode {
                    Section {
                        TextField(
                            usesRecoveryCode
                                ? String(localized: "Recovery code", comment: "Finish Connecting: code field with letters")
                                : String(localized: "6-digit code", comment: "TOTP field"),
                            text: $code
                        )
                        .keyboardType(usesRecoveryCode ? .asciiCapable : .numberPad)
                        .textContentType(usesRecoveryCode ? nil : .oneTimeCode)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.body.monospaced())
                        .focused($focusedField, equals: .code)
                        .onSubmit { submit() }

                        Button(
                            usesRecoveryCode
                                ? String(localized: "Use an Authenticator Code", comment: "Switches the code field back to digits")
                                : String(localized: "Use a Recovery Code", comment: "Switches the code field to letters")
                        ) {
                            usesRecoveryCode.toggle()
                            code = ""
                            focusedField = .code
                        }
                        .font(.callout)
                    } footer: {
                        Text(String(
                            localized: "Trilium takes each code once. If the code you signed in with is still showing, wait for the next one.",
                            comment: "Finish Connecting: why a new code is needed"
                        ))
                    }
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }

                Section {
                    Button(action: submit) {
                        HStack {
                            Spacer()
                            if isWorking {
                                ProgressView()
                            } else {
                                Text(String(localized: "Finish Connecting", comment: "Finish Connecting: submit button"))
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .navigationTitle(String(localized: "Finish Connecting", comment: "Finish Connecting sheet title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Not Now", comment: "Finish Connecting: skip button")) {
                        appState.skipPendingSyncConnection()
                        if closesWhenDone { dismiss() }
                    }
                    .disabled(isWorking)
                }
            }
            .onAppear {
                focusedField = knownPassword == nil ? .password : .code
            }
        }
        .interactiveDismissDisabled(isWorking || !closesWhenDone)
    }

    private var explanation: String {
        if knownPassword != nil {
            return String(
                localized: "To sync changes made elsewhere, this server needs one more code from your authenticator.",
                comment: "Finish Connecting: after a two-factor sign-in"
            )
        }
        return String(
            localized: "To sync changes made elsewhere, this server needs your Trilium password once. Until then, changes made elsewhere load when you open notes.",
            comment: "Finish Connecting: from Settings"
        )
    }

    private func submit() {
        guard canSubmit else { return }
        let password = knownPassword ?? self.password
        let code = asksForCode ? code.trimmingCharacters(in: .whitespaces) : nil
        isWorking = true
        errorMessage = nil
        Task {
            defer { isWorking = false }
            do {
                try await appState.finishSyncConnection(password: password, code: code)
                if closesWhenDone { dismiss() }
            } catch {
                handle(APIError.from(error))
            }
        }
    }

    private func handle(_ error: APIError) {
        switch error {
        case .totpRequired:
            asksForCode = true
            code = ""
            focusedField = .code
            errorMessage = nil
        case .totpInvalid:
            code = ""
            focusedField = .code
            errorMessage = error.localizedDescription
        case .secondFactorRefused(let refusal):
            if refusal == .removed { usesRecoveryCode = true }
            code = ""
            errorMessage = refusal.message
        case .syncLoginRefused(.wrongPassword):
            password = ""
            focusedField = .password
            errorMessage = error.localizedDescription
        case .cancelled:
            break
        default:
            errorMessage = error.localizedDescription
        }
    }
}
