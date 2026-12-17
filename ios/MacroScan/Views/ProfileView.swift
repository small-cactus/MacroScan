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
    var onReplayOnboarding: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    @Environment(\.dynamicTypeSize) private var textSize
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draftName = ""
    @State private var editingName = false
    @FocusState private var isNameFocused: Bool

    @State private var showGoalsEditor = false
    @State private var upgradeAfterFeature = false
    @State private var activeFeatureShowcase: MacroFeatureTopic?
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
                    if !subscription.isUnlimited {
                        unlimitedPromoSection.transition(AppMotion(reduceMotion).row)
                    }
                    goalsCard
                    weekSection
                    restoreSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 16)
                .padding(.bottom, 20)
                .animation(AppMotion(reduceMotion).handoff, value: subscription.isUnlimited)
            }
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
                List {
                    settingsSections
                }
                .listStyle(.insetGrouped)
                .modifier(CompactListSectionSpacing())
                .scrollContentBackground(.hidden)
                .background(MacroCanvasBackground())
                .safeAreaInset(edge: .bottom) {
                    Color.clear.frame(height: 86)
                }
                .toolbar(.visible, for: .navigationBar)
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.large)
            }
            .fullScreenCover(item: $activeFeatureShowcase, onDismiss: {
                guard upgradeAfterFeature else { return }
                upgradeAfterFeature = false
                subscription.presentPaywall(placement: "feature-showcase")
            }) { topic in
                FeatureShowcaseFullSheet(topic: topic) {
                    upgradeAfterFeature = true
                    activeFeatureShowcase = nil
                }
                .environmentObject(subscription)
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
                Text("This permanently deletes your service account, profile photo, weight history, meals, and daily goals from this iPhone. Deleting your account does not cancel active App Store subscriptions—manage those separately with Apple.")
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
    }

    // MARK: - Account Sections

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
                    Text(displayName)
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
            .accessibilityValue(displayName)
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
                    Label(goals == nil ? "Set goals" : "Edit", systemImage: goals == nil ? "plus" : "pencil")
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
                        goal("Protein", goals.proteins, MacroPalette.proteinIcon, MacroPalette.protein)
                        goal("Carbs", goals.carbohydrates, MacroPalette.carbsIcon, MacroPalette.carbs)
                        goal("Fat", goals.fats, MacroPalette.fatIcon, MacroPalette.fat)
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
                Text(grams > 0 ? "\(grams)g" : "–").monospacedDigit()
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
            metricColumn(journal.streak, label: "Day streak", showFlame: true)
            Divider().frame(height: 32)
            metricColumn(journal.entries.count, label: "Meals logged")
            Divider().frame(height: 32)
            metricColumn(journal.uniqueFoodCount, label: "Unique foods")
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
                Text("Log today to keep your \(journal.streak)-day streak going")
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
        let todayIndex = (calendar.component(.weekday, from: today) + 5) % 7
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
                .accessibilityValue((isToday ? "Today, " : "") + (done ? "Logged" : "Not logged"))
            }
        }
    }

    private var restoreSection: some View {
        VStack(spacing: 0) {
            if subscription.isUnlimited || subscription.isPlus {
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
        .buttonStyle(.plain)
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
                    Text(trial ?? "View plans")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.76))
                }
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(trial == nil ? "Upgrade" : "FREE")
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

    private var scannerSection: some View {
        Section {
            HStack(spacing: 12) {
                ProfileIconBadge(symbol: journal.scanMode.symbolName, color: journal.scanMode.accentColor.opacity(0.14), foreground: journal.scanMode.accentColor)

                Picker(
                    "Scan Mode",
                    selection: Binding(
                        get: { journal.scanMode },
                        set: { newMode in
                            Haptics.selection()
                            journal.setScanMode(newMode)
                        }
                    )
                ) {
                    ForEach(ScanMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.menu)
                .tint(.secondary)

                Button {
                    Haptics.selection()
                    activeFeatureShowcase = .scanModes
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About Scan Modes")
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }

            HStack(spacing: 12) {
                ProfileIconBadge(symbol: "timer", color: Color.primary.opacity(0.08), foreground: .primary)

                Toggle(
                    "Preview Before Logging",
                    isOn: Binding(
                        get: { journal.previewBeforeLogging },
                        set: { enabled in
                            Haptics.selection()
                            journal.setPreviewBeforeLogging(enabled)
                        }
                    )
                )
                .tint(MacroPalette.switchTint)

                Button {
                    Haptics.selection()
                    activeFeatureShowcase = .goalPreview
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About Preview Before Logging")
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }

            let canUseCircleToScan = subscription.isUnlimited || subscription.isPlus || journal.isFirstDayAccess
            HStack(spacing: 12) {
                ProfileIconBadge(symbol: "scribble.variable", color: Color.primary.opacity(0.08), foreground: .primary)

                Toggle(
                    isOn: Binding(
                        get: { journal.circleToScanEnabled },
                        set: { enabled in
                            if enabled && !canUseCircleToScan {
                                Haptics.warning()
                                activeFeatureShowcase = .circleToScan
                                return
                            }
                            Haptics.selection()
                            journal.setCircleToScan(enabled)
                        }
                    )
                ) {
                    HStack(spacing: 6) {
                        Text("Circle to Scan")
                        if !canUseCircleToScan {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                                .foregroundStyle(MacroPalette.caption)
                        }
                    }
                }
                .tint(MacroPalette.switchTint)

                Button {
                    Haptics.selection()
                    activeFeatureShowcase = .circleToScan
                } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(MacroPalette.caption)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About Circle to Scan")
            }
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        } header: {
            Text("Scanner")
        }
        .listRowBackground(Color.clear.macroSurface(in: Rectangle()))
    }

    private var dailyGoalsSection: some View {
        Section {
            Button {
                Haptics.selection()
                showGoalsEditor = true
            } label: {
                HStack(spacing: 12) {
                    ProfileIconBadge(symbol: "target", color: Color.primary.opacity(0.08), foreground: .primary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Daily Targets")
                            .foregroundStyle(.primary)
                        Text(formattedGoalsSummary)
                            .font(.caption)
                            .foregroundStyle(MacroPalette.caption)
                            .monospacedDigit()
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onReplayOnboarding {
                Button {
                    Haptics.selection()
                    onReplayOnboarding()
                } label: {
                    HStack(spacing: 12) {
                        ProfileIconBadge(symbol: "arrow.counterclockwise", color: Color.primary.opacity(0.08), foreground: .primary)
                        Text("Run Goal Setup")
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Daily Goals")
        }
        .listRowBackground(Color.clear.macroSurface(in: Rectangle()))
    }

    private var appAndPrivacySection: some View {
        Section {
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
                    ProfileIconBadge(symbol: "hand.raised.fill", color: Color.primary.opacity(0.08), foreground: .primary)
                    Text("Privacy & Data")
                }
            }

            NavigationLink {
                ProfileSupportDetailView()
                    .environmentObject(journal)
                    .environmentObject(subscription)
            } label: {
                HStack(spacing: 12) {
                    ProfileIconBadge(symbol: "questionmark", color: Color.primary.opacity(0.08), foreground: .primary)
                    Text("Help & Support")
                }
            }

            NavigationLink {
                ProfileAboutDetailView()
            } label: {
                HStack(spacing: 12) {
                    ProfileIconBadge(symbol: "info", color: Color.primary.opacity(0.08), foreground: .primary)
                    Text("About MacroScan")
                }
            }
        } header: {
            Text("App & Privacy")
        }
        .listRowBackground(Color.clear.macroSurface(in: Rectangle()))
    }

    // MARK: - Helpers & Actions

    private var formattedGoalsSummary: String {
        guard let g = journal.goals, g.hasCalorieGoal else {
            return "Not set"
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        let calText = formatter.string(from: NSNumber(value: g.calories)) ?? "\(g.calories)"
        var parts = ["\(calText) cal"]
        if g.proteins > 0 { parts.append("\(g.proteins)g P") }
        if g.carbohydrates > 0 { parts.append("\(g.carbohydrates)g C") }
        if g.fats > 0 { parts.append("\(g.fats)g F") }
        return parts.joined(separator: " · ")
    }

    private func commitNameEdit() {
        let trimmed = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != displayName && !isDeletingAccount {
            journal.saveProfile(name: trimmed)
            Haptics.play(.saved)
        }
        draftName = displayName
    }

    private func loadAvatar(_ item: PhotosPickerItem) async {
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
        guard !Task.isCancelled, !isDeletingAccount, photo == item else { return }
        guard let jpeg else {
            accountAlertTitle = "Photo unavailable"
            accountAlertMessage = "Try another photo or download it to this iPhone first."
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
                Haptics.success()
            } catch {
                accountAlertTitle = "Could Not Delete Account"
                accountAlertMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Apple Settings Icon Badge

private struct CompactListSectionSpacing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.listSectionSpacing(.compact)
        } else {
            content
        }
    }
}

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

// MARK: - Feature Showcase Topic & Full-Screen Visual Sheets

enum MacroFeatureTopic: String, Identifiable, CaseIterable {
    case scanModes
    case goalPreview
    case circleToScan

    var id: String { rawValue }

    var eyebrow: String {
        switch self {
        case .scanModes: return "SCANNING ENGINE"
        case .goalPreview: return "GOAL-FIRST TRACKING"
        case .circleToScan: return "PRECISION MASKING"
        }
    }

    var title: String {
        switch self {
        case .scanModes: return "Three Speeds.\nZero Guesswork."
        case .goalPreview: return "Know Before\nYou Log It."
        case .circleToScan: return "Circle Exactly\nWhat You Ate."
        }
    }

    var summary: String {
        switch self {
        case .scanModes:
            return "Switch between Fast for instant everyday tracking, Accurate for complex plates, and USDA Deep Search for verified laboratory nutrition."
        case .goalPreview:
            return "Review a meal before it’s added. Open the details or edit the estimate to pause the 15-second countdown."
        case .circleToScan:
            return "Shared appetizers or half-eaten plates? Highlight the bites you want counted or cross out what stayed on the table."
        }
    }

    var symbol: String {
        switch self {
        case .scanModes: return "bolt.fill"
        case .goalPreview: return "timer"
        case .circleToScan: return "scribble.variable"
        }
    }

    var highlights: [(symbol: String, title: String, detail: String)] {
        switch self {
        case .scanModes:
            return [
                ("bolt.fill", "Fast", "Sub-second estimates tuned for daily momentum."),
                ("scope", "Accurate", "Multi-ingredient breakdown for sauces, oils, and mixed bowls."),
                ("magnifyingglass", "Deep Search (USDA)", "Matches directly against USDA FoodData Central with citations.")
            ]
        case .goalPreview:
            return [
                ("chart.pie.fill", "Live Remaining Preview", "See calories and macros left before committing."),
                ("timer", "15-Second Auto-Add", "Hands-free countdown logs automatically unless you skip."),
                ("arrow.uturn.backward", "One-Tap Undo", "Already-eaten meals auto-log and can be undone in a tap.")
            ]
        case .circleToScan:
            return [
                ("checkmark.circle.fill", "Include Only What’s Yours", "Circle your side of a shared table or buffet plate."),
                ("xmark.circle.fill", "Exclude Leftovers", "Cross out uneaten sides, buns, or dressings."),
                ("slider.horizontal.3", "Fix Anything Anytime", "Describe adjustments in plain words to recompute in place.")
            ]
        }
    }
}

struct FeatureShowcaseFullSheet: View {
    let topic: MacroFeatureTopic
    let onUpgrade: () -> Void

    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .topTrailing) {
            MacroCanvasBackground()

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    Spacer().frame(height: 36)

                    // Eyebrow & headline
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Image(systemName: topic.symbol)
                                .font(.system(size: 11, weight: .bold))
                            Text(topic.eyebrow)
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .tracking(1.0)
                        }
                        .foregroundStyle(MacroPalette.caption)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.07))

                        Text(topic.title)
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .tracking(-0.7)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(topic.summary)
                            .font(.system(size: 15.5, weight: .regular, design: .rounded))
                            .foregroundStyle(MacroPalette.caption)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // Rich custom visual preview card for each feature
                    featureVisualCard

                    // Three sharp highlight rows
                    VStack(spacing: 0) {
                        ForEach(Array(topic.highlights.enumerated()), id: \.offset) { idx, item in
                            HStack(alignment: .top, spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                        .frame(width: 34, height: 34)
                                    Image(systemName: item.symbol)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(.primary)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title)
                                        .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.primary)
                                    Text(item.detail)
                                        .font(.system(size: 13.5, weight: .regular, design: .rounded))
                                        .foregroundStyle(MacroPalette.caption)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 14)
                            .padding(.horizontal, 16)

                            if idx < topic.highlights.count - 1 {
                                Divider().padding(.leading, 64)
                            }
                        }
                    }
                    .macroCard(22)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22)
                            .strokeBorder(MacroPalette.cardBorder(for: colorScheme), lineWidth: 1)
                    )

                    // Action buttons
                    VStack(spacing: 10) {
                        if !subscription.isUnlimited {
                            Button {
                                Haptics.impact(.medium)
                                onUpgrade()
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "crown.fill")
                                        .font(.system(size: 14, weight: .semibold))
                                    Text("Unlock with MacroScan Unlimited")
                                        .font(.system(size: 16.5, weight: .bold, design: .rounded))
                                }
                                .foregroundStyle(colorScheme == .dark ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 54)
                                .background(Capsule().fill(Color.primary))
                            }
                            .buttonStyle(.plain)
                        }

                        Button {
                            Haptics.selection()
                            dismiss()
                        } label: {
                            Text(subscription.isUnlimited ? "Done" : "Maybe Later")
                                .font(.system(size: 15.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 48)
                                .background(
                                    Capsule()
                                        .fill(Color.primary.opacity(0.08))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
                .padding(.horizontal, 22)
            }

            // Native liquid glass close button
            Group {
                if #available(iOS 26.0, *) {
                    Button {
                        Haptics.selection()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                } else {
                    Button {
                        Haptics.selection()
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 38, height: 38)
                            .macroGlass(in: Circle(), interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 16)
            .padding(.trailing, 20)
            .accessibilityLabel("Close")
        }
    }

    @ViewBuilder
    private var featureVisualCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch topic {
            case .scanModes:
                VStack(spacing: 10) {
                    modeShowcaseRow(symbol: "bolt.fill", name: "Fast", tag: "~1.2s", active: false)
                    modeShowcaseRow(symbol: "scope", name: "Accurate", tag: "Multi-item", active: false)
                    modeShowcaseRow(symbol: "magnifyingglass", name: "Deep Search", tag: "USDA Verified", active: true)
                }
            case .goalPreview:
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("AFTER THIS MEAL")
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundStyle(MacroPalette.caption)
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text("1,380")
                                    .font(.system(size: 30, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                Text("calories left")
                                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                                    .foregroundStyle(MacroPalette.caption)
                            }
                        }
                        Spacer()
                        ZStack {
                            Circle()
                                .stroke(Color.primary.opacity(0.12), lineWidth: 5)
                            Circle()
                                .trim(from: 0, to: 0.72)
                                .stroke(Color.primary, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text("4s")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .monospacedDigit()
                        }
                        .frame(width: 48, height: 48)
                    }

                    HStack(spacing: 14) {
                        showcaseMacroPill(symbol: MacroPalette.proteinIcon, tint: MacroPalette.protein, text: "46g P")
                        showcaseMacroPill(symbol: MacroPalette.carbsIcon, tint: MacroPalette.carbs, text: "58g C")
                        showcaseMacroPill(symbol: MacroPalette.fatIcon, tint: MacroPalette.fat, text: "22g F")
                    }
                }
            case .circleToScan:
                ZStack {
                    if let img = UIImage(named: "WelcomeFood") {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(height: 176)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 176)
                    }

                    // Crisp monochrome include / exclude mask overlay aligned directly over bread & olives
                    Circle()
                        .strokeBorder(style: StrokeStyle(lineWidth: 2.8, dash: [7, 5]))
                        .foregroundStyle(.white)
                        .frame(width: 102, height: 102)
                        .offset(x: -14, y: -22)

                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11.5, weight: .bold))
                        Text("Counted")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.white))
                    .offset(x: -14, y: 40)

                    ZStack {
                        Circle()
                            .fill(Color.black.opacity(0.45))
                            .frame(width: 68, height: 68)
                        Circle()
                            .strokeBorder(style: StrokeStyle(lineWidth: 2.2, dash: [5, 4]))
                            .foregroundStyle(Color.white.opacity(0.75))
                            .frame(width: 68, height: 68)
                        Image(systemName: "xmark")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    .offset(x: -120, y: 8)

                    HStack(spacing: 5) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5, weight: .bold))
                        Text("Excluded")
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.78)))
                    .offset(x: -112, y: 56)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macroCard(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .strokeBorder(MacroPalette.cardBorder(for: colorScheme), lineWidth: 1)
        )
    }

    private func modeShowcaseRow(symbol: String, name: String, tag: String, active: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(active ? (colorScheme == .dark ? .black : .white) : .primary)
                .frame(width: 28, height: 28)
                .background(
                    Circle()
                        .fill(active ? Color.primary : Color.primary.opacity(0.08))
                )

            Text(name)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            Spacer()

            Text(tag)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(active ? (colorScheme == .dark ? .black : .white) : .secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    Capsule()
                        .fill(active ? Color.primary : Color.primary.opacity(0.07))
                )
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .macroSurface(in: RoundedRectangle(cornerRadius: 14), fallback: active ? Color.primary.opacity(0.06) : .clear)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(active ? Color.primary.opacity(0.28) : Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func showcaseMacroPill(symbol: String, tint: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .macroSurface(in: Capsule(), fallback: Color.primary.opacity(0.06))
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

    init(initialGoals: DailyGoals, onSave: @escaping (DailyGoals) -> Void) {
        self.onSave = onSave
        _caloriesText = State(initialValue: "\(max(0, initialGoals.calories))")
        _proteinText = State(initialValue: "\(max(0, initialGoals.proteins))")
        _carbsText = State(initialValue: "\(max(0, initialGoals.carbohydrates))")
        _fatText = State(initialValue: "\(max(0, initialGoals.fats))")
    }

    private var parsedGoals: DailyGoals {
        DailyGoals(
            calories: max(0, Int(caloriesText.filter(\.isNumber)) ?? 0),
            proteins: max(0, Int(proteinText.filter(\.isNumber)) ?? 0),
            carbohydrates: max(0, Int(carbsText.filter(\.isNumber)) ?? 0),
            fats: max(0, Int(fatText.filter(\.isNumber)) ?? 0)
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
                        field("Protein", .protein, $proteinText, MacroPalette.proteinIcon, MacroPalette.protein)
                        field("Carbs", .carbs, $carbsText, MacroPalette.carbsIcon, MacroPalette.carbs)
                        field("Fat", .fat, $fatText, MacroPalette.fatIcon, MacroPalette.fat)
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
                                preset("Cut", DailyGoals(calories: 1800, proteins: 150, carbohydrates: 175, fats: 55))
                                preset("Maintain", .default)
                                preset("Active", DailyGoals(calories: 2400, proteins: 175, carbohydrates: 270, fats: 70))
                                preset("Bulk", DailyGoals(calories: 2800, proteins: 190, carbohydrates: 340, fats: 75))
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
        Binding(get: { text.wrappedValue }, set: { input in
            text.wrappedValue = String(input.filter { $0.isASCII && $0.isNumber }.prefix(5))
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
        .accessibilityLabel(change > 0 ? "Add 50 calories" : "Subtract 50 calories")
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
        }
    }
}

private struct MacroSettingsRowBackground: View {
    var body: some View {
        Color.clear.macroSurface(in: Rectangle(), fallback: Color(uiColor: .secondarySystemGroupedBackground))
    }
}

// MARK: - Privacy & Data Detail View

private struct ProfilePrivacyDetailView: View {
    @EnvironmentObject var journal: JournalStore
    let isDeletingAccount: Bool
    let onRequestDelete: () -> Void

    private let privacyPolicyURL = URL(string: "https://macroscan-service.antmannacho.workers.dev/privacy")!
    private let privacyEmailURL = URL(string: "mailto:macroscan.help@gmail.com?subject=Privacy%20Inquiry")!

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
                Text("Scanning sends the meal photo or text you select to OpenAI for a nutrition estimate. Turning this off cancels pending scans and keeps your journal available.")
            }
            .listRowBackground(MacroSettingsRowBackground())

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Stored On Your iPhone", systemImage: "iphone")
                        .font(.subheadline.weight(.semibold))
                    Text("Your meal history, photos, and daily goals are saved locally on this device. MacroScan’s service stores only a pseudonymous account, session token, and daily usage counts.")
                        .font(.footnote)
                        .foregroundStyle(MacroPalette.caption)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 6) {
                    Label("How Estimates Work", systemImage: "doc.text.magnifyingglass")
                        .font(.subheadline.weight(.semibold))
                    Text("Selected photos, meal text, and corrections are sent through Cloudflare to OpenAI with storage disabled. Scanned barcodes are looked up with Open Food Facts, and Deep Search references USDA FoodData Central.")
                        .font(.footnote)
                        .foregroundStyle(MacroPalette.caption)
                }
                .padding(.vertical, 4)
            } header: {
                Text("Data Handling")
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
    private let supportEmailURL = URL(string: "mailto:macroscan.help@gmail.com?subject=Support%20Request")!

    private struct FAQItem: Identifiable {
        let id = UUID()
        let question: String
        let answer: String
    }

    private let faqs: [FAQItem] = [
        FAQItem(
            question: "How does Preview Before Logging work?",
            answer: "By default, scanning food shows how it affects today’s remaining calories and macros before saving it. Tap Add to Today to log it, or wait for the 15-second auto-add timer. Meals that already look eaten are logged automatically with an Undo option."
        ),
        FAQItem(
            question: "How accurate is MacroScan?",
            answer: "Estimates depend on portion size, lighting, and hidden ingredients. For packaged foods, scan the barcode or nutrition label. Deep Search compares foods against USDA FoodData Central."
        ),
        FAQItem(
            question: "What if an estimate or portion is off?",
            answer: "Tap Fix on any preview or logged meal and describe what changed—like “half the rice” or “no dressing.” MacroScan recomputes the meal in place."
        ),
        FAQItem(
            question: "Is there a daily scan limit?",
            answer: "After first-day access, the free plan includes five daily scans, including up to one Accurate and one Deep Search scan. MacroScan Unlimited removes daily limits."
        ),
        FAQItem(
            question: "Where is my meal history stored?",
            answer: "Your meal history and goals are stored locally on your iPhone. You can delete individual meals or clear history anytime."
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
                        Text(copiedDiagnostics ? "Diagnostics Copied" : "Copy Diagnostics")
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                }
            } header: {
                Text("Get Help")
            } footer: {
                Text("Diagnostics include app version, iOS version, plan tier, and scanner preferences—never your personal details or meal history.")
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
        .navigationTitle("Help & Support")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func copyDiagnostics() {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.2"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let osVersion = UIDevice.current.systemVersion
        let summary = """
        MacroScan Diagnostics
        Version: \(version) (\(build))
        iOS: \(osVersion)
        Plan: \(subscription.planLabel)
        Scan Mode: \(journal.scanMode.rawValue)
        Preview Before Logging: \(journal.previewBeforeLogging ? "On" : "Off")
        Circle to Scan: \(journal.circleToScanEnabled ? "On" : "Off")
        """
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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.2"
        if let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty {
            return "Version \(version) (\(build))"
        }
        return "Version \(version)"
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
                highlightRow(
                    symbol: "eye.fill",
                    title: "Preview Before Logging",
                    detail: "See how any meal affects today’s calories and macros before saving it."
                )
                highlightRow(
                    symbol: "magnifyingglass",
                    title: "Deep Search (USDA)",
                    detail: "Verifies nutrition against USDA FoodData Central records with citations."
                )
                highlightRow(
                    symbol: "scribble.variable",
                    title: "Circle to Scan",
                    detail: "Highlight the foods you ate or exclude items left on the plate."
                )
                highlightRow(
                    symbol: "slider.horizontal.3",
                    title: "Instant Corrections",
                    detail: "Tap Fix on any estimate to adjust portions or ingredients in place."
                )
            } header: {
                Text("Highlights")
            }
            .listRowBackground(MacroSettingsRowBackground())

            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("USDA FoodData Central")
                        .font(.subheadline.weight(.semibold))
                    Text("Deep Search nutrition reference data is sourced from the U.S. Department of Agriculture (USDA), Agricultural Research Service, FoodData Central. Packaged barcode metadata is assisted by Open Food Facts.")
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

    private func highlightRow(symbol: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ProfileIconBadge(symbol: symbol, color: Color.primary.opacity(0.08), foreground: .primary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MacroPalette.caption)
            }
        }
        .padding(.vertical, 2)
    }
}
