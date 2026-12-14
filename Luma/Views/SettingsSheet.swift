import SwiftData
import SwiftUI
import UIKit

/// Personal API Keys & Device Preferences sheet.
/// Keys are stored in iOS Keychain (no accounts or backend required for Sideloadly personal installs),
/// with optional build-time defaults from `Secrets.xcconfig`.
struct SettingsSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var onBeforeLedgerReset: (() -> Void)? = nil

    @State private var keyStore = APIKeyStore.shared

    @State private var revealedSlots: Set<APIKeyStore.KeySlot> = []
    @State private var cacheCount: Int = 0
    @State private var cacheSizeText: String = "0 KB"
    @State private var testStatus: TestStatus = .idle
    @State private var importFeedback: String?
    @State private var showResetConfirmation = false
    @State private var showSampleConfirmation = false
    @State private var persistenceError: String?

    private nonisolated enum TestStatus: Equatable {
        case idle
        case testing
        case success
        case failure(String)
    }

    private var selectedModelLabel: String {
        APIKeyStore.recommendedModels.first(where: { $0.id == keyStore.nebiusModelID })?.label
            ?? keyStore.nebiusModelID
    }

    private var reasoningEffortLabel: String {
        switch keyStore.reasoningEffort.lowercased() {
        case "none", "off", "": "Off (Fastest)"
        default: keyStore.reasoningEffort.capitalized
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeaderView(title: "API Keys & Settings", onClose: { dismiss() })

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    introBanner
                    coreAISection
                    logoProvidersSection
                    quickActionsSection
                    storageSection
                }
                .padding(.top, 12)
                .padding(.bottom, 44)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(LumaColor.ground.ignoresSafeArea())
        .task {
            await refreshCacheStats()
        }
        .confirmationDialog(
            "Load sample Pakistani accounts & transactions?",
            isPresented: $showSampleConfirmation,
            titleVisibility: .visible
        ) {
            Button("Load Sample Data") {
                onBeforeLedgerReset?()
                do {
                    try LedgerOperations.loadSampleData(in: modelContext)
                    dismiss()
                } catch {
                    persistenceError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces your current local accounts and transactions with demo data.")
        }
        .confirmationDialog(
            "Reset all local accounts & transactions?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Everything", role: .destructive) {
                onBeforeLedgerReset?()
                do {
                    try LedgerOperations.resetToDefaultAccount(in: modelContext)
                    dismiss()
                } catch {
                    persistenceError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your API keys in Keychain will remain untouched.")
        }
        .alert("Couldn't Update Data", isPresented: Binding(
            get: { persistenceError != nil },
            set: { if !$0 { persistenceError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(persistenceError ?? "")
        }
    }

    // MARK: - Sections

    private var introBanner: some View {
        Text("Keys are stored locally in your iPhone’s Keychain with no user account needed. You can also paste a JSON snippet or pre-fill them via Secrets.xcconfig before building your IPA.")
            .font(.system(size: 13))
            .lineSpacing(3)
            .foregroundStyle(LumaColor.ink2)
            .padding(.horizontal, 20)
    }

    private var coreAISection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("AI & Voice (Required)")

            VStack(spacing: 0) {
                keyRow(for: .nebius, showDivider: true)
                keyRow(for: .assemblyAI, showDivider: true)

                Menu {
                    ForEach(APIKeyStore.recommendedModels, id: \.id) { preset in
                        Button {
                            LumaHaptics.selection()
                            keyStore.nebiusModelID = preset.id
                            if preset.id.hasPrefix("zai-org/GLM") && keyStore.reasoningEffort == "none" {
                                keyStore.reasoningEffort = "high"
                            }
                        } label: {
                            if keyStore.nebiusModelID == preset.id {
                                Label(preset.label, systemImage: "checkmark")
                            } else {
                                Text(preset.label)
                            }
                        }
                    }
                    if !APIKeyStore.recommendedModels.contains(where: { $0.id == keyStore.nebiusModelID }) {
                        Divider()
                        Button {
                            LumaHaptics.selection()
                        } label: {
                            Label(keyStore.nebiusModelID, systemImage: "checkmark")
                        }
                    }
                } label: {
                    LumaListRow(
                        label: "LLM Model",
                        value: selectedModelLabel,
                        showChevron: true,
                        showDivider: true
                    )
                }
                .buttonStyle(LumaRowButtonStyle())

                Menu {
                    ForEach(["none", "low", "medium", "high"], id: \.self) { level in
                        Button {
                            LumaHaptics.selection()
                            keyStore.reasoningEffort = level
                        } label: {
                            let label = level == "none" ? "Off (Fastest)" : level.capitalized
                            if keyStore.reasoningEffort == level {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                } label: {
                    LumaListRow(
                        label: "Reasoning Effort",
                        value: reasoningEffortLabel,
                        showChevron: true,
                        showDivider: false
                    )
                }
                .buttonStyle(LumaRowButtonStyle())
            }
            .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    private var logoProvidersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Logo Discovery (Optional)")

            VStack(spacing: 0) {
                keyRow(for: .firecrawl, showDivider: true)
                keyRow(for: .exa, showDivider: true)
                keyRow(for: .contextDev, showDivider: false)
            }
            .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
            .padding(.horizontal, 16)

            Text("Luma searches Firecrawl \u{2192} Exa \u{2192} App Store & official icons first, and only calls Context.dev if nothing else finds a logo. All logos are cached on-device.")
                .font(.system(size: 12))
                .lineSpacing(2)
                .foregroundStyle(LumaColor.ink2)
                .padding(.horizontal, 24)
        }
    }

    private var quickActionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Quick Setup & Verify")

            VStack(spacing: 10) {
                LumaCapsuleButton(
                    title: testStatus == .testing ? "Testing \(selectedModelLabel)…" : "Test Nebius Connection",
                    tone: .primary,
                    isDisabled: !keyStore.hasLLMKey || testStatus == .testing
                ) {
                    runConnectionTest()
                }

                LumaCapsuleButton(
                    title: "Paste Keys JSON from Clipboard",
                    tone: .secondary
                ) {
                    pasteJSONFromClipboard()
                }
            }
            .padding(.horizontal, 16)

            if case .success = testStatus {
                Label("Connected to Nebius Token Factory (\(keyStore.nebiusModelID))", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LumaColor.income)
                    .padding(.horizontal, 24)
            } else if case .failure(let msg) = testStatus {
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LumaColor.spend)
                    .padding(.horizontal, 24)
            }

            if let feedback = importFeedback {
                Text(feedback)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(LumaColor.ink2)
                    .padding(.horizontal, 24)
            }
        }
    }

    private var storageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Device Cache & Data")

            VStack(spacing: 0) {
                Button {
                    Task {
                        await LogoCache.shared.clearAll()
                        await refreshCacheStats()
                    }
                } label: {
                    LumaListRow(
                        label: "Clear Logo Cache",
                        value: "\(cacheCount) logos · \(cacheSizeText)",
                        showChevron: false,
                        showDivider: true
                    )
                }
                .buttonStyle(LumaRowButtonStyle())

                Button {
                    showSampleConfirmation = true
                } label: {
                    LumaListRow(
                        label: "Load Sample Data",
                        value: "Demo",
                        showChevron: true,
                        showDivider: true
                    )
                }
                .buttonStyle(LumaRowButtonStyle())

                Button {
                    showResetConfirmation = true
                } label: {
                    LumaListRow(
                        label: "Reset Ledger Data",
                        value: "Clear",
                        valueColor: LumaColor.spend,
                        showChevron: false,
                        showDivider: false
                    )
                }
                .buttonStyle(LumaRowButtonStyle())
            }
            .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Helpers

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(LumaColor.ink2)
            .padding(.horizontal, 24)
    }

    private func keyRow(for slot: APIKeyStore.KeySlot, showDivider: Bool) -> some View {
        let isRevealed = revealedSlots.contains(slot)
        let binding = Binding<String>(
            get: { keyStore.value(for: slot) },
            set: { keyStore.setValue($0, for: slot) }
        )
        let isConfigured = !keyStore.value(for: slot).isEmpty

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isConfigured ? LumaColor.income : LumaColor.ink3)
                    .frame(width: 7, height: 7)
                Text(slot.displayName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(LumaColor.ink)
                Spacer()
                Button {
                    if isRevealed {
                        revealedSlots.remove(slot)
                    } else {
                        revealedSlots.insert(slot)
                    }
                } label: {
                    Image(systemName: isRevealed ? "eye.slash" : "eye")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LumaColor.ink2)
                }
            }

            Text(slot.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(LumaColor.ink2)

            Group {
                if isRevealed {
                    TextField("Paste API key", text: binding)
                } else {
                    SecureField("Paste API key", text: binding)
                }
            }
            .font(.system(size: 14, design: .monospaced))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(LumaColor.surface2, in: RoundedRectangle(cornerRadius: LumaRadius.sm, style: .continuous))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(LumaColor.surface)
        .overlay(alignment: .bottom) {
            if showDivider {
                Rectangle()
                    .fill(LumaColor.line)
                    .frame(height: 0.5)
                    .padding(.leading, 16)
            }
        }
    }

    private func runConnectionTest() {
        testStatus = .testing
        let key = keyStore.value(for: .nebius)
        let model = keyStore.nebiusModelID
        let effort = keyStore.reasoningEffort
        Task {
            do {
                try await NebiusLLMService().testConnection(apiKey: key, model: model, reasoningEffort: effort)
                LumaHaptics.success()
                testStatus = .success
            } catch {
                LumaHaptics.error()
                testStatus = .failure(error.localizedDescription)
            }
        }
    }

    private func pasteJSONFromClipboard() {
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            LumaHaptics.warning()
            importFeedback = "Clipboard is empty. Copy a JSON object like {\"nebius\":\"...\",\"assemblyai\":\"...\"} first."
            return
        }
        let count = keyStore.importFromJSON(text)
        if count > 0 {
            LumaHaptics.success()
            importFeedback = "Imported \(count) API \(count == 1 ? "key" : "keys") into Keychain."
        } else {
            LumaHaptics.error()
            importFeedback = "Couldn't read keys from clipboard. Use JSON keys: nebius, assemblyai, firecrawl, exa, contextdev."
        }
    }

    private func refreshCacheStats() async {
        let stats = await LogoCache.shared.stats()
        cacheCount = stats.count
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB]
        formatter.countStyle = .file
        cacheSizeText = formatter.string(fromByteCount: stats.bytes)
    }
}
