import PhotosUI
import SwiftData
import SwiftUI
import UIKit

/// Create or edit an account matching `09 Add Account — Light / Dark`,
/// featuring live debounced bank/wallet logo discovery and on-device caching.
struct AccountFormSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)])
    private var allAccounts: [Account]

    let editingAccount: Account?
    private let initialBalance: Int?
    private let initialBalanceText: String

    @State private var kind: AccountKind
    @State private var name: String
    @State private var balanceText: String
    @State private var isDefault: Bool
    @State private var logoSlug: String?
    @State private var logoPlate: LogoPlate
    @State private var previewImage: UIImage?
    @State private var isSearchingLogo = false
    @State private var logoSearchTask: Task<Void, Never>?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    @State private var showDeleteConfirmation = false
    @State private var showBalanceConflictAlert = false
    @State private var saveError: String?
    @State private var isDeleting = false

    private var isEditingAccountDeleted: Bool {
        guard let editingAccount else { return false }
        return isDeleting || editingAccount.isDeleted || editingAccount.modelContext == nil
    }

    init(editingAccount: Account?) {
        self.editingAccount = editingAccount
        self.initialBalance = editingAccount?.balance
        let initialText = editingAccount.map { "\($0.balance)" } ?? ""
        self.initialBalanceText = initialText
        self._kind = State(initialValue: editingAccount?.kind ?? .bank)
        self._name = State(initialValue: editingAccount?.name ?? "")
        self._balanceText = State(initialValue: initialText)
        self._isDefault = State(initialValue: editingAccount?.isDefault ?? false)
        self._logoSlug = State(initialValue: editingAccount?.logoSlug)
        self._logoPlate = State(initialValue: editingAccount?.logoPlate ?? .white)
    }

    private var isEditing: Bool { editingAccount != nil }

    private var didEditBalance: Bool {
        balanceText.trimmingCharacters(in: .whitespacesAndNewlines) != initialBalanceText
    }

    private var parsedBalance: Int? {
        let trimmed = balanceText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return 0
        }
        return PKRFormatter.parseAmount(trimmed, allowNegative: true)
    }

    private var isBalanceInvalid: Bool {
        !balanceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parsedBalance == nil
    }

    private var currentDefaultName: String {
        allAccounts.first(where: \.isDefault)?.name ?? "Cash"
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && parsedBalance != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeaderView(
                title: isEditing ? "Edit Account" : "New Account",
                onClose: { dismiss() }
            ) {
                LumaGlassIconButton(
                    systemImage: "checkmark",
                    tone: .ink,
                    size: .sm,
                    accessibilityLabel: "Save Account",
                    isDisabled: !canSave
                ) {
                    saveAccount()
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    logoHeroSection

                    LumaSegmentedControl(
                        options: AccountKind.allCases,
                        selection: $kind,
                        title: \.label
                    )
                    .padding(.top, 22)
                    .padding(.horizontal, 16)

                    detailsCard
                    defaultToggleCard

                    if isEditing && allAccounts.count > 1 {
                        LumaCapsuleButton(title: "Delete Account", tone: .danger, fullWidth: true) {
                            showDeleteConfirmation = true
                        }
                        .padding(.top, 28)
                        .padding(.horizontal, 16)
                    }
                }
                .padding(.bottom, 36)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(LumaColor.ground.ignoresSafeArea())
        .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    let processed = await Task.detached(priority: .userInitiated) {
                        LogoImageAnalyzer.processAndClassify(imageData: data)
                    }.value
                    if let processed {
                        let entry = await LogoCache.shared.storeCustomIcon(
                            pngData: processed.pngData,
                            plate: processed.plate
                        )
                        logoSlug = entry.slug
                        logoPlate = entry.plate
                        previewImage = UIImage(data: entry.pngData)
                    }
                }
                selectedPhotoItem = nil
            }
        }
        .onChange(of: name) { _, newName in
            scheduleLogoLookup(for: newName)
        }
        .onChange(of: kind) { _, newKind in
            if newKind == .cash {
                logoSearchTask?.cancel()
                logoSlug = nil
                previewImage = nil
                isSearchingLogo = false
            } else {
                scheduleLogoLookup(for: name)
            }
        }
        .onChange(of: editingAccount?.isDeleted ?? false) { _, deleted in
            if deleted && !isDeleting {
                dismiss()
            }
        }
        .confirmationDialog(
            "Delete \(name.isEmpty ? "Account" : name)?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Account", role: .destructive) {
                if let editingAccount, !isEditingAccountDeleted {
                    isDeleting = true
                    do {
                        try LedgerOperations.deleteAccount(editingAccount, allAccounts: allAccounts, in: modelContext)
                        LumaHaptics.warning()
                        dismiss()
                    } catch {
                        isDeleting = false
                        LumaHaptics.error()
                        saveError = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Existing transactions will remain in your history.")
        }
        .alert("Balance Changed While Editing", isPresented: $showBalanceConflictAlert) {
            let liveBal = isEditingAccountDeleted ? 0 : (editingAccount?.balance ?? 0)
            Button("Keep Live Balance (\(PKRFormatter.plain(liveBal)))") {
                commitAccountSave(forceBalanceOverride: false)
            }
            Button("Use Entered Balance (\(PKRFormatter.plain(parsedBalance ?? 0)))", role: .destructive) {
                commitAccountSave(forceBalanceOverride: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A transaction updated this account’s balance while this form was open. Which balance should Luma save?")
        }
        .alert("Couldn't Save Account", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .task {
            if let existingSlug = logoSlug,
               case .hit(let cached) = await LogoCache.shared.lookup(slug: existingSlug) {
                previewImage = UIImage(data: cached.pngData)
                logoPlate = cached.plate
            }
        }
    }

    // MARK: - Logo Hero Preview

    private var logoHeroSection: some View {
        VStack(spacing: 12) {
            Menu {
                if kind != .cash && !name.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button {
                        triggerLogoLookup(for: name, forceRefresh: true)
                    } label: {
                        Label("Search Logo Again", systemImage: "sparkles")
                    }
                }
                Button {
                    showPhotoPicker = true
                } label: {
                    Label("Choose from Photos", systemImage: "photo")
                }
                if previewImage != nil {
                    Button(role: .destructive) {
                        logoSlug = nil
                        previewImage = nil
                    } label: {
                        Label("Use Default Icon", systemImage: "arrow.uturn.backward")
                    }
                }
            } label: {
                ZStack {
                    if let image = previewImage {
                        switch logoPlate {
                        case .cover:
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 76, height: 76)
                                .clipShape(Circle())
                        case .white:
                            Circle().fill(Color.white)
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 44, height: 44)
                        case .black:
                            Circle().fill(Color.black)
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 44, height: 44)
                        }
                    } else {
                        AccountKindTile(kind: kind, size: 76)
                    }
                }
                .frame(width: 76, height: 76)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(LumaColor.hairline, lineWidth: 0.5))
                .shadow(color: LumaColor.floatShadow, radius: 12, y: 4)
            }
            .buttonStyle(LumaPressButtonStyle(pressedScale: 0.95))

            HStack(spacing: 5) {
                if isSearchingLogo {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Finding logo…")
                } else if previewImage != nil {
                    Image(systemName: "sparkle")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Logo found")
                } else {
                    Text(kind == .cash ? "Tap icon to customize" : "Type a bank or wallet name")
                }
            }
            .font(.system(size: 13))
            .tracking(-0.1)
            .foregroundStyle(LumaColor.ink2)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 20)
        .padding(.horizontal, 16)
    }

    // MARK: - Form Cards

    private var detailsCard: some View {
        VStack(spacing: 0) {
            LumaListRow(label: "Name", showChevron: false, showDivider: true) {
                TextField(
                    "",
                    text: $name,
                    prompt: Text(kind == .bank ? "e.g. HBL, Meezan Bank" : (kind == .mobileWallet ? "e.g. JazzCash, NayaPay" : "e.g. Cash"))
                        .foregroundStyle(LumaColor.ink3)
                )
                .font(.system(size: 16))
                .tracking(-0.3)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(LumaColor.ink)
                .autocorrectionDisabled()
            }

            LumaListRow(label: "Current Balance", showChevron: false, showDivider: false) {
                HStack(spacing: 4) {
                    Text("Rs")
                        .font(.system(size: 16))
                        .foregroundStyle(isBalanceInvalid ? LumaColor.spend : LumaColor.ink2)
                    TextField(
                        "",
                        text: $balanceText,
                        prompt: Text("0").foregroundStyle(LumaColor.ink3)
                    )
                    .font(.system(size: 16))
                    .tracking(-0.3)
                    .monospacedDigit()
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .foregroundStyle(isBalanceInvalid ? LumaColor.spend : LumaColor.ink2)
                    .frame(minWidth: 60)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        .padding(.top, 20)
        .padding(.horizontal, 16)
    }

    private var defaultToggleCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Default Account")
                    .font(.system(size: 16))
                    .tracking(-0.3)
                    .foregroundStyle(LumaColor.ink)
                Spacer()
                Toggle("", isOn: $isDefault)
                    .labelsHidden()
                    .tint(LumaColor.income)
            }
            .padding(.leading, 16)
            .padding(.trailing, 14)
            .frame(minHeight: 52)
            .background(LumaColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))

            Text("Luma uses your default account when you don’t mention one. Right now that’s \(currentDefaultName).")
                .font(.system(size: 13))
                .tracking(-0.1)
                .lineSpacing(3)
                .foregroundStyle(LumaColor.ink2)
                .padding(.top, 8)
                .padding(.horizontal, 16)
        }
        .padding(.top, 20)
        .padding(.horizontal, 16)
    }

    // MARK: - Live Debounced Logo Discovery

    private func scheduleLogoLookup(for query: String) {
        logoSearchTask?.cancel()
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind != .cash, cleaned.count >= 2 else {
            isSearchingLogo = false
            return
        }

        logoSearchTask = Task {
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            await performLogoLookup(for: cleaned, forceRefresh: false)
        }
    }

    private func triggerLogoLookup(for query: String, forceRefresh: Bool) {
        logoSearchTask?.cancel()
        let cleaned = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        logoSearchTask = Task {
            await performLogoLookup(for: cleaned, forceRefresh: forceRefresh)
        }
    }

    private func performLogoLookup(for cleaned: String, forceRefresh: Bool) async {
        isSearchingLogo = true
        let keyStore = APIKeyStore.shared
        let creds = LogoSearchCredentials(
            firecrawlKey: keyStore.value(for: .firecrawl),
            exaKey: keyStore.value(for: .exa),
            contextDevKey: keyStore.value(for: .contextDev)
        )
        let found = await LogoDiscoveryService.shared.resolveLogo(
            for: cleaned,
            credentials: creds,
            forceRefresh: forceRefresh
        )
        guard !Task.isCancelled else { return }
        isSearchingLogo = false
        if let found, let img = UIImage(data: found.pngData) {
            withAnimation(LumaMotion.snappy) {
                logoSlug = found.slug
                logoPlate = found.plate
                previewImage = img
            }
        }
    }

    // MARK: - Save

    private func saveAccount() {
        if isEditingAccountDeleted {
            dismiss()
            return
        }

        guard parsedBalance != nil else {
            saveError = "Enter a whole PKR amount without decimals."
            return
        }

        if let editingAccount,
           didEditBalance,
           let openedBalance = initialBalance,
           editingAccount.balance != openedBalance {
            showBalanceConflictAlert = true
            return
        }

        commitAccountSave(forceBalanceOverride: didEditBalance)
    }

    private func commitAccountSave(forceBalanceOverride: Bool) {
        if isEditingAccountDeleted {
            dismiss()
            return
        }

        guard let enteredBalance = parsedBalance else { return }
        do {
            if let editingAccount {
                guard !editingAccount.isDeleted, editingAccount.modelContext != nil else {
                    dismiss()
                    return
                }
                try LedgerOperations.updateAccount(
                    editingAccount,
                    allAccounts: allAccounts,
                    in: modelContext,
                    name: name,
                    kind: kind,
                    balance: forceBalanceOverride ? enteredBalance : nil,
                    isDefault: isDefault,
                    logoSlug: logoSlug,
                    logoPlate: logoPlate
                )
            } else {
                try LedgerOperations.createAccount(
                    in: modelContext,
                    existingAccounts: allAccounts,
                    name: name,
                    kind: kind,
                    balance: enteredBalance,
                    isDefault: isDefault,
                    logoSlug: logoSlug,
                    logoPlate: logoPlate
                )
            }
            LumaHaptics.success()
            dismiss()
        } catch {
            LumaHaptics.error()
            saveError = error.localizedDescription
        }
    }
}
