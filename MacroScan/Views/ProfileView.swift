import SwiftUI
import PhotosUI
import ImageIO
import UIKit

enum ProfileSection: String, CaseIterable, Identifiable {
    case account = "Account"
    case settings = "Settings"

    var id: String { rawValue }
}

struct ProfileView: View {
    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager
    @Binding var showSettingsSheet: Bool
    @State private var confirmReset = false
    @State private var resetFailed = false

    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.light
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draftName = ""
    @State private var editingName = false
    @FocusState private var isNameFocused: Bool

    #if INTERNAL_TESTFLIGHT
    @State private var previewWelcome = false
    #endif
    @State private var editingTarget = false
    @State private var showGoalsEditor = false
    @State private var showDeleteConfirmation = false
    @State private var isDeletingAccount = false
    @State private var accountAlertTitle = ""
    @State private var accountAlertMessage: String?

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                MacroHeader {
                    Button {
                        Haptics.selection()
                        isNameFocused = false
                        showSettingsSheet = true
                    } label: {
                        Label("Settings", systemImage: "gearshape.fill")
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 15)
                            .frame(height: 38)
                            .macroGlass(in: Capsule(), interactive: true)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(ResponsivePress())
                }
                VStack(spacing: 16) {
                    identitySection.padding(.vertical, 6)
                    #if INTERNAL_TESTFLIGHT
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            Text(verbatim: "TestFlight").foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            previewActions
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        VStack(alignment: .leading, spacing: 10) {
                            Text(verbatim: "TestFlight").foregroundStyle(.secondary)
                            HStack { previewActions }
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .font(.subheadline.weight(.semibold))
                    .fullScreenCover(isPresented: $previewWelcome) {
                        WelcomeLanding { previewWelcome = false }
                    }
                    #endif
                    if !subscription.isUnlimited {
                        unlimitedPromoSection.transition(AppMotion(reduceMotion).row)
                    }
                    goalsCard
                    targetWeightButton
                    weekSection
                    restoreSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .animation(AppMotion(reduceMotion).handoff, value: subscription.isUnlimited)
            }
            .reservingJournalDock()
            .background(MacroCanvasBackground())
            .toolbar(.hidden, for: .navigationBar)
            .scrollDismissesKeyboard(.interactively)
            .onAppear { draftName = displayName }
            .onChange(of: isNameFocused) { focused in
                if !focused {
                    commitNameEdit()
                    editingName = false
                }
            }
            .onDisappear { if isNameFocused { commitNameEdit() } }
            .task(id: photo) {
                guard let photo else { return }
                await loadAvatar(photo)
            }
            .navigationDestination(isPresented: $showSettingsSheet) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 20) {
                        settingsSections
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                }
                .reservingJournalDock()
                .background(MacroCanvasBackground())
                .toolbar(.visible, for: .navigationBar)
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.large)
            }
        }
        .sheet(isPresented: $showGoalsEditor) {
            DailyGoalsPanel(initialGoals: journal.goals ?? .default) { updated in
                journal.saveGoals(updated)
                Haptics.success()
            }
        }
        .alert("Delete Account?", isPresented: $showDeleteConfirmation) {
            Button("Manage Subscriptions") {
                subscription.openManageSubscriptions()
            }
            Button("Delete Account", role: .destructive) {
                performAccountDeletion()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes your service account, profile photo, weight history, meals, and daily goals from this iPhone. Deleting your account does not cancel active App Store subscriptions. Manage those separately with Apple.")
        }
        .alert(
            accountAlertTitle,
            isPresented: Binding(
                get: { accountAlertMessage != nil },
                set: { if !$0 { accountAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { accountAlertMessage = nil }
        } message: {
            Text(accountAlertMessage ?? "")
        }
    }

    #if INTERNAL_TESTFLIGHT
    @ViewBuilder private var previewActions: some View {
        Button("Welcome") { previewWelcome = true }
        Button("Paywall") { subscription.previewPaywall() }
    }
    #endif

    // MARK: - Account Sections

    private var visibleName: String {
        displayName == "Guest" ? String(localized: "Guest") : displayName
    }

    private var displayName: String {
        let trimmed = journal.profile?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty || (trimmed == "MacroScan" && journal.profile?.appleLinked != true) ? "Guest" : trimmed
    }

    private var avatarInitials: String {
        let parts = displayName
            .split(whereSeparator: { $0.isWhitespace })
            .prefix(2)
            .compactMap { $0.first }
        if parts.isEmpty { return "M" }
        return String(parts).uppercased()
    }

    private var identitySection: some View {
        let avatar = journal.avatar
        return HStack(spacing: 18) {
            PhotosPicker(selection: $photo, matching: .images) {
                ZStack {
                    Color.clear.macroSurface(in: Circle(), fallback: Color(uiColor: .systemBackground))
                    if let avatar {
                        Image(uiImage: avatar).resizable().scaledToFill()
                    } else if displayName == "Guest" {
                        Image(systemName: "person.fill")
                            .font(.system(size: 33, weight: .medium))
                            .foregroundStyle(.primary)
                    } else {
                        Text(avatarInitials)
                            .roundedFont(32, weight: .bold)
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(.primary)
                    }
                    if loadingPhoto {
                        Circle().fill(.black.opacity(0.45))
                        ProgressView().tint(.white)
                    }
                }
                .animation(AppMotion(reduceMotion).fade, value: loadingPhoto)
                .animation(AppMotion(reduceMotion).control, value: avatar != nil)
                .frame(width: 76, height: 76)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.23 : 0.08)))
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 28, height: 28)
                        .background(Color.primary, in: Circle())
                        .overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 2))
                }
            }
            .buttonStyle(ResponsivePress())
            .accessibilityLabel("Change profile photo")
            .contextMenu {
                if avatar != nil {
                    Button("Remove photo", role: .destructive) { journal.setAvatar(nil) }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                nameControl
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .frame(minHeight: 44)
                HStack(spacing: 5) {
                    if subscription.isUnlimited { Image(systemName: "crown.fill") }
                    Text(subscription.planLabel)
                }
                .font(.system(.subheadline, design: .rounded, weight: .medium))
                .foregroundStyle(MacroPalette.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var nameControl: some View {
        if editingName {
            HStack(spacing: 0) {
                TextField("Display name", text: $draftName)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($isNameFocused)
                    .onSubmit { isNameFocused = false }
                    .onAppear { isNameFocused = true }
                Button { isNameFocused = false } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Save name")
            }
        } else {
            Button {
                Haptics.selection()
                draftName = displayName == "Guest" ? "" : displayName
                editingName = true
            } label: {
                HStack(spacing: 8) {
                    Text(visibleName)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Image(systemName: "pencil")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(MacroPalette.caption)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(ResponsivePress())
            .accessibilityLabel("Change name")
            .accessibilityValue(visibleName)
        }
    }

    private var targetWeightButton: some View {
        let unit = journal.weightUnit
        return Button {
            Haptics.play(.unfold)
            isNameFocused = false
            editingTarget = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "target")
                Text("Target weight")
                Spacer(minLength: 2)
                if let target = journal.targetWeightKg {
                    Text(unit.display(target).formatted(.number.precision(.fractionLength(0...2))) + " " + unit.localizedSymbol)
                        .monospacedDigit().bold()
                }
                Image(systemName: journal.targetWeightKg == nil ? "plus" : "chevron.forward")
                    .font(.caption.bold()).foregroundStyle(MacroPalette.caption)
            }
            .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("weight.target")
        .buttonStyle(ResponsivePress())
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .macroCard(22)
        .sheet(isPresented: $editingTarget) {
            WeightEditor(date: nil, unit: unit) { _ in }
                .macroPanel([.height(journal.targetWeightKg == nil ? 235 : 278), .large])
        }
    }

    private var goalsCard: some View {
        let goals = journal.goals
        return Button {
            isNameFocused = false
            Haptics.play(.unfold)
            showGoalsEditor = true
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                let layout = textSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout())
                layout {
                    Text("Daily goals")
                        .font(.system(.headline, design: .rounded))
                    if !textSize.isAccessibilitySize { Spacer() }
                    Label(goals == nil ? String(localized: "Set goals") : String(localized: "Edit"), systemImage: goals == nil ? "plus" : "pencil")
                        .font(.system(.subheadline, design: .rounded, weight: .semibold))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 15)
                        .frame(minHeight: 34)
                        .background(Color.primary, in: Capsule())
                }
                if let goals {
                    if goals.hasCalorieGoal {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(goals.calories, format: .number)
                                .font(.system(.largeTitle, design: .rounded, weight: .bold))
                                .monospacedDigit()
                            Text("calories")
                                .font(.system(.body, design: .rounded, weight: .semibold))
                                .foregroundStyle(MacroPalette.caption)
                        }
                    }
                    HStack(spacing: 8) {
                        goal(String(localized: "Protein"), goals.proteins, MacroPalette.proteinIcon, MacroPalette.protein)
                        goal(String(localized: "Carbs"), goals.carbohydrates, MacroPalette.carbsIcon, MacroPalette.carbs)
                        goal(String(localized: "Fat"), goals.fats, MacroPalette.fatIcon, MacroPalette.fat)
                    }
                }
            }
            .padding(16)
            .macroCard(26)
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel("Daily goals")
        .accessibilityValue(formattedGoalsSummary)
        .accessibilityHint("Edit calorie and nutrient targets")
    }

    private func goal(_ label: String, _ grams: Int, _ icon: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(grams > 0 ? String(localized: "\(grams)g") : String(localized: "–")).monospacedDigit()
            }
            .font(.system(.headline, design: .rounded))
            Text(label)
                .font(.system(.caption, design: .rounded, weight: .medium))
                .foregroundStyle(MacroPalette.caption)
        }
        .lineLimit(1).minimumScaleFactor(0.65)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .macroSurface(in: RoundedRectangle(cornerRadius: 17), fallback: Color(uiColor: .systemBackground))
    }

    private var activityTotals: some View {
        HStack(alignment: .top, spacing: 0) {
            metricColumn(journal.streak, label: String(localized: "Day streak"), showFlame: true)
            Divider().frame(height: 32)
            metricColumn(journal.entries.count, label: String(localized: "Meals logged"))
            Divider().frame(height: 32)
            metricColumn(journal.uniqueFoodCount, label: String(localized: "Unique foods"))
        }
        .padding(.vertical, 4)
    }

    private func metricColumn(_ value: Int, label: String, showFlame: Bool = false) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                if showFlame {
                    Image(systemName: "flame.fill")
                        .font(.headline)
                        .foregroundStyle(MacroPalette.flame)
                        .accessibilityHidden(true)
                }
                Text(value, format: .number)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
            }
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(MacroPalette.caption)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var weekSection: some View {
        let completed = journal.weekCompleted
        let count = completed.filter { $0 }.count
        return VStack(spacing: 16) {
            HStack {
                Text("Activity")
                    .font(.system(.headline, design: .rounded))
                Spacer()
                Text("\(count) of 7 days this week")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MacroPalette.caption)
            }
            weekRhythmStrip(completed)
            if journal.isStreakContinuable {
                Text(journal.streak == 1 ? String(localized: "Log a meal")
                     : String(localized: "Log today to keep your \(journal.streak)-day streak going"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(MacroPalette.caption)
            }
            Divider()
            activityTotals
        }
        .padding(16)
        .macroCard(26)
    }

    private func weekRhythmStrip(_ completed: [Bool]) -> some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let todayIndex = AppDateKey.indexInWeek(today, calendar: calendar)
        return HStack(spacing: 4) {
            ForEach(completed.indices, id: \.self) { index in
                let date = calendar.date(byAdding: .day, value: index - todayIndex, to: today) ?? today
                let done = completed[index]
                let isToday = index == todayIndex
                VStack(spacing: 7) {
                    Text(date, format: .dateTime.weekday(.abbreviated))
                        .font(.system(.caption, design: .rounded, weight: isToday ? .bold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .foregroundStyle(isToday ? Color.primary : MacroPalette.caption)
                    ZStack {
                        if done {
                            Circle().fill(Color.primary)
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(Color(uiColor: .systemBackground))
                        } else {
                            Circle().strokeBorder(
                                Color.primary.opacity(isToday ? 1 : 0.18),
                                style: StrokeStyle(lineWidth: isToday ? 2 : 1.2, dash: isToday ? [] : [3, 3])
                            )
                            Text(date, format: .dateTime.day())
                                .font(.system(size: 13, weight: isToday ? .bold : .medium, design: .rounded))
                                .foregroundStyle(isToday ? Color.primary : MacroPalette.caption)
                        }
                    }
                    .frame(maxWidth: 34, maxHeight: 34)
                    .aspectRatio(1, contentMode: .fit)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month().day()))
                .accessibilityValue(isToday
                    ? (done ? String(localized: "Today, logged") : String(localized: "Today, not logged"))
                    : (done ? String(localized: "Logged") : String(localized: "Not logged")))
            }
        }
    }

    private var restoreSection: some View {
        VStack(spacing: 0) {
            if subscription.activeProductID != nil {
                Button("Manage plan") { subscription.openManageSubscriptions() }
                    .frame(minHeight: 44)
            }
            Button {
                Haptics.selection()
                Task { await subscription.restore() }
            } label: {
                HStack {
                    if subscription.isRestoring { ProgressView().controlSize(.small) }
                    Text("Restore purchases")
                }
                .frame(minHeight: 44)
            }
            .animation(AppMotion(reduceMotion).fade, value: subscription.isRestoring)
            .disabled(subscription.isRestoring)
        }
        .buttonStyle(ResponsivePress())
        .font(.footnote).foregroundStyle(MacroPalette.caption)
    }

    private var dangerZoneSection: some View {
        Section {
            Button(role: .destructive) {
                Haptics.warning()
                showDeleteConfirmation = true
            } label: {
                HStack {
                    Spacer()
                    if isDeletingAccount {
                        ProgressView()
                            .tint(.red)
                    } else {
                        Text("Delete Account")
                            .fontWeight(.medium)
                    }
                    Spacer()
                }
            }
            .disabled(isDeletingAccount)
        } footer: {
            Text("Removes your MacroScan service account and clears all local meal history and goals from this device.")
        }
    }

    // MARK: - Settings Sections

    @ViewBuilder
    private var settingsSections: some View {
        if subscription.isTestFlight {
            settingsGroup("TestFlight") {
                #if MACROSCAN_BETA_ACCESS
                if subscription.testFlightDownload != nil {
                    Toggle(isOn: Binding(
                        get: { subscription.testFlightUnlimited },
                        set: { subscription.setTestFlightUnlimited($0) }
                    )) {
                        Label("MacroScan Unlimited", systemImage: "infinity")
                    }
                    .tint(MacroPalette.switchTint)
                    .accessibilityIdentifier("testflight.unlimited")
                    .disabled(subscription.isPurchasing || subscription.isRestoring)
                }
                #endif

                Toggle(isOn: Binding(
                    get: { subscription.scanDebugMode },
                    set: { enabled in
                        Haptics.selection()
                        subscription.setScanDebugMode(enabled)
                        if !enabled { journal.clearDebugRecords() }
                    }
                )) {
                    Label("Scan Debug Mode", systemImage: "cube.transparent")
                }
                .tint(MacroPalette.switchTint)
                .accessibilityIdentifier("testflight.debug")
            }
        }
        scannerSection
        dailyGoalsSection
        appAndPrivacySection
    }

    private var unlimitedPromoSection: some View {
        let trial = subscription.options.first(where: \.isTrialEligible)?.trialPillText
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        return Button {
            isNameFocused = false
            Haptics.play(.unfold)
            subscription.presentPaywall(placement: "fortune")
        } label: {
            layout {
                if textSize < .xxLarge {
                    Image(systemName: "infinity")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Unlimited scans")
                        .font(.system(.headline, design: .rounded))
                    Text(trial ?? String(localized: "View plans"))
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.76))
                }
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(trial == nil ? String(localized: "Upgrade") : String(localized: "FREE"))
                    .font(.system(.subheadline, design: .rounded, weight: .heavy))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 15).frame(minHeight: 36)
                    .modifier(UnlimitedPillStyle())
                    .environment(\.colorScheme, .dark)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(.white)
            .padding(.vertical, 16)
            .padding(.horizontal, 18)
            .macroSurface(in: RoundedRectangle(cornerRadius: 24), fallback: .black, tint: .black)
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.18)))
        }
        .buttonStyle(ResponsivePress())
    }

    private func settingsHeading(_ title: String) -> some View {
        Text(title)
            .font(.system(.subheadline, design: .rounded, weight: .semibold))
            .foregroundStyle(MacroPalette.caption)
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, 8)
    }

    private func settingsGroup<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            settingsHeading(title)
            VStack(spacing: 0) {
                Group { rows() }
                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            }
            .font(.system(.body, design: .rounded, weight: .medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
            .macroCard(24)
        }
    }

    private var scannerSection: some View {
        settingsGroup(String(localized: "Scanner")) {
            HStack(spacing: 8) {
                Image(systemName: journal.scanMode.symbolName).foregroundStyle(journal.scanMode.accentColor).frame(width: 24)

                Text("Scan mode")
                Spacer(minLength: 0)
                Picker(
                    "Scan Mode",
                    selection: Binding(
                        get: { journal.scanMode },
                        set: { newMode in
                            Haptics.selection()
                            journal.chooseMode(newMode, subscription: subscription)
                        }
                    )
                ) {
                    ForEach(ScanMode.allCases) { mode in
                        if subscription.canUse(mode) {
                            Text(mode.label).tag(mode)
                        } else {
                            Label(mode.label, systemImage: "lock.fill").tag(mode)
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(MacroPalette.caption)
            }

            HStack(spacing: 8) {
                Image(systemName: "eye").foregroundStyle(.primary).frame(width: 24)

                Toggle(
                    "Preview before logging",
                    isOn: Binding(
                        get: { journal.previewBeforeLogging },
                        set: { enabled in
                            Haptics.selection()
                            journal.setPreviewBeforeLogging(enabled)
                        }
                    )
                )
                .tint(MacroPalette.switchTint)
            }

            let canUseCircleToScan = journal.canCircle(subscription)
            HStack(spacing: 8) {
                Image(systemName: "scribble.variable").foregroundStyle(.primary).frame(width: 24)

                Toggle(
                    isOn: Binding(
                        get: { journal.circleToScanEnabled && canUseCircleToScan },
                        set: { enabled in
                            if enabled && !canUseCircleToScan {
                                subscription.presentPaywall(placement: "feature-showcase") { purchased in
                                    if purchased && journal.canCircle(subscription) { journal.setCircleToScan(true) }
                                }
                                return
                            }
                            Haptics.selection()
                            journal.setCircleToScan(enabled)
                        }
                    )
                ) {
                    HStack(spacing: 6) {
                        Text("Circle to scan")
                        if !canUseCircleToScan {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(MacroPalette.caption)
                        }
                    }
                }
                .tint(MacroPalette.switchTint)
            }
        }
    }

    private var dailyGoalsSection: some View {
        settingsGroup(String(localized: "Daily goals")) {
            Button {
                Haptics.selection()
                showGoalsEditor = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "target").foregroundStyle(.primary).frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Daily Targets")
                            .foregroundStyle(.primary)
                        Text(formattedGoalsSummary)
                            .font(.caption)
                            .foregroundStyle(MacroPalette.caption)
                            .monospacedDigit()
                    }
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(ResponsivePress())

        }
    }

    private var resetButton: some View {
        Button(role: .destructive) {
            Haptics.selection()
            confirmReset = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.counterclockwise").frame(width: 24)
                Text("Reset App")
                Spacer()
            }
            .foregroundStyle(.red)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .disabled(isDeletingAccount || subscription.isPurchasing || subscription.isRestoring)
        .alert("Reset MacroScan?", isPresented: $confirmReset) {
            Button("Reset App", role: .destructive) {
                do {
                    try journal.resetApp()
                    subscription.resetPresentation()
                    Haptics.success()
                } catch {
                    resetFailed = true
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes meals, photos, weight history, goals, profile and settings from this iPhone. Your account, subscription and scan limits stay the same.")
        }
        .alert("Couldn’t reset the app. Please try again.", isPresented: $resetFailed) {
            Button("OK", role: .cancel) {}
        }
    }

    private var appAndPrivacySection: some View {
        settingsGroup(String(localized: "App & privacy")) {
            Menu {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { style in
                        Text(style.localizedLabel).tag(style)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "circle.lefthalf.filled").frame(width: 24)
                    Text("Appearance")
                    Spacer()
                    Text(appearance.localizedLabel).foregroundStyle(MacroPalette.caption)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(MacroPalette.caption)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Appearance")
            .accessibilityValue(appearance.localizedLabel)
            .onChange(of: appearance) { _ in Haptics.selection() }

            NavigationLink {
                ProfilePrivacyDetailView(
                    isDeletingAccount: isDeletingAccount,
                    onRequestDelete: {
                        Haptics.warning()
                        showDeleteConfirmation = true
                    }
                )
                .environmentObject(journal)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.primary).frame(width: 24)
                    Text("Privacy & Data")
                    Spacer()
                    Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(ResponsivePress())

            NavigationLink {
                ProfileSupportDetailView()
                    .environmentObject(journal)
                    .environmentObject(subscription)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "questionmark").foregroundStyle(.primary).frame(width: 24)
                    Text("Help & Support")
                    Spacer()
                    Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(ResponsivePress())

            NavigationLink {
                ProfileAboutDetailView()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "info").foregroundStyle(.primary).frame(width: 24)
                    Text("About MacroScan")
                    Spacer()
                    Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(.tertiary)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(ResponsivePress())

            resetButton
        }
    }

    // MARK: - Helpers & Actions

    private var formattedGoalsSummary: String {
        guard let g = journal.goals, g.hasCalorieGoal else {
            return String(localized: "Not set")
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let calText = formatter.string(from: NSNumber(value: g.calories)) ?? "\(g.calories)"
        var parts = [String(localized: "\(calText) cal")]
        if g.proteins > 0 { parts.append(String(localized: "\(g.proteins)g P")) }
        if g.carbohydrates > 0 { parts.append(String(localized: "\(g.carbohydrates)g C")) }
        if g.fats > 0 { parts.append(String(localized: "\(g.fats)g F")) }
        return parts.joined(separator: " · ")
    }

    private func commitNameEdit() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if journal.isOnboarded && !trimmed.isEmpty && trimmed != displayName && !isDeletingAccount {
            journal.saveProfile(name: trimmed)
            Haptics.play(.saved)
        }
        draftName = displayName
    }

    private func loadAvatar(_ item: PhotosPickerItem) async {
        let generation = journal.resetGeneration
        loadingPhoto = true
        defer {
            if photo == item { loadingPhoto = false; photo = nil }
        }
        let original = try? await item.loadTransferable(type: Data.self)
        // Downsample before decoding and strip the original photo metadata.
        let jpeg = await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let original, let source = CGImageSourceCreateWithData(original as CFData, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 480
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.85)
        }.value
        guard generation == journal.resetGeneration, !Task.isCancelled, !isDeletingAccount, photo == item else { return }
        guard let jpeg else {
            accountAlertTitle = String(localized: "Photo unavailable")
            accountAlertMessage = String(localized: "Try another photo or download it to this iPhone first.")
            return
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { journal.setAvatar(jpeg) }
        Haptics.play(.saved)
    }

    private func performAccountDeletion() {
        guard !isDeletingAccount else { return }
        isDeletingAccount = true
        Task {
            defer { isDeletingAccount = false }
            do {
                try await journal.deleteAccountAndReset()
                subscription.resetPresentation()
                Haptics.success()
            } catch {
                accountAlertTitle = String(localized: "Could Not Delete Account")
                accountAlertMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Apple Settings Icon Badge

private struct ProfileIconBadge: View {
    let symbol: String
    let color: Color
    var foreground: Color = .white

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color)
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(foreground)
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

// MARK: - Quick-Edit Daily Goals Sheet

struct DailyGoalsPanel: View {
    @Environment(\.dismiss) private var dismiss

    let onSave: (DailyGoals) -> Void

    @State private var caloriesText: String
    @State private var proteinText: String
    @State private var carbsText: String
    @State private var fatText: String

    @State private var direction: GoalDirection?

    init(initialGoals: DailyGoals, onSave: @escaping (DailyGoals) -> Void) {
        self.onSave = onSave
        _caloriesText = State(initialValue: "\(max(0, initialGoals.calories))")
        _proteinText = State(initialValue: "\(max(0, initialGoals.proteins))")
        _carbsText = State(initialValue: "\(max(0, initialGoals.carbohydrates))")
        _fatText = State(initialValue: "\(max(0, initialGoals.fats))")
        _direction = State(initialValue: initialGoals.direction)
    }

    private var parsedGoals: DailyGoals {
        DailyGoals(
            calories: max(0, Int(caloriesText.filter(\.isNumber)) ?? 0),
            proteins: max(0, Int(proteinText.filter(\.isNumber)) ?? 0),
            carbohydrates: max(0, Int(carbsText.filter(\.isNumber)) ?? 0),
            fats: max(0, Int(fatText.filter(\.isNumber)) ?? 0),
            direction: direction
        )
    }

    private var macroEstimatedCalories: Int {
        let g = parsedGoals
        return (g.proteins * 4) + (g.carbohydrates * 4) + (g.fats * 9)
    }

    private enum Target { case calories, protein, carbs, fat }
    @FocusState private var focus: Target?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PanelCloseButton()
                Spacer()
                Text("Daily goals").font(.headline)
                Spacer()
                Button {
                    onSave(parsedGoals)
                    dismiss()
                } label: {
                    Image(systemName: "checkmark").font(.body.bold())
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 36, height: 36).background(Color.primary, in: Circle())
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Save goals")
                .disabled([caloriesText, proteinText, carbsText, fatText].contains(""))
            }
            .padding(.top, 16).padding(.horizontal, 16)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    HStack {
                        adjustButton(-50)
                        VStack(spacing: 0) {
                            TextField("0", text: digits($caloriesText))
                                .focused($focus, equals: .calories)
                                .keyboardType(.numberPad)
                                .accessibilityLabel("Daily calories")
                                .multilineTextAlignment(.center)
                                .roundedFont(49, weight: .bold)
                                .minimumScaleFactor(0.65)
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            Label("Calories", systemImage: "flame.fill")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(MacroPalette.caption)
                        }
                        adjustButton(50)
                    }
                    .padding(.horizontal, 16)

                    HStack(spacing: 9) {
                        field(String(localized: "Protein"), .protein, $proteinText, MacroPalette.proteinIcon, MacroPalette.protein)
                        field(String(localized: "Carbs"), .carbs, $carbsText, MacroPalette.carbsIcon, MacroPalette.carbs)
                        field(String(localized: "Fat"), .fat, $fatText, MacroPalette.fatIcon, MacroPalette.fat)
                    }
                    VStack(spacing: 12) {
                        GeometryReader { geo in
                            let total = CGFloat(max(1, macroEstimatedCalories))
                            HStack(spacing: 0) {
                                MacroPalette.protein.frame(width: geo.size.width * CGFloat(parsedGoals.proteins * 4) / total)
                                MacroPalette.carbs.frame(width: geo.size.width * CGFloat(parsedGoals.carbohydrates * 4) / total)
                                (macroEstimatedCalories == 0 ? Color.secondary.opacity(0.15) : MacroPalette.fat)
                            }
                            .clipShape(Capsule())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: parsedGoals)
                        }
                        .frame(height: 7)
                        HStack {
                            Text("\(macroEstimatedCalories) cal from macros")
                                .font(.footnote).foregroundStyle(MacroPalette.caption)
                            Spacer()
                            Menu {
                                if macroEstimatedCalories > 0 && macroEstimatedCalories <= 99999 {
                                    Button("Use \(macroEstimatedCalories) calories") {
                                        caloriesText = String(macroEstimatedCalories)
                                        Haptics.tick()
                                    }
                                    Divider()
                                }
                                preset(String(localized: "Cut"), DailyGoals(calories: 1800, proteins: 150, carbohydrates: 175, fats: 55, direction: .lose))
                                preset(String(localized: "Maintain"), .default)
                                preset(String(localized: "Active"), DailyGoals(calories: 2400, proteins: 175, carbohydrates: 270, fats: 70, direction: .maintain))
                                preset(String(localized: "Bulk"), DailyGoals(calories: 2800, proteins: 190, carbohydrates: 340, fats: 75, direction: .gain))
                            } label: {
                                HStack(spacing: 4) {
                                    Text("Presets")
                                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                                }
                                .font(.footnote.bold()).frame(minHeight: 36)
                            }
                        }
                    }
                }
                .padding(.horizontal, 21).padding(.top, 12).padding(.bottom, 20)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .fontDesign(.rounded)
        .macroPanel([.height(370), .large])
    }

    private func digits(_ text: Binding<String>) -> Binding<String> {
        // Keep the model in ASCII for Int parsing while displaying the keyboard’s local digits.
        Binding(get: {
            text.wrappedValue.compactMap { $0.wholeNumberValue?.formatted(.number.grouping(.never)) }.joined()
        }, set: { input in
            text.wrappedValue = input.compactMap { character -> String? in
                guard character.isWholeNumber, let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
                return String(digit)
            }.prefix(5).joined()
        })
    }

    private func adjustButton(_ change: Int) -> some View {
        Button {
            let value = min(99999, max(0, parsedGoals.calories + change))
            focus = nil
            Haptics.tick(major: value.isMultiple(of: 250))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { caloriesText = String(value) }
        } label: {
            Image(systemName: change > 0 ? "plus" : "minus")
                .font(.title3.bold()).frame(width: 46, height: 46)
                .macroSurface(in: Circle(), fallback: Color.primary.opacity(0.065))
        }
        .accessibilityLabel(change > 0 ? String(localized: "Add 50 calories") : String(localized: "Subtract 50 calories"))
        .buttonStyle(ResponsivePress())
    }

    private func field(_ name: String, _ target: Target, _ text: Binding<String>, _ icon: String, _ tint: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        return VStack(spacing: 5) {
            Image(systemName: icon).font(.title3.bold()).foregroundStyle(tint)
            HStack(spacing: 2) {
                TextField("0", text: digits(text))
                    .focused($focus, equals: target)
                    .multilineTextAlignment(.trailing)
                    .accessibilityLabel("\(name) in grams")
                    .keyboardType(.numberPad)
                    .font(.title3.bold()).monospacedDigit().minimumScaleFactor(0.64)
                    .frame(width: max(26, CGFloat(min(5, text.wrappedValue.count)) * 14))
                Text("g").font(.body.bold())
            }
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(MacroPalette.caption)
        }
        .frame(maxWidth: .infinity, minHeight: 110)
        .macroSurface(in: shape)
        .overlay(shape.strokeBorder(focus == target ? tint : .clear, lineWidth: 1.5))
        .contentShape(shape)
        .onTapGesture { focus = target }
    }

    private func preset(_ title: String, _ goals: DailyGoals) -> some View {
        Button("\(title) · \(goals.calories) cal") {
            focus = nil
            Haptics.play(.settle)
            caloriesText = String(goals.calories)
            proteinText = String(goals.proteins)
            carbsText = String(goals.carbohydrates)
            fatText = String(goals.fats)
            direction = goals.direction
        }
    }
}

private struct MacroSettingsRowBackground: View {
    var body: some View {
        Color(uiColor: .secondarySystemGroupedBackground)
    }
}

private func supportEmail(subject: String) -> URL {
    var mail = URLComponents()
    mail.scheme = "mailto"
    mail.path = "macroscan.help@gmail.com"
    mail.queryItems = [URLQueryItem(name: "subject", value: subject)]
    return mail.url ?? URL(string: "mailto:macroscan.help@gmail.com")!
}

// MARK: - Privacy & Data Detail View

private struct ProfilePrivacyDetailView: View {
    @EnvironmentObject var journal: JournalStore
    let isDeletingAccount: Bool
    let onRequestDelete: () -> Void

    private let privacyPolicyURL = URL(string: "https://macroscan-service.antmannacho.workers.dev/privacy")!
    private enum ReportState { case idle, sending, sent, failed }
    @State private var reportState = ReportState.idle
    private let privacyEmailURL = supportEmail(subject: String(localized: "Privacy Inquiry"))

    var body: some View {
        List {
            Section {
                Toggle(
                    isOn: Binding(
                        get: { journal.analysisEnabled },
                        set: { enabled in
                            Haptics.selection()
                            journal.setAnalysisEnabled(enabled)
                        }
                    )
                ) {
                    Text("Meal analysis")
                }
                .tint(MacroPalette.switchTint)
            } footer: {
                Text("Meal history, photos and goals stay on this iPhone. MacroScan keeps a service account, session and daily usage counts. Selected photos, text and corrections go through Cloudflare to OpenAI for analysis. Barcodes use Open Food Facts. All modes can use USDA FoodData Central. Accurate and Ultra Accurate can also look up public food names on the web. Turning analysis off cancels pending scans and keeps your journal available.")
            }
            .listRowBackground(MacroSettingsRowBackground())

            let preferences = journal.homeDefaults.compactMap(CookingHabit.init(rawValue:))
            if !preferences.isEmpty {
                Section {
                    ForEach(preferences, id: \.rawValue) { habit in
                        Button {
                            Haptics.selection()
                            journal.forget(habit)
                        } label: {
                            HStack {
                                Text(verbatim: habit.name).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Clear")
                        .accessibilityIdentifier("preferences." + habit.rawValue)
                    }
                } header: {
                    Text("For future meals")
                } footer: {
                    Text("These preferences can be sent for meal analysis. Tap one to forget it.")
                }
                .listRowBackground(MacroSettingsRowBackground())
            }

            Section {
                Button {
                    guard reportState == .idle || reportState == .failed else { return }
                    reportState = .sending
                    Haptics.selection()
                    Task { reportState = await UsageSharing.send() ? .sent : .failed }
                } label: {
                    switch reportState {
                    case .idle: Text("Send usage report")
                    case .sending: ProgressView()
                    case .sent: Label("Report sent", systemImage: "checkmark")
                    case .failed: Text("Try again")
                    }
                }
                .disabled(reportState == .sending || reportState == .sent)
                .accessibilityIdentifier("privacy.usage")
            } footer: {
                Text("Send feature counts and edit categories once via Cloudflare to improve MacroScan. No photos, meal details, typed text or account ID.")
            }
            .listRowBackground(MacroSettingsRowBackground())

            Section {
                Link(destination: privacyPolicyURL) {
                    HStack {
                        Text("Privacy Policy")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                Link(destination: privacyEmailURL) {
                    HStack {
                        Text("Contact Privacy Team")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "envelope")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            } header: {
                Text("Resources")
            }
            .listRowBackground(MacroSettingsRowBackground())

            Section {
                Button(role: .destructive) {
                    onRequestDelete()
                } label: {
                    HStack {
                        Spacer()
                        if isDeletingAccount {
                            ProgressView()
                                .tint(.red)
                        } else {
                            Text("Delete Account")
                                .fontWeight(.medium)
                        }
                        Spacer()
                    }
                }
                .disabled(isDeletingAccount)
            } footer: {
                Text("Removes your MacroScan service account and clears all local meal history and goals from this iPhone.")
            }
            .listRowBackground(MacroSettingsRowBackground())
        }
        .listStyle(.insetGrouped)
        .reservingJournalDock()
        .navigationTitle("Privacy & Data")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Help & Support Detail View

private struct ProfileSupportDetailView: View {
    @EnvironmentObject var journal: JournalStore
    @EnvironmentObject var subscription: SubscriptionManager

    @State private var copiedDiagnostics = false

    private let supportURL = URL(string: "https://macroscan-service.antmannacho.workers.dev/support")!
    private let supportEmailURL = supportEmail(subject: String(localized: "Support Request"))

    private struct FAQItem: Identifiable {
        let id = UUID()
        let question: String
        let answer: String
    }

    private let faqs: [FAQItem] = [
        FAQItem(
            question: String(localized: "How does Preview Before Logging work?"),
            answer: String(localized: "Your estimate waits for you, even if you close the app. Tap Add to Today to save it or Not now to discard it.")
        ),
        FAQItem(
            question: String(localized: "How accurate is MacroScan?"),
            answer: String(localized: "Estimates depend on portion size, lighting, and hidden ingredients. For packaged foods, scan the barcode or nutrition label. Ultra Accurate compares foods against USDA FoodData Central.")
        ),
        FAQItem(
            question: String(localized: "What if an estimate or portion is off?"),
            answer: String(localized: "Tap Fix on any preview or logged meal and describe what changed, like “half the rice” or “no dressing.” MacroScan recomputes the meal in place.")
        ),
        FAQItem(
            question: String(localized: "Is there a daily scan limit?"),
            answer: String(localized: "You get three Fast scans a day for free. Accurate and Ultra Accurate require a subscription.")
        ),
        FAQItem(
            question: String(localized: "Where is my meal history stored?"),
            answer: String(localized: "Your meal history and goals are stored locally on your iPhone. You can delete individual meals or clear history anytime.")
        )
    ]

    var body: some View {
        List {
            Section {
                Link(destination: supportURL) {
                    HStack(spacing: 12) {
                        ProfileIconBadge(symbol: "safari.fill", color: Color.primary.opacity(0.08), foreground: .primary)
                        Text("Support Center")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                Link(destination: supportEmailURL) {
                    HStack(spacing: 12) {
                        ProfileIconBadge(symbol: "envelope.fill", color: Color.primary.opacity(0.08), foreground: .primary)
                        Text("Email Support")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                Button {
                    copyDiagnostics()
                } label: {
                    HStack(spacing: 12) {
                        ProfileIconBadge(symbol: copiedDiagnostics ? "checkmark" : "doc.on.doc.fill", color: Color.primary.opacity(0.08), foreground: .primary)
                        Text(copiedDiagnostics ? String(localized: "Diagnostics Copied") : String(localized: "Copy Diagnostics"))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                }
            } header: {
                Text("Get Help")
            } footer: {
                Text("Diagnostics include app version, iOS version, plan tier, and scanner preferences, never your personal details or meal history.")
            }
            .listRowBackground(MacroSettingsRowBackground())

            Section {
                ForEach(faqs) { item in
                    DisclosureGroup(item.question) {
                        Text(item.answer)
                            .font(.footnote)
                            .foregroundStyle(MacroPalette.caption)
                            .padding(.top, 4)
                    }
                }
            } header: {
                Text("Frequently Asked")
            }
            .listRowBackground(MacroSettingsRowBackground())
        }
        .listStyle(.insetGrouped)
        .reservingJournalDock()
        .navigationTitle("Help & Support")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func copyDiagnostics() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let osVersion = UIDevice.current.systemVersion
        func state(_ enabled: Bool) -> String {
            enabled ? String(localized: "On") : String(localized: "Off")
        }
        let summary = [
            String(localized: "MacroScan Diagnostics"),
            String(localized: "Version \(version) (\(build))"),
            "iOS \(osVersion)",
            String(localized: "Plan") + " · " + subscription.planLabel,
            String(localized: "Scan Mode: \(journal.scanMode.label)"),
            String(localized: "Preview before logging") + " · " + state(journal.previewBeforeLogging),
            String(localized: "Circle to Scan") + " · " + state(journal.circleToScanEnabled)
        ].joined(separator: "\n")
        UIPasteboard.general.string = summary
        Haptics.success()
        copiedDiagnostics = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            copiedDiagnostics = false
        }
    }
}

// MARK: - About MacroScan Detail View

private struct ProfileAboutDetailView: View {
    private let privacyPolicyURL = URL(string: "https://macroscan-service.antmannacho.workers.dev/privacy")!
    private let appleTermsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!

    private var versionDisplay: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.0"
        if let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty {
            return String(localized: "Version \(version) (\(build))")
        }
        return String(localized: "Version \(version)")
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    appIconView
                    Text("MacroScan")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                    Text(versionDisplay)
                        .font(.subheadline)
                        .foregroundStyle(MacroPalette.caption)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .listRowBackground(Color.clear)
            }

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("USDA FoodData Central")
                        .font(.subheadline.weight(.semibold))
                    Text("Ultra Accurate nutrition reference data is sourced from the U.S. Department of Agriculture (USDA), Agricultural Research Service, FoodData Central. Packaged barcode metadata is assisted by Open Food Facts.")
                        .font(.footnote)
                        .foregroundStyle(MacroPalette.caption)
                }
                .padding(.vertical, 4)
            } header: {
                Text("Attribution")
            }
            .listRowBackground(MacroSettingsRowBackground())

            Section {
                Link(destination: appleTermsURL) {
                    HStack {
                        Text("Terms of Use (Apple EULA)")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }

                Link(destination: privacyPolicyURL) {
                    HStack {
                        Text("Privacy Policy")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "arrow.up.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
            } header: {
                Text("Legal")
            }
            .listRowBackground(MacroSettingsRowBackground())
        }
        .listStyle(.insetGrouped)
        .reservingJournalDock()
        .navigationTitle("About MacroScan")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private var appIconView: some View {
        if let iconImage = UIImage(named: "MacroScanIcon") {
            Image(uiImage: iconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 76, height: 76)
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.primary)
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(Color(.systemBackground))
            }
            .frame(width: 76, height: 76)
        }
    }
}
