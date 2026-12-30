import SwiftUI

struct AntigravityRelaySetupSheet: View {
    @Bindable var store: BotLoftStore
    let onDismiss: () -> Void

    @State private var address: String
    @State private var token = ""
    @State private var agent: String
    @State private var working = false
    @State private var error: String?

    init(store: BotLoftStore, onDismiss: @escaping () -> Void) {
        self._store = Bindable(store)
        self.onDismiss = onDismiss
        self._address = State(initialValue: store.antigravityRelayCredentials?.baseURL ?? "")
        self._agent = State(initialValue: store.antigravityRelayAgent)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Your HTTPS relay") {
                    TextField("https://your-relay.example", text: $address)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    SecureField(store.antigravityRelayCredentials == nil ? "Bearer token" : "Bearer token (leave blank to keep current)", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Agent hint (optional)", text: $agent)
                        .textInputAutocapitalization(.never)
                }
                Section {
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            Text("Verify and Save")
                            if working { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(working || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Add web fallback") {
                        _ = store.ensureStandaloneWebBot(for: .antigravity)
                        onDismiss()
                    }
                } footer: {
                    Text("The relay runs on your server. Only its HTTPS URL and bearer token are saved on this iPhone; the token stays in Keychain.")
                }
                if let error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .navigationTitle("Antigravity Relay")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Close", action: onDismiss) } }
        }
    }

    private func connect() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            let existing = store.antigravityRelayCredentials
            let effectiveToken = token.isEmpty && existing?.baseURL == address.trimmingCharacters(in: .whitespacesAndNewlines)
                ? (existing?.token ?? "") : token
            let credentials = try AntigravityRelayCredentials(baseURL: address, token: effectiveToken)
            try await AntigravityRelayClient.shared.verify(credentials)
            guard store.completeAntigravityRelaySetup(credentials) else {
                throw AntigravityRelayError.invalidConfiguration
            }
            store.antigravityRelayAgent = String(agent.prefix(80))
            onDismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
