import SwiftData
import SwiftUI

/// Manual transaction entry sheet matching `07 Add Transaction — Light / Dark`.
struct AddTransactionSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Query(sort: [SortDescriptor(\Account.sortOrder), SortDescriptor(\Account.createdAt)])
    private var accounts: [Account]

    @State private var kind: TransactionKind = .expense
    @State private var amountString: String = ""
    @State private var title: String = ""
    @State private var selectedAccountID: UUID?
    @State private var destinationAccountID: UUID?
    @State private var category: TransactionCategory = .food
    @State private var date: Date = .now
    @State private var note: String = ""
    @State private var showDatePicker = false
    @State private var saveError: String?

    @FocusState private var focusedField: Field?

    private nonisolated enum Field: Hashable {
        case title
        case note
    }

    private var numericAmount: Int {
        Int(amountString) ?? 0
    }

    private var selectedAccount: Account? {
        if let id = selectedAccountID, let match = accounts.first(where: { $0.id == id }) {
            return match
        }
        return accounts.first(where: \.isDefault) ?? accounts.first
    }

    private var destinationAccount: Account? {
        if let id = destinationAccountID, let match = accounts.first(where: { $0.id == id }) {
            return match
        }
        return accounts.first(where: { $0.id != selectedAccount?.id })
    }

    private var canSave: Bool {
        guard numericAmount > 0 else { return false }
        if kind == .transfer {
            return selectedAccount != nil && destinationAccount != nil && selectedAccount?.id != destinationAccount?.id
        }
        return selectedAccount != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            SheetHeaderView(title: "New Transaction", onClose: { dismiss() }) {
                LumaGlassIconButton(
                    systemImage: "checkmark",
                    tone: .ink,
                    size: .sm,
                    accessibilityLabel: "Save Transaction",
                    isDisabled: !canSave
                ) {
                    saveTransaction()
                }
            }

            LumaSegmentedControl(
                options: TransactionKind.allCases,
                selection: $kind,
                title: \.label
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .onChange(of: kind) { _, newKind in
                if newKind == .income && category == .food {
                    category = .salary
                } else if newKind == .transfer {
                    category = .transfer
                } else if newKind == .expense && (category == .salary || category == .transfer) {
                    category = .food
                }
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    amountDisplay
                    fieldsCard
                }
                .padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)

            if focusedField == nil {
                AmountKeypadView(amountString: $amountString)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(LumaColor.ground.ignoresSafeArea())
        .animation(LumaMotion.snappy, value: focusedField)
        .sheet(isPresented: $showDatePicker) {
            VStack(spacing: 0) {
                SheetHeaderView(title: "Date", onClose: { showDatePicker = false }) {
                    LumaGlassIconButton(systemImage: "checkmark", tone: .ink, size: .sm, accessibilityLabel: "Done") {
                        showDatePicker = false
                    }
                }
                DatePicker("Date", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(LumaColor.ink)
                    .padding(.horizontal, 16)
                Spacer()
            }
            .background(LumaColor.ground.ignoresSafeArea())
            .presentationDetents([.medium])
            .presentationCornerRadius(38)
            .presentationDragIndicator(.hidden)
        }
        .onAppear {
            if selectedAccountID == nil {
                selectedAccountID = (accounts.first(where: \.isDefault) ?? accounts.first)?.id
            }
            if destinationAccountID == nil {
                destinationAccountID = accounts.first(where: { $0.id != selectedAccountID })?.id
            }
        }
        .alert("Couldn't Save Transaction", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    // MARK: - Amount Display

    private var amountDisplay: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Rs")
                .font(.system(size: 28, weight: .semibold))
                .tracking(-0.6)
                .foregroundStyle(LumaColor.ink2)

            HStack(alignment: .center, spacing: 4) {
                Text(numericAmount == 0 ? "0" : PKRFormatter.number(numericAmount))
                    .font(.system(size: 60, weight: .bold))
                    .tracking(-2.2)
                    .monospacedDigit()
                    .foregroundStyle(numericAmount == 0 ? LumaColor.ink3 : (kind == .income ? LumaColor.income : LumaColor.ink))
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)

                if focusedField == nil {
                    BlinkingCaretView(reduceMotion: reduceMotion)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = nil
        }
    }

    // MARK: - Grouped Fields Card

    private var fieldsCard: some View {
        VStack(spacing: 0) {
            LumaListRow(label: "Title", showChevron: false, showDivider: true) {
                TextField(
                    "",
                    text: $title,
                    prompt: Text(kind == .transfer ? "Transfer" : "Merchant or title").foregroundStyle(LumaColor.ink3)
                )
                .font(.system(size: 16))
                .tracking(-0.3)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(LumaColor.ink)
                .focused($focusedField, equals: .title)
                .submitLabel(.done)
            }

            Menu {
                ForEach(accounts) { account in
                    Button {
                        selectedAccountID = account.id
                    } label: {
                        if selectedAccount?.id == account.id {
                            Label(account.name, systemImage: "checkmark")
                        } else {
                            Text(account.name)
                        }
                    }
                }
            } label: {
                LumaListRow(
                    label: kind == .transfer ? "From" : "Account",
                    value: selectedAccount?.name ?? "Cash",
                    showChevron: true,
                    showDivider: true
                )
            }
            .buttonStyle(LumaRowButtonStyle())

            if kind == .transfer {
                Menu {
                    ForEach(accounts.filter { $0.id != selectedAccount?.id }) { account in
                        Button {
                            destinationAccountID = account.id
                        } label: {
                            if destinationAccount?.id == account.id {
                                Label(account.name, systemImage: "checkmark")
                            } else {
                                Text(account.name)
                            }
                        }
                    }
                } label: {
                    LumaListRow(
                        label: "To",
                        value: destinationAccount?.name ?? "Select account",
                        showChevron: true,
                        showDivider: true
                    )
                }
                .buttonStyle(LumaRowButtonStyle())
            }

            if kind != .transfer {
                Menu {
                    ForEach(TransactionCategory.allCases) { cat in
                        Button {
                            category = cat
                        } label: {
                            if category == cat {
                                Label(cat.rawValue, systemImage: "checkmark")
                            } else {
                                Label(cat.rawValue, systemImage: cat.symbol)
                            }
                        }
                    }
                } label: {
                    LumaListRow(
                        label: "Category",
                        value: category.rawValue,
                        showChevron: true,
                        showDivider: true
                    )
                }
                .buttonStyle(LumaRowButtonStyle())
            }

            Menu {
                Button("Today") { date = .now }
                Button("Yesterday") {
                    date = Calendar.current.date(byAdding: .day, value: -1, to: .now) ?? .now
                }
                Divider()
                Button {
                    focusedField = nil
                    showDatePicker = true
                } label: {
                    Label("Choose Date…", systemImage: "calendar")
                }
            } label: {
                LumaListRow(
                    label: "Date",
                    value: PKRFormatter.relativeDay(date),
                    showChevron: true,
                    showDivider: true
                )
            }
            .buttonStyle(LumaRowButtonStyle())

            LumaListRow(label: "Note", showChevron: false, showDivider: false) {
                TextField(
                    "",
                    text: $note,
                    prompt: Text("Optional").foregroundStyle(LumaColor.ink3)
                )
                .font(.system(size: 16))
                .tracking(-0.3)
                .multilineTextAlignment(.trailing)
                .foregroundStyle(LumaColor.ink)
                .focused($focusedField, equals: .note)
                .submitLabel(.done)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: LumaRadius.lg, style: .continuous))
        .padding(.top, 24)
        .padding(.horizontal, 16)
    }

    // MARK: - Save

    private func saveTransaction() {
        let resolvedTitle: String
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            resolvedTitle = trimmedTitle
        } else if kind == .transfer, let from = selectedAccount?.name, let to = destinationAccount?.name {
            resolvedTitle = "\(from) \u{2192} \(to)"
        } else {
            resolvedTitle = category.rawValue
        }

        let tx: Transaction
        do {
            tx = try LedgerOperations.createTransaction(
                in: modelContext,
                title: resolvedTitle,
                amount: numericAmount,
                kind: kind,
                category: kind == .transfer ? .transfer : category,
                date: date,
                note: note,
                account: selectedAccount,
                destinationAccount: destinationAccount,
                loggedWithLuma: false
            )
        } catch {
            LumaHaptics.error()
            saveError = error.localizedDescription
            return
        }

        LumaHaptics.success()

        // Opportunistically fetch & cache brand logo in background when user typed a specific merchant name
        if kind != .transfer && !trimmedTitle.isEmpty {
            let keyStore = APIKeyStore.shared
            let creds = LogoSearchCredentials(
                firecrawlKey: keyStore.value(for: .firecrawl),
                exaKey: keyStore.value(for: .exa),
                contextDevKey: keyStore.value(for: .contextDev)
            )
            let txID = tx.id
            let context = modelContext
            Task {
                if let logo = await LogoDiscoveryService.shared.resolveLogo(
                    for: resolvedTitle,
                    credentials: creds
                ) {
                    let fetch = FetchDescriptor<Transaction>(predicate: #Predicate { $0.id == txID })
                    if let liveTx = try? context.fetch(fetch).first {
                        liveTx.logoSlug = logo.slug
                        liveTx.logoPlate = logo.plate
                        try? context.save()
                    }
                }
            }
        }

        dismiss()
    }
}

/// Self-contained blinking green amount caret so blinking never re-renders the keypad or form.
private struct BlinkingCaretView: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.55)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.55)
            RoundedRectangle(cornerRadius: 2)
                .fill(LumaColor.income)
                .frame(width: 3, height: 50)
                .opacity(reduceMotion || tick.isMultiple(of: 2) ? 1 : 0)
        }
    }
}
