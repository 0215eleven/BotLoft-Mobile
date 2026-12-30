import SwiftUI

struct DecisionInboxView: View {
    @Bindable var store: BotLoftStore
    let ignoredIds: Set<String>
    let onIgnore: (String) -> Void
    let onOpen: (DecisionInboxItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pendingRetry: DecisionInboxItem?
    @State private var checkingId: String?

    private var visibleItems: [DecisionInboxItem] {
        store.decisionInboxItems.filter { !ignoredIds.contains($0.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                if visibleItems.isEmpty {
                    ContentUnavailableView("All caught up", systemImage: "tray", description: Text("No replies or sign-ins need attention."))
                }
                ForEach(visibleItems) { item in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(item.title).font(.headline)
                        Text(item.detail).font(.subheadline).foregroundStyle(.secondary)
                        HStack {
                            Button("Open") { dismiss(); onOpen(item) }
                            if case .unconfirmed = item.kind {
                                Button(checkingId == item.id ? "Checking…" : "Check original") {
                                    checkingId = item.id
                                    Task {
                                        await store.reconcileInboxItem(item)
                                        checkingId = nil
                                    }
                                }.disabled(checkingId != nil)
                            }
                            if item.canRetry {
                                Button("Retry") { pendingRetry = item }
                            }
                            Spacer(minLength: 4)
                            Button("Ignore") { onIgnore(item.id) }
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Decision Inbox")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
        }
        .confirmationDialog("Retry this request?", isPresented: Binding(
            get: { pendingRetry != nil }, set: { if !$0 { pendingRetry = nil } }
        ), titleVisibility: .visible) {
            Button("Retry; this may send twice") {
                if let pendingRetry, store.retryInboxItem(pendingRetry) { onIgnore(pendingRetry.id) }
                pendingRetry = nil
            }
            Button("Cancel", role: .cancel) { pendingRetry = nil }
        } message: {
            Text("Only retry after checking the original chat. Unconfirmed turns cannot be resent here.")
        }
    }
}
