import PhotosUI
import StoreKit
import SwiftUI
import UIKit

// MARK: - Root Tab Enum

enum AppTab: String, Hashable, CaseIterable, Identifiable {
    case home
    case insights
    case profile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: return String(localized: "Home")
        case .insights: return String(localized: "Insights")
        case .profile: return String(localized: "Profile")
        }
    }

    var symbol: String {
        switch self {
        case .home: return "house.fill"
        case .insights: return "chart.bar.fill"
        case .profile: return "person.fill"
        }
    }
}

// MARK: - Circle-to-Scan Modal Payload

struct CircleImageWrapper: Identifiable {
    let id = UUID()
    let photo: MealPhoto
    let barcode: String?
    let mode: ScanMode
}

// MARK: - App Entry Point

enum AppAppearance: String, CaseIterable {
    case light = "Light"
    case dark = "Dark"
    case system = "System"

    static let preferenceKey = "ms_appearance"

    var localizedLabel: String {
        switch self {
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        case .system: return String(localized: "System")
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return nil
        }
    }
}

@main
struct MacroScanApp: App {
    @AppStorage(AppAppearance.preferenceKey) private var appearance = AppAppearance.light
    @StateObject private var journal = JournalStore()
    @StateObject private var subscription = SubscriptionManager()

    var body: some Scene {
        WindowGroup {
            RootTabContainer()
                .id(journal.resetGeneration)
                .preferredColorScheme(appearance.scheme)
                .environmentObject(journal)
                .environmentObject(subscription)
                .tint(.primary)
        }
    }
}

// MARK: - Root Navigation & Authentic iOS 26 Liquid Glass Tab Bar + Morphing Right-Hand Scan Button

struct RootTabContainer: View {
    @EnvironmentObject private var journal: JournalStore
    @EnvironmentObject private var subscription: SubscriptionManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.requestReview) private var requestReview

    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .home
    @State private var homeDay = AppDateKey.key(for: Date())
    @State private var insightsSection: InsightsSection = .analytics
    @State private var openSettingsOnProfile = false

    @State private var scanMenuExpanded = false
    @AppStorage("ms_scan_orb_opens") private var scanOrbOpens = 0
    @State private var showFirstViewLabels = true

    @State private var cameraPresented = false
    @State private var offerCoverPresented = false
    @State private var showPhotoPicker = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showTypeMealSheet = false
    @State private var manualMealText = ""
    @State private var circleImageWrapper: CircleImageWrapper?
    @State private var pendingCircle: CircleImageWrapper?
    @State private var pendingScan: ScanInput?
    @State private var photoLoadFailed = false
    @State private var loadingPhotos = 0

    @State private var onboardingOfferPending = false
    @State private var forcedWelcome = false
    @State private var forcedOnboardingStep: OnboardingStep = .welcome
    @State private var bypassOnboardingForRoute = false
    @State private var didHandleLaunchArguments = false
    @State private var hasLaunched = false
    @State private var dismissedFloatingPreviewJobId: String?
    @State private var inspectedPreviewMeal: (meal: MealEntry, jobId: String)?
    @State private var inspectedDebugRecordID: String?
    @State private var previewFixTarget: MealCorrection?
    @State private var pendingPreviewFix: MealCorrection?

    @State private var arrivingFromSetup = false
    @Namespace private var tabSelectionNS
    @Namespace private var presentationNS
    @Namespace private var glassMorphNS

    #if DEBUG
    @State private var debugDetailMeal: MealEntry?
    #endif

    private var shouldShowWelcome: Bool {
        if forcedWelcome { return true }
        if bypassOnboardingForRoute { return false }
        return !journal.isOnboarded
    }

    // Present above the active scanner or draft so dismissing the offer returns in place.
    private func offerBinding(_ active: Bool) -> Binding<Bool> {
        Binding(get: { active && offerCoverPresented }, set: { if active { offerCoverPresented = $0 } })
    }

    private var subscriptionAlertBinding: Binding<Bool> {
        Binding(
            get: { subscription.alertMessage != nil && !subscription.paywallPresented && !offerCoverPresented },
            set: { if !$0 { subscription.alertMessage = nil } }
        )
    }

    var body: some View {
        ZStack {
            if shouldShowWelcome {
                WelcomeOnboardingView(initialStep: forcedOnboardingStep, onComplete: { [firstSetup = !journal.isOnboarded] in
                    // The guest profile is already saved when this callback runs.
                    arrivingFromSetup = true
                    selectedTab = .home
                    onboardingOfferPending = firstSetup
                    forcedWelcome = false
                    forcedOnboardingStep = .welcome
                })
                .id(forcedOnboardingStep)
                .transition(motion.setup)
                .zIndex(1)
            } else {
                mainAppShell
                    .transition(motion.journal)
                    .opacity(hasLaunched ? 1 : 0.52)
                    .offset(y: hasLaunched || reduceMotion ? 0 : 9)
                    .animation(reduceMotion ? motion.fade : .easeOut(duration: 0.34), value: hasLaunched)
            }
        }
        .background(MacroPalette.canvas(for: colorScheme).ignoresSafeArea())
        .blur(radius: subscription.paywallPresented && PaywallDesign(placement: subscription.paywallPlacement) == .scanLimit ? 2.8 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.32), value: subscription.paywallPresented)
        .animation(motion.setupHandoff, value: shouldShowWelcome)
        .tint(.primary)
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images,
            preferredItemEncoding: .current,
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotoItem) { newItem in
            guard let newItem else { return }
            handlePickedPhoto(newItem)
        }
        .sheet(isPresented: $showTypeMealSheet, onDismiss: {
            manualMealText = ""
            submitPendingScan()
        }) {
            TypeMealSheet(
                text: $manualMealText,
                scanMode: Binding(
                    get: { journal.scanMode },
                    set: { journal.chooseMode($0, subscription: subscription) }
                ),
                onSubmit: submitManualMeal
            )
            .fullScreenCover(isPresented: offerBinding(showTypeMealSheet)) { PaywallView() }
        }
        .task(id: subscription.paywallPresented) {
            // Hold the transparent modal until the card and backdrop have independently
            // settled. A new presentation cancels a pending removal.
            let presenting = subscription.paywallPresented
            guard presenting != offerCoverPresented else { return }
            if !presenting {
                do { try await Task.sleep(for: .seconds(PaywallView.exitDuration)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { offerCoverPresented = presenting }
        }
        .fullScreenCover(isPresented: offerBinding(!cameraPresented && !showTypeMealSheet)) {
            PaywallView()
                .environmentObject(subscription)
        }
        .fullScreenCover(isPresented: $cameraPresented, onDismiss: submitPendingScan) {
            CameraView(
                selectedMode: Binding(
                    get: { journal.scanMode },
                    set: { journal.chooseMode($0, subscription: subscription) }
                ),
                initialUseCircle: journal.circleToScanEnabled && journal.canCircle(subscription),
                onCapture: { photo, barcode, mode, useCircle in
                    selectedTab = .home
                    if useCircle {
                        pendingCircle = CircleImageWrapper(photo: photo, barcode: barcode, mode: mode)
                    } else {
                        pendingScan = photo.input(mode: mode, preview: journal.previewBeforeLogging, barcode: barcode)
                    }
                }
            )
            .fullScreenCover(isPresented: offerBinding(cameraPresented)) { PaywallView() }
            .zoomFrom("camera", in: presentationNS, reduced: reduceMotion)
        }
        .fullScreenCover(item: $circleImageWrapper, onDismiss: submitPendingScan) { wrapper in
            CircleToScanView(
                image: wrapper.photo.image,
                onSubmit: { flattenedBase64, selection in
                    pendingScan = wrapper.photo.input(
                        mode: wrapper.mode, preview: journal.previewBeforeLogging,
                        barcode: wrapper.barcode, selection: selection, flattened: flattenedBase64
                    )
                    circleImageWrapper = nil
                    selectedTab = .home
                },
                onCancel: {
                    circleImageWrapper = nil
                }
            )
        }
        .alert("Couldn’t open photo", isPresented: $photoLoadFailed) {
            Button("Choose another") { showPhotoPicker = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Make sure the photo is downloaded or try another image.")
        }
        .alert("MacroScan", isPresented: subscriptionAlertBinding) {
            Button("OK", role: .cancel) { subscription.alertMessage = nil }
        } message: {
            Text(subscription.alertMessage ?? "")
        }
        .onAppear {
            hasLaunched = true
            LocalMetrics.record(.launch)
            Haptics.prepare()
            if !didHandleLaunchArguments && journal.resetGeneration == 0 {
                didHandleLaunchArguments = true
                handleLaunchArguments()
            }
            journal.refreshUsage()
        }
        .onReceive(subscription.$activeProductID) { productID in
            journal.usePaidScanModes(productID != nil || subscription.betaScanProof != nil)
        }
        #if MACROSCAN_BETA_ACCESS
        .onChange(of: subscription.betaScanProof != nil) { enabled in
            journal.usePaidScanModes(enabled || subscription.activeProductID != nil)
        }
        #endif
        .onChange(of: cameraPresented) { if $0 { LocalMetrics.record(.camera) } }
        .onChange(of: showPhotoPicker) { if $0 { LocalMetrics.record(.gallery) } }
        .onChange(of: showTypeMealSheet) { if $0 { LocalMetrics.record(.typed) } }
        .onChange(of: insightsSection) { if $0 == .history { LocalMetrics.record(.history) } }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                journal.refreshUsage()
                journal.refreshMealReminders()
                Task { await subscription.refreshEntitlements() }
            }
        }
        .task(id: onboardingOfferPending) {
            // Never surprise someone with a late paywall if the store is offline.
            guard onboardingOfferPending else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            onboardingOfferPending = false
        }
        .task(id: canOfferAfterSetup) {
            guard canOfferAfterSetup else { return }
            defer { onboardingOfferPending = false }
            // StoreKit may not have been reachable at launch. Retry only during the offer window.
            guard !subscription.isUnlimited, !subscription.isPlus else { return }
            if subscription.options.isEmpty {
                await subscription.loadOffers()
                guard !Task.isCancelled, !subscription.options.isEmpty else { return }
            }
            do { try await Task.sleep(for: motion.setupOfferDelay) } catch { return }
            guard canOfferAfterSetup, let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
                let root = scene.keyWindow?.rootViewController, root.presentedViewController == nil else { return }
            subscription.presentPaywall(placement: "onboarding")
        }
        .task(id: journal.firstMealOfferID) {
            guard let id = journal.firstMealOfferID else { return }
            do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
            guard journal.firstMealOfferID == id else { return }
            journal.firstMealOfferID = nil
            guard isIdle, !onboardingOfferPending, selectedTab == .home,
                  homeDay == journal.todayKey, let meal = journal.entries.first, meal.scanId == id,
                  let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                  let root = scene.keyWindow?.rootViewController, root.presentedViewController == nil else { return }
            subscription.presentPaywall(placement: "first-meal", image: journal.thumbnail(for: id) ?? meal.decodedImage())
        }
        .task(id: canPromptPostScanReview) {
            guard canPromptPostScanReview else { return }
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard canPromptPostScanReview,
                  let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                  let root = scene.keyWindow?.rootViewController, root.presentedViewController == nil else { return }
            ReviewTiming.markRequested()
            LocalMetrics.record(.reviewRequested)
            requestReview()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            homeDay = journal.todayKey
            journal.refreshMealReminders()
        }
        .onChange(of: selectedTab) { tab in
            if tab != .home { arrivingFromSetup = false }
            LocalMetrics.visit(tab)
            if tab == .home { homeDay = journal.todayKey }
        }
        .onOpenURL { url in
            handleIncomingURL(url)
        }
        .onChange(of: journal.isOnboarded) { onboarded in
            if onboarded { forcedWelcome = false }
        }
        #if DEBUG
        .sheet(item: $debugDetailMeal) { meal in
            MealDetailSheet(
                meal: meal,
                onFix: { _ in },
                onDelete: { target in
                    journal.removeMeal(target)
                },
                onRepeat: { target in
                    journal.repeatMeal(target)
                }
            )
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(32)
        }
        #endif
    }

    // MARK: - Main 3-Tab Shell + Floating Native Liquid Glass Bar with Right-Hand Morphing Scan Button

    private var motion: AppMotion { AppMotion(reduceMotion) }

    private var visibleReview: (job: ScanJob, meal: MealEntry)? {
        // Do not project a different meal's calories behind a question or
        // start its countdown while the user is typing about another photo.
        guard selectedTab == .home, !scanMenuExpanded, !showTypeMealSheet, !cameraPresented,
              !showPhotoPicker, circleImageWrapper == nil, !subscription.paywallPresented,
              journal.pendingQuestion == nil,
              let review = journal.activePreviewJob, dismissedFloatingPreviewJobId != review.job.id else { return nil }
        return review
    }

    private var canPresentScanResponse: Bool {
        !shouldShowWelcome && !scanMenuExpanded && !cameraPresented &&
        !photoLoadFailed && pendingCircle == nil && pendingScan == nil && !showPhotoPicker && loadingPhotos == 0 && circleImageWrapper == nil && !showTypeMealSheet &&
        !subscription.paywallPresented && subscription.alertMessage == nil && !subscription.isPurchasing &&
        !subscription.isRestoring && inspectedPreviewMeal == nil && inspectedDebugRecordID == nil && previewFixTarget == nil && pendingPreviewFix == nil
    }

    private var isIdle: Bool {
        scenePhase == .active && canPresentScanResponse && journal.jobs.isEmpty
    }

    private var canOfferAfterSetup: Bool {
        onboardingOfferPending && subscription.initialStoreCheckComplete && isIdle &&
        selectedTab == .home
    }

    private var canPromptPostScanReview: Bool {
        isIdle && selectedTab == .home && homeDay == journal.todayKey &&
        journal.firstMealOfferID == nil && !onboardingOfferPending &&
        !journal.exhausted(isUnlimited: subscription.isUnlimited, isPlus: subscription.isPlus) &&
        ReviewTiming.eligibleForPostScan(journal.entries)
    }

    private var mainAppShell: some View {
        let review = visibleReview
        let reviewing = review != nil
        let paused = inspectedPreviewMeal != nil || inspectedDebugRecordID != nil || previewFixTarget != nil || pendingPreviewFix != nil ||
            journal.firstFailedJob != nil || subscription.alertMessage != nil
        return ZStack(alignment: .bottom) {
            Group {
                switch selectedTab {
                case .home:
                    HomeView(
                        selectedTab: $selectedTab,
                        arrivingFromSetup: arrivingFromSetup,
                        selectedDayKey: $homeDay,
                        // The queue suspends a preview during an edit. Hold its
                        // projection until the replacement or cancellation arrives.
                        reviewMeal: previewFixTarget?.meal ?? review?.meal,
                        reviewPaused: paused,
                        canPresentScanResponse: canPresentScanResponse,
                        dismissedPreviewJobId: $dismissedFloatingPreviewJobId,
                        onOpenCamera: {
                            cameraPresented = true
                        },
                        onOpenManual: {
                            manualMealText = ""
                            showTypeMealSheet = true
                        },
                        onOpenCircle: { image in
                            circleImageWrapper = CircleImageWrapper(
                                photo: MealPhoto(image: image),
                                barcode: nil,
                                mode: journal.scanMode
                            )
                        },
                        onOpenHistory: {
                            insightsSection = .history
                            selectedTab = .insights
                        }
                    )
                case .insights:
                    InsightsView(initialSection: $insightsSection)
                case .profile:
                    ProfileView(showSettingsSheet: $openSettingsOnProfile)
                }
            }
            .id(selectedTab)
            .transition(motion.blurFade)
            .animation(motion.tab, value: selectedTab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: 76)
            }

            if loadingPhotos > 0 && !reviewing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Opening photo…").font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 18).frame(height: 52)
                .background { MacroSurface(shape: Capsule()) { _ in Capsule().fill(.regularMaterial) } }
                .padding(.bottom, 82)
                .transition(motion.tray)
            }

            if scanMenuExpanded {
                Color.black.opacity(colorScheme == .dark ? 0.38 : 0.14)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        closeScanMenu()
                    }
            }

            liquidGlassBottomDock
                .padding(.horizontal, 16)
                .padding(.bottom, 0)
                .opacity(reviewing ? 0 : 1)
                .offset(y: reviewing && !reduceMotion ? 18 : 0)
                .allowsHitTesting(!reviewing)
                .accessibilityHidden(reviewing)
                .setupEntrance(6, enabled: arrivingFromSetup)

            // Leave the dock available until the scan is ready for review.
            if let active = review {
                Color.black.opacity(colorScheme == .dark ? 0.20 : 0.14)
                    .zIndex(2)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        withAnimation(motion.handoff) {
                            dismissedFloatingPreviewJobId = active.job.id
                        }
                    }

                MealPreviewSheet(
                    job: active.job,
                    meal: active.meal,
                    onConfirm: {
                        withAnimation(motion.handoff) {
                            journal.commitPreview(jobId: active.job.id)
                            dismissedFloatingPreviewJobId = nil
                        }
                    },
                    onDiscard: {
                        withAnimation(motion.handoff) {
                            journal.discardPreview(jobId: active.job.id)
                            dismissedFloatingPreviewJobId = nil
                        }
                    },
                    onFix: {
                        previewFixTarget = MealCorrection(meal: active.meal,
                                                          previewID: active.job.id)
                    },
                    onInspectDetails: {
                        inspectedPreviewMeal = (active.meal, active.job.id)
                    },
                    paused: paused,
                    debugRecord: subscription.scanDebugEnabled ? journal.debugRecord(for: active.job.id) : nil,
                    onInspectDebug: subscription.scanDebugEnabled ? {
                        inspectedDebugRecordID = active.job.id
                    } : nil,
                    onDismiss: {
                        withAnimation(motion.handoff) {
                            dismissedFloatingPreviewJobId = active.job.id
                        }
                    }
                )
                .environmentObject(journal)
                .id(active.job.id)
                .accessibilityHidden(inspectedPreviewMeal != nil)
                // A full-height host reaches below the home indicator. Only the
                // card receives the common inset, so its three margins match.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.horizontal, MacroSheetStyle.inset)
                .padding(.bottom, MacroSheetStyle.inset)
                .ignoresSafeArea(.container, edges: .bottom)
                .transition(motion.review)
                .onAppear { Haptics.play(.unfold) }
                .zIndex(3)
            }
        }
        .animation(motion.handoff, value: review?.job.id)
        .animation(motion.handoff, value: journal.pendingJobs.map(\.id))
        .animation(motion.control, value: selectedTab)
        .animation(motion.control, value: loadingPhotos)
        .sheet(isPresented: Binding(
            get: { inspectedPreviewMeal != nil },
            set: { if !$0 { inspectedPreviewMeal = nil } }
        ), onDismiss: {
            previewFixTarget = pendingPreviewFix
            pendingPreviewFix = nil
        }) {
            if let ctx = inspectedPreviewMeal {
                MealDetailSheet(
                    meal: ctx.meal,
                    previewJobId: ctx.jobId,
                    isPreview: true,
                    autoLogged: false,
                    onConfirm: {
                        journal.commitPreview(jobId: ctx.jobId)
                        inspectedPreviewMeal = nil
                    },
                    onDiscard: {
                        journal.discardPreview(jobId: ctx.jobId)
                        inspectedPreviewMeal = nil
                    },
                    onFix: { target in
                        inspectedPreviewMeal = nil
                        pendingPreviewFix = MealCorrection(meal: target, previewID: ctx.jobId)
                    }
                )
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(32)
            }
        }
        .mealCorrectionSheet($previewFixTarget)
        .sheet(isPresented: Binding(
            get: { inspectedDebugRecordID != nil },
            set: { if !$0 { inspectedDebugRecordID = nil } }
        )) {
            if let id = inspectedDebugRecordID {
                ScanDebugSheet(recordID: id)
                    .environmentObject(journal)
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(32)
            }
        }
    }

    private var liquidGlassBottomDock: some View {
        MacroGlassContainer(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                // Bottom row: taller 3-Tab Liquid Glass pill + black/white Plus Scan Trigger (NEVER squeezed!)
                HStack(alignment: .center, spacing: 12) {
                    // Left: Taller 3-Tab Native Liquid Glass Pill closer to bottom
                    HStack(spacing: 2) {
                        ForEach(AppTab.allCases) { tab in
                            let isSelected = selectedTab == tab
                            Button {
                                if scanMenuExpanded {
                                    closeScanMenu()
                                }
                                if selectedTab != tab {
                                    Haptics.tick()
                                    withAnimation(motion.control) {
                                        selectedTab = tab
                                    }
                                }
                            } label: {
                                VStack(spacing: 3) {
                                    Image(systemName: tab.symbol)
                                        .font(.system(size: 19, weight: .semibold))
                                        .scaleEffect(isSelected && !reduceMotion ? 1.05 : 1)
                                        .animation(motion.release, value: isSelected)
                                    Text(tab.title)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                        .font(.system(size: 11, weight: isSelected ? .bold : .medium, design: .rounded))
                                }
                                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(colorScheme == .dark ? 0.65 : 0.45))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08))
                                            .matchedGeometryEffect(id: "ActiveTabCapsule", in: tabSelectionNS)
                                    }
                                }
                            }
                            .buttonStyle(ResponsivePress())
                            .accessibilityLabel(tab.title)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(4)
                    .frame(height: 66)
                    .macroGlass(in: Capsule(), tint: colorScheme == .dark ? .white.opacity(0.06) : nil)

                    // Give the primary action the strongest contrast in either appearance.
                    nativeGlassScanTrigger
                        .zoomSource("camera", in: presentationNS)
                }

                // Floating expanded Scan Action Orbs cleanly ABOVE the Plus button (zero tab-bar shift!)
                if scanMenuExpanded {
                    VStack(alignment: .trailing, spacing: 10) {
                        scanActionOrb(symbol: "square.and.pencil", title: "Type Food", id: "orb-type") {
                            collapseAndRun {
                                manualMealText = ""
                                showTypeMealSheet = true
                            }
                        }

                        scanActionOrb(symbol: "photo.on.rectangle", title: "Choose Photo", id: "orb-photo") {
                            collapseAndRun {
                                showPhotoPicker = true
                            }
                        }

                        scanActionOrb(symbol: "camera", title: "Take Photo", id: "orb-camera") {
                            collapseAndRun {
                                cameraPresented = true
                            }
                        }
                    }
                    .transition(motion.tray)
                    .padding(.bottom, 86)
                }
            }
        }
    }

    private var scanTriggerIcon: some View {
        Image(systemName: reduceMotion && scanMenuExpanded ? "xmark" : "plus")
            .font(.system(size: 24, weight: .bold))
            .foregroundStyle(MacroPalette.actionInk)
            .rotationEffect(.degrees(scanMenuExpanded && !reduceMotion ? 45 : 0))
            .scaleEffect(scanMenuExpanded && !reduceMotion ? 0.92 : 1)
            .animation(motion.control, value: scanMenuExpanded)
    }

    @ViewBuilder
    private var nativeGlassScanTrigger: some View {
        if #available(iOS 26.0, *) {
            Button {
                toggleScanMenu()
            } label: {
                scanTriggerIcon
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(MacroPalette.actionFill)
            .glassEffectID("orb-trigger", in: glassMorphNS)
            .accessibilityLabel(scanMenuExpanded ? Text("Close scan actions") : Text("Add meal"))
        } else {
            Button {
                toggleScanMenu()
            } label: {
                scanTriggerIcon
                    .frame(width: 66, height: 66)
                    .background(Circle().fill(MacroPalette.actionFill))
            }
            .buttonStyle(ResponsivePress(scale: 0.94))
            .accessibilityLabel(scanMenuExpanded ? Text("Close scan actions") : Text("Add meal"))
        }
    }

    @ViewBuilder
    private func scanActionOrb(
        symbol: String,
        title: LocalizedStringKey,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        let shouldShowLabel = showFirstViewLabels && scanOrbOpens <= 3

        if #available(iOS 26.0, *) {
            Button {
                Haptics.selection()
                action()
            } label: {
                if shouldShowLabel {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: symbol)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 24)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 48, height: 48)
                }
            }
            .buttonStyle(.glass)
            .buttonBorderShape(shouldShowLabel ? .capsule : .circle)
            .glassEffectID(id, in: glassMorphNS)
            .accessibilityLabel(title)
        } else {
            Button {
                Haptics.selection()
                action()
            } label: {
                HStack(spacing: 8) {
                    if shouldShowLabel {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold, design: .rounded))
                    }
                    Image(systemName: symbol)
                        .font(.system(size: 19, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, shouldShowLabel ? 14 : 0)
                .frame(width: shouldShowLabel ? nil : 54, height: 54)
                .macroGlass(in: Capsule(), interactive: true)
            }
            .buttonStyle(ResponsivePress(scale: 0.94))
            .accessibilityLabel(title)
        }
    }

    private func toggleScanMenu() {
        let willOpen = !scanMenuExpanded
        Haptics.play(willOpen ? .unfold : .settle)
        if willOpen {
            homeDay = journal.todayKey
            scanOrbOpens += 1
            showFirstViewLabels = scanOrbOpens <= 3
        }
        withAnimation(motion.handoff) {
            scanMenuExpanded = willOpen
        }
    }

    private func closeScanMenu() {
        withAnimation(motion.exit) {
            scanMenuExpanded = false
        }
    }

    private func collapseAndRun(_ action: @escaping () -> Void) {
        guard scanMenuExpanded else { return }
        closeScanMenu()
        action()
    }

    // MARK: - Scan Submissions

    private func handlePickedPhoto(_ item: PhotosPickerItem) {
        selectedPhotoItem = nil
        let generation = journal.resetGeneration
        loadingPhotos += 1
        let captureRaw = subscription.scanDebugEnabled
        Task {
            defer { loadingPhotos -= 1 }
            let data = try? await item.loadTransferable(type: Data.self)
            if let data, let photo = await MacroScanAPI.decodeMealPhoto(data, captureDebugRaw: captureRaw) {
                guard generation == journal.resetGeneration else { return }
                Haptics.impact(.light)
                selectedTab = .home
                if journal.circleToScanEnabled && journal.canCircle(subscription) {
                    circleImageWrapper = CircleImageWrapper(
                        photo: photo,
                        barcode: nil,
                        mode: journal.scanMode
                    )
                } else {
                    journal.enqueueMeal(
                        photo.input(mode: journal.scanMode, preview: journal.previewBeforeLogging),
                        subscription: subscription
                    )
                }
            } else {
                LocalMetrics.record(.galleryDecodeFailed)
                photoLoadFailed = true
            }
        }
    }

    private func submitManualMeal(_ raw: String, reference: MealReference?, ignoreHistory: Bool) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Haptics.play(.settle)
        pendingScan = ScanInput(
            description: trimmed, mode: journal.scanMode, preview: journal.previewBeforeLogging,
            reference: reference, ignoreHistory: ignoreHistory
        )
        showTypeMealSheet = false
        selectedTab = .home
    }

    // Wait until the presenting view is free to show the cropper or paywall.
    private func submitPendingScan() {
        if let wrapper = pendingCircle {
            pendingCircle = nil
            circleImageWrapper = wrapper
        } else if let input = pendingScan {
            pendingScan = nil
            journal.enqueueMeal(input, subscription: subscription)
        }
    }

    // MARK: - Deep Links & Launch Arguments (--route ...)

    private func handleLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        for idx in args.indices {
            let arg = args[idx]
            if arg == "--route", idx + 1 < args.count {
                applyRoute(args[idx + 1])
                return
            }
            if arg.hasPrefix("--route=") {
                let value = String(arg.dropFirst("--route=".count))
                applyRoute(value)
                return
            }
        }
    }

    private func handleIncomingURL(_ url: URL) {
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let queryRoute = components.queryItems?.first(where: { $0.name.lowercased() == "route" })?.value,
           !queryRoute.isEmpty {
            applyRoute(queryRoute)
            return
        }

        let host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        if !host.isEmpty {
            applyRoute(host)
            return
        }

        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !path.isEmpty {
            applyRoute(path)
        }
    }

    private func applyRoute(_ rawRoute: String) {
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch route {
        case "home":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .home
        case "scanmenu":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                showFirstViewLabels = true
                withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                    scanMenuExpanded = true
                }
            }
        case "typemeal":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                showTypeMealSheet = true
            }
        case "insights", "analytics":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            insightsSection = .analytics
            selectedTab = .insights
        case "history":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            insightsSection = .history
            selectedTab = .insights
        case "profile", "account":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            openSettingsOnProfile = false
            selectedTab = .profile
        case "settings":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .profile
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                openSettingsOnProfile = true
            }
        case "paywall":
            guard !subscription.isUnlimited else { return }
            forcedWelcome = false
            bypassOnboardingForRoute = true
            DispatchQueue.main.async {
                subscription.presentPaywall(placement: "deeplink")
            }
        case "camera":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .home
            DispatchQueue.main.async {
                cameraPresented = true
            }
        case "welcome", "onboarding":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .welcome
            forcedWelcome = true
        #if DEBUG
        case "accuracy":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .accuracy
            forcedWelcome = true
        case "labels":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .labels
            forcedWelcome = true
        case "privacy":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .privacy
            forcedWelcome = true
        case "age":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .age
            forcedWelcome = true
        case "body":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .body
            forcedWelcome = true
        case "activity":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .activity
            forcedWelcome = true
        case "pace":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .pace
            forcedWelcome = true
        case "loading":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .loading
            forcedWelcome = true
        case "blueprint":
            bypassOnboardingForRoute = false
            forcedOnboardingStep = .blueprint
            forcedWelcome = true
        case "preview":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .home
            journal.injectDebugPreviewJob()
        case "detail":
            forcedWelcome = false
            bypassOnboardingForRoute = true
            selectedTab = .home
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                debugDetailMeal = journal.latestTodayMeal ?? journal.entries.first
            }
        #endif
        default:
            break
        }
    }
}
