import SwiftData
import SwiftUI

/// Transaction inspection & inline editing screen matching `04 Transaction — Light / Dark`.
struct TransactionDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)])
    private var accounts: [Account]

    @Bindable var transaction: Transaction

    @State private var showDeleteConfirmation = false
    @State private var showDatePickerSheet = false
    @State private var showEditNoteSheet = false
    @State private var showEditAmountTitleSheet = false
    @State private var isRefreshingLogo = false
    @State private var logoRefreshToken = UUID()
    @State private var ledgerError: String?
    @State private var isDeleting = false

    private var isTransactionInvalid: Bool {
        isDeleting || transaction.isDeleted || transaction.modelContext == nil
    }

    var body: some View {
        ZStack {
            LumaColor.ground.ignoresSafeArea()

            if !isTransactionInvalid {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        topBar
                        heroHeader
                        fieldsCard
                        if transaction.loggedWithLuma {
                            loggedWithLumaBadge
                        }
                        deleteButton
                    }
                    .padding(.bottom, 40)
                }
            }
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .lumaInteractivePopGesture()
        .onChange(of: transaction.isDeleted) { _, deleted in
            if deleted && !isDeleting {
                dismiss()
            }
        }
        .confirmationDialog(
            "Delete this transaction?",
            isPresented: $showDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Transaction", role: .destructive) {
                isDeleting = true
                do {
                    try LedgerOperations.deleteTransaction(transaction, in: modelContext)
                    LumaHaptics.warning()
                    dismiss()
                } catch {
                    isDeleting = false
                    LumaHaptics.error()
                    ledgerError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your account balance will be adjusted automatically.")
        }
        .alert("Couldn't Update Transaction", isPresented: Binding(
            get: { ledgerError != nil },
            set: { if !$0 { ledgerError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(ledgerError ?? "")
        }
        .sheet(isPresented: $showDatePickerSheet) {
            DateEditorSheet(
                date: Binding(
                    get: { transaction.date },
                    set: { newDate in
                        do {
                            try LedgerOperations.updateTransaction(transaction, in: modelContext, date: newDate)
                        } catch {
                            ledgerError = error.localizedDescription
                        }
                    }
                )
            )
            .presentationDetents([.medium])
            .presentationCornerRadius(38)
            .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showEditNoteSheet) {
            NoteEditorSheet(
                note: transaction.note,
                originalPrompt: transaction.originalPrompt
            ) { updated in
                do {
                    try LedgerOperations.updateTransaction(transaction, in: modelContext, note: updated)
                } catch {
                    ledgerError = error.localizedDescription
                }
            }
            .presentationDetents([.height(300)])
            .presentationCornerRadius(38)
            .presentationDragIndicator(.hidden)
        }
        .sheet(isPresented: $showEditAmountTitleSheet) {
            EditTitleAmountSheet(
                title: transaction.title,
                amount: transaction.amount
            ) { newTitle, newAmount in
                do {
                    try LedgerOperations.updateTransaction(
                        transaction,
                        in: modelContext,
                        title: newTitle,
                        amount: newAmount
                    )
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            .presentationDetents([.height(320)])
            .presentationCornerRadius(38)
            .presentationDragIndicator(.hidden)
        }
    }

    // MARK: - Top Navigation Bar

    private var topBar: some View {
        HStack {
            LumaGlassIconButton(
                systemImage: "chevron.left",
                tone: .glass,
                size: .md,
                accessibilityLabel: "Back"
            ) {
                dismiss()
            }

            Spacer()

            Menu {
                Button {
                    showEditAmountTitleSheet = true
                } label: {
                    Label("Edit Title & Amount", systemImage: "pencil")
                }

                Button {
                    refreshMerchantLogo()
                } label: {
                    Label(isRefreshingLogo ? "Refreshing Logo…" : "Find / Refresh Logo", systemImage: "sparkles")
                }
                .disabled(isRefreshingLogo)

                Button {
                    duplicateTransaction()
                } label: {
                    Label("Duplicate Today", systemImage: "doc.on.doc")
                }
                .disabled(!canDuplicate)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(LumaColor.ink)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .accessibilityLabel("More actions")
        }
        .padding(.top, 6)
        .padding(.horizontal, 16)
    }

    // MARK: - Hero Header

    private var heroHeader: some View {
        VStack(spacing: 0) {
            CachedLogoTile(
                slug: transaction.logoSlug,
                plate: transaction.logoPlate,
                size: 76,
                elevatedShadow: true
            ) {
                TransactionDirectionTile(kind: transaction.kind, size: 76)
            }
            .id(logoRefreshToken)

            Text(transaction.title)
                .font(.system(size: 17, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(LumaColor.ink)
                .padding(.top, 14)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(transaction.kind == .income ? "+Rs" : "Rs")
                    .font(.system(size: 27, weight: .semibold))
                    .tracking(-0.6)
                    .foregroundStyle(transaction.kind == .income ? LumaColor.income.opacity(0.75) : LumaColor.ink2)

                Text(PKRFormatter.number(transaction.amount))
                    .font(.system(size: 44, weight: .bold))
                    .tracking(-1.6)
                    .monospacedDigit()
                    .foregroundStyle(transaction.kind == .income ? LumaColor.income : LumaColor.ink)
            }
            .padding(.top, 4)

            Text(PKRFormatter.fullDetailDate(transaction.date))
                .font(.system(size: 15))
                .tracking(-0.2)
                .foregroundStyle(LumaColor.ink2)
                .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 18)
        .padding(.horizontal, 24)
    }

    // MARK: - Editable Fields Card

    private var sourceAccountOptions: [Account] {
        if transaction.kind == .transfer, let destID = transaction.destinationAccount?.id {
            return accounts.filter { $0.id != destID }
        }
        return accounts
    }

    private var canDuplicate: Bool {
        switch transaction.kind {
        case .expense, .income:
            return transaction.account != nil
        case .transfer:
            guard let from = transaction.account, let to = transaction.destinationAccount else {
                return false
            }
            return from.id != to.id
        }
    }

    private var fieldsCard: some View {
        VStack(spacing: 0) {
            Menu {
                ForEach(sourceAccountOptions) { account in
                    Button {
                        do {
                            try LedgerOperations.updateTransaction(transaction, in: modelContext, account: .some(account))
                            LumaHaptics.selection()
                        } catch {
                            LumaHaptics.error()
                            ledgerError = error.localizedDescription
                        }
                    } label: {
                        if transaction.account?.id == account.id {
                            Label(account.name, systemImage: "checkmark")
                        } else {
                            Text(account.name)
                        }
                    }
                }
            } label: {
                LumaListRow(
                    label: transaction.kind == .transfer ? "From Account" : "Account",
                    value: transaction.account?.name ?? "Cash",
                    showChevron: true,
                    showDivider: true
                )
            }
            .buttonStyle(LumaRowButtonStyle())

            if transaction.kind == .transfer {
                Menu {
                    ForEach(accounts.filter { $0.id != transaction.account?.id }) { account in
                        Button {
                            do {
                                try LedgerOperations.updateTransaction(
                                    transaction,
                                    in: modelContext,
                                    destinationAccount: .some(account)
                                )
                            } catch {
                                ledgerError = error.localizedDescription
                            }
                        } label: {
                            if transaction.destinationAccount?.id == account.id {
                                Label(account.name, systemImage: "checkmark")
                            } else {
                                Text(account.name)
                            }
                        }
                    }
                } label: {
                    LumaListRow(
                        label: "To Account",
                        value: transaction.destinationAccount?.name ?? "Select",
                        showChevron: true,
                        showDivider: true
                    )
                }
                .buttonStyle(LumaRowButtonStyle())
            }

            Menu {
                ForEach(TransactionCategory.allCases) { category in
                    Button {
                        do {
                            try LedgerOperations.updateTransaction(transaction, in: modelContext, category: category)
                            LumaHaptics.selection()
                        } catch {
                            LumaHaptics.error()
                            ledgerError = error.localizedDescription
                        }
                    } label: {
                        if transaction.category == category {
                            Label(category.rawValue, systemImage: "checkmark")
                        } else {
                            Label(category.rawValue, systemImage: category.symbol)
                        }
                    }
                }
            } label: {
                LumaListRow(
                    label: "Category",
                    value: transaction.category.rawValue,
                    showChevron: true,
                    showDivider: true
                )
            }
            .buttonStyle(LumaRowButtonStyle())

            Button {
                showDatePickerSheet = true
            } label: {
                LumaListRow(
                    label: "Date",
                    value: PKRFormatter.shortRowDate(transaction.date),
                    showChevron: true,
                    showDivider: true
                )
            }
            .buttonStyle(LumaRowButtonStyle())

            Button {
                showEditNoteSheet = true
            } label: {
                LumaListRow(
                    label: "Note",
                    value: transaction.note.isEmpty ? "Add note" : transaction.note,
                    valueColor: transaction.note.isEmpty ? LumaColor.ink3 : LumaColor.ink2,
                    showChevron: true,
                    showDivider: false
                )
            }
            .buttonStyle(LumaRowButtonStyle())
        }
        .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        .padding(.top, 30)
        .padding(.horizontal, 16)
    }

    // MARK: - Logged with Luma Badge

    private var loggedWithLumaBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LumaColor.ink2)
            Text("Logged with Luma")
                .font(.system(size: 13))
                .tracking(-0.1)
                .foregroundStyle(LumaColor.ink2)
        }
        .padding(.top, 14)
    }

    // MARK: - Delete Button

    private var deleteButton: some View {
        LumaCapsuleButton(title: "Delete Transaction", tone: .danger, fullWidth: true) {
            showDeleteConfirmation = true
        }
        .padding(.top, 28)
        .padding(.horizontal, 16)
    }

    // MARK: - Actions

    private func refreshMerchantLogo() {
        guard !isTransactionInvalid else { return }
        isRefreshingLogo = true
        let keyStore = APIKeyStore.shared
        let creds = LogoSearchCredentials(
            firecrawlKey: keyStore.value(for: .firecrawl),
            exaKey: keyStore.value(for: .exa),
            contextDevKey: keyStore.value(for: .contextDev)
        )
        let title = transaction.title
        let txID = transaction.id
        let context = modelContext
        Task {
            if let found = await LogoDiscoveryService.shared.resolveLogo(
                for: title,
                credentials: creds,
                forceRefresh: true
            ) {
                let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == txID })
                if let liveTx = try? context.fetch(fetch).first, !liveTx.isDeleted {
                    liveTx.logoSlug = found.slug
                    liveTx.logoPlate = found.plate
                    try? context.save()
                    logoRefreshToken = UUID()
                }
            }
            isRefreshingLogo = false
        }
    }

    private func duplicateTransaction() {
        do {
            try LedgerOperations.createTransaction(
                in: modelContext,
                title: transaction.title,
                amount: transaction.amount,
                kind: transaction.kind,
                category: transaction.category,
                date: .now,
                note: transaction.note,
                account: transaction.account,
                destinationAccount: transaction.destinationAccount,
                loggedWithLuma: false,
                logoSlug: transaction.logoSlug,
                logoPlate: transaction.logoPlate
            )
            LumaHaptics.success()
            dismiss()
        } catch {
            LumaHaptics.error()
            ledgerError = error.localizedDescription
        }
    }
}

// MARK: - Supporting Inline Editor Sheets

private struct DateEditorSheet: View {
    @Binding var date: Date
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            SheetHeaderView(title: "Date", onClose: { dismiss() }) {
                LumaGlassIconButton(systemImage: "checkmark", tone: .ink, size: .sm, accessibilityLabel: "Done") {
                    dismiss()
                }
            }
            DatePicker("Transaction Date", selection: $date, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .tint(LumaColor.ink)
                .padding(.horizontal, 16)
            Spacer()
        }
        .background(LumaColor.ground.ignoresSafeArea())
    }
}

private struct NoteEditorSheet: View {
    @State private var draft: String
    let originalPrompt: String?
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    init(note: String, originalPrompt: String?, onSave: @escaping (String) -> Void) {
        self._draft = State(initialValue: note)
        self.originalPrompt = originalPrompt
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 16) {
            SheetHeaderView(title: "Note", onClose: { dismiss() }) {
                LumaGlassIconButton(systemImage: "checkmark", tone: .ink, size: .sm, accessibilityLabel: "Save Note") {
                    onSave(draft)
                    dismiss()
                }
            }

            TextField("Optional note", text: $draft, axis: .vertical)
                .lineLimit(3...6)
                .padding(14)
                .background(LumaColor.surface, in: RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
                .padding(.horizontal, 16)

            if let prompt = originalPrompt, !prompt.isEmpty {
                Text("Logged from: “\(prompt)”")
                    .font(.system(size: 13))
                    .foregroundStyle(LumaColor.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 24)
            }

            Spacer()
        }
        .background(LumaColor.ground.ignoresSafeArea())
    }
}

private struct EditTitleAmountSheet: View {
    @State private var title: String
    @State private var amountText: String
    @State private var errorMessage: String?
    let onSave: (String, Int) -> String?
    @Environment(\.dismiss) private var dismiss

    init(title: String, amount: Int, onSave: @escaping (String, Int) -> String?) {
        self._title = State(initialValue: title)
        self._amountText = State(initialValue: "\(amount)")
        self.onSave = onSave
    }

    private var parsedAmount: Int? {
        PKRFormatter.parseAmount(amountText, allowNegative: false)
    }

    private var isAmountInvalid: Bool {
        !amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (parsedAmount == nil || (parsedAmount ?? 0) <= 0)
    }

    var body: some View {
        VStack(spacing: 16) {
            SheetHeaderView(title: "Edit Transaction", onClose: { dismiss() }) {
                LumaGlassIconButton(
                    systemImage: "checkmark",
                    tone: .ink,
                    size: .sm,
                    accessibilityLabel: "Save",
                    isDisabled: title.trimmingCharacters(in: .whitespaces).isEmpty || (parsedAmount ?? 0) <= 0
                ) {
                    guard let validAmount = parsedAmount, validAmount > 0 else {
                        errorMessage = "Enter a positive whole PKR amount without decimals."
                        return
                    }
                    if let err = onSave(title, validAmount) {
                        errorMessage = err
                    } else {
                        dismiss()
                    }
                }
            }

            VStack(spacing: 0) {
                LumaListRow(label: "Title", showChevron: false, showDivider: true) {
                    TextField("Merchant", text: $title)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(LumaColor.ink)
                }
                LumaListRow(label: "Amount (Rs)", showChevron: false, showDivider: false) {
                    TextField("0", text: $amountText)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .foregroundStyle(isAmountInvalid ? LumaColor.spend : LumaColor.ink)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
            .padding(.horizontal, 16)

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 13))
                    .foregroundStyle(LumaColor.spend)
                    .padding(.horizontal, 24)
            } else if isAmountInvalid {
                Text("Enter whole rupees only (no decimals).")
                    .font(.system(size: 13))
                    .foregroundStyle(LumaColor.spend)
                    .padding(.horizontal, 24)
            }

            Spacer()
        }
        .background(LumaColor.ground.ignoresSafeArea())
    }
}
