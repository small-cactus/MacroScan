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

// Defer large branches until SwiftUI evaluates that layer. Building the shell,
// tab switch and meal preview inline exhausts the iPhone main-thread stack
// on a returning user's first render, even when the preview is hidden.
private struct JournalLayer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

extension View {
    // NavigationStack can consume an outer inset. Its scrolling pages reserve
    // the dock locally so the last control can scroll clear on every push.
    func reservingJournalDock(_ enabled: Bool = true) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if enabled {
                Color.clear.frame(height: 76).allowsHitTesting(false)
            }
        }
    }
}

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

    @ScaledMetric(relativeTo: .body) private var scanMenuWidth = 246.0
    @State private var scanMenuExpanded = false
    // Existing installations already recorded the first opening. A full reset clears this key.
    @AppStorage("ms_scan_orb_opens") private var scanMenuOpens = 0
    @State private var guide: FirstMealStep?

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
                    // Reserve first launch for the guide. Never queue an offer
                    // that can arrive while the user is learning to scan.
                    onboardingOfferPending = firstSetup && !needsFirstMealGuide
                    forcedWelcome = false
                    forcedOnboardingStep = .welcome
                })
                .id(forcedOnboardingStep)
                .transition(.identity)
                .zIndex(1)
            } else {
                JournalLayer { mainAppShell }
                    .transition(.identity)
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
                    set: { journal.chooseMode($0, subscription: subscription, typed: true) }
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
                guideFirstPhoto: guide == .capture,
                onCapture: { photo, barcode, mode, useCircle in
                    homeDay = journal.todayKey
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
        .task(id: subscription.initialStoreCheckComplete) {
            if subscription.initialStoreCheckComplete && scenePhase == .active {
                journal.resumePendingMeals(subscription: subscription)
            }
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
            if phase == .background { journal.enteredBackground() }
            if phase == .active {
                if journal.activePreviewJob != nil || !journal.pendingJobs.isEmpty {
                    dismissedFloatingPreviewJobId = nil
                    homeDay = journal.todayKey
                    if canPresentScanResponse { selectedTab = .home }
                }
                if subscription.initialStoreCheckComplete { journal.resumePendingMeals(subscription: subscription) }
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
        .task(id: journal.scanIntroduction == nil ? journal.firstMealOfferID : nil) {
            guard journal.scanIntroduction == nil, let id = journal.firstMealOfferID else { return }
            do { try await Task.sleep(for: .milliseconds(950)) } catch { return }
            guard journal.firstMealOfferID == id else { return }
            journal.firstMealOfferID = nil
            guard isIdle, !onboardingOfferPending, selectedTab == .home,
                  homeDay == journal.todayKey, let meal = journal.entries.first, meal.scanId == id,
                  let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                    .first(where: { $0.activationState == .foregroundActive }),
                  let root = scene.keyWindow?.rootViewController, root.presentedViewController == nil else { return }
            subscription.presentPaywall(placement: "first-meal", image: journal.thumbnail(for: id) ?? meal.decodedImage(), typed: meal.isTyped)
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
            if tab != .home {
                arrivingFromSetup = false
                guide = nil
                journal.scanIntroduction = nil
            }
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
        // Keep a different meal’s preview out of the way while answering a question.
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
        journal.firstMealOfferID == nil && journal.scanIntroduction == nil && !onboardingOfferPending &&
        !journal.exhausted(isUnlimited: subscription.isUnlimited, isPlus: subscription.isPlus) &&
        ReviewTiming.eligibleForPostScan(journal.entries)
    }

    private var needsFirstMealGuide: Bool {
        scanMenuOpens == 0 && !journal.hasEverScanned && journal.entries.isEmpty && journal.analysisEnabled
    }

    private var canIntroduceMeal: Bool {
        needsFirstMealGuide && homeDay == journal.todayKey && selectedTab == .home &&
        isIdle && !onboardingOfferPending && !offerCoverPresented
    }

    private func endGuide() {
        scanMenuOpens = max(1, scanMenuOpens)
        guide = nil
    }

    private var mainAppShell: some View {
        let review = visibleReview
        let reviewing = review != nil
        let paused = inspectedPreviewMeal != nil || inspectedDebugRecordID != nil || previewFixTarget != nil || pendingPreviewFix != nil ||
            journal.firstFailedJob != nil || subscription.alertMessage != nil
        let coachPlus = guide == .add && canIntroduceMeal
        let coachMenu = guide == .method && scanMenuExpanded
        let coachReview = review?.job.guided == true && !paused
        return ZStack(alignment: .bottom) {
            JournalLayer {
                switch selectedTab {
                case .home:
                    JournalLayer {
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
                    }
                case .insights:
                    JournalLayer { InsightsView(initialSection: $insightsSection) }
                case .profile:
                    JournalLayer { ProfileView(showSettingsSheet: $openSettingsOnProfile) }
                }
            }
            .accessibilityHidden(scanMenuExpanded || reviewing || coachPlus)
            .id(selectedTab)
            .transition(motion.replacement)
            .animation(motion.tab, value: selectedTab)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .reservingJournalDock(selectedTab != .profile)
            .blur(radius: coachPlus || coachMenu || coachReview ? 2.8 : 0)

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

            if coachPlus || scanMenuExpanded {
                Color.black.opacity(coachPlus || coachMenu ? 0.69 : (colorScheme == .dark ? 0.38 : 0.14))
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        if scanMenuExpanded { closeScanMenu() }
                        else { withAnimation(motion.exit) { endGuide() } }
                    }
                    .accessibilityHidden(true)
            }

            liquidGlassBottomDock(coaching: coachPlus || coachMenu)
                .padding(.horizontal, 16)
                .padding(.bottom, 9)
                .opacity(reviewing ? 0 : 1)
                .offset(y: reviewing && !reduceMotion ? 18 : 0)
                .allowsHitTesting(!reviewing)
                .accessibilityHidden(reviewing)
                .setupEntrance(6, enabled: arrivingFromSetup)

            if coachPlus || coachMenu {
                Button {
                    withAnimation(motion.exit) { endGuide() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.headline.bold())
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color(white: 0.29), in: Circle())
                }
                .buttonStyle(ResponsivePress())
                .accessibilityLabel("Close")
                .accessibilityIdentifier("guide.close")
                .padding(.top, 8).padding(.horizontal, 18)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            // Leave the dock available until the scan is ready for review.
            if let active = review {
                Color.black.opacity(coachReview ? 0.70 : (colorScheme == .dark ? 0.20 : 0.14))
                    .zIndex(2)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture {
                        withAnimation(motion.handoff) {
                            dismissedFloatingPreviewJobId = active.job.id
                        }
                    }

                JournalLayer {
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
                        impact: journal.impact(of: active.meal, preview: true),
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
                }
                .environmentObject(journal)
                .id(active.job.id)
                .mealGuideTarget(.review)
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
        // Draw outside GlassEffectContainer so the glass doesn't composite over the dimmer.
        .overlayPreferenceValue(GuideTabs.self) { anchor in
            if let anchor, coachPlus || coachMenu {
                GeometryReader { proxy in
                    let tabs = proxy[anchor]
                    Capsule().path(in: tabs.insetBy(dx: -0.5, dy: -0.5))
                        .fill(.black.opacity(0.69))
                }
                .environment(\.layoutDirection, .leftToRight)
                .allowsHitTesting(false)
            }
        }
        .overlayPreferenceValue(MealGuideTargets.self) { targets in
            let step: FirstMealStep? = coachPlus ? .add : coachMenu ? .method : coachReview ? .review : nil
            if let step, let anchor = targets[step] {
                GeometryReader { proxy in
                    FirstMealAnnotation(step: step, target: proxy[anchor], size: proxy.size,
                                        review: coachReview ? review?.job : nil)
                        .id(review?.job.edited == true ? "edited" : String(describing: step))
                        .transition(.identity)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else if let notice = journal.scanIntroduction, isIdle, selectedTab == .home,
                      let anchor = targets[.allowance] {
                GeometryReader { proxy in
                    ScanAllowanceNote(notice: notice, target: proxy[anchor], size: proxy.size) {
                        journal.scanIntroduction = nil
                    }
                }
                .transition(.identity)
            }
        }
        .onChange(of: journal.scanIntroduction) { notice in
            if notice != nil && (subscription.isUnlimited || subscription.isPlus) {
                journal.scanIntroduction = nil
            }
        }
        .task(id: canIntroduceMeal) {
            guard canIntroduceMeal, guide == nil else { return }
            do { try await Task.sleep(for: .milliseconds(320)) } catch { return }
            guard canIntroduceMeal else { return }
            withAnimation(motion.fade) { guide = .add }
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

    private func liquidGlassBottomDock(coaching: Bool) -> some View {
        ZStack(alignment: .bottomTrailing) {
            // Keep the menu out of the dock's glass group. Otherwise iOS morphs
            // its camera row into the tabs during dismissal, even with Reduce Motion.
            MacroGlassContainer(spacing: 12) {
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
                    .anchorPreference(key: GuideTabs.self, value: .bounds) { $0 }
                    .accessibilityHidden(coaching)

                    // Give the primary action the strongest contrast in either appearance.
                    nativeGlassScanTrigger
                        .zoomSource("camera", in: presentationNS)
                        .mealGuideTarget(.add)
                        .accessibilityHint(guide == .add ? Text("Log your first meal") : Text(""))
                }
            }

            if scanMenuExpanded {
                VStack(spacing: 2) {
                    scanAction("Type Food", symbol: "square.and.pencil") {
                        manualMealText = ""
                        showTypeMealSheet = true
                    }
                    Divider().padding(.leading, 50).padding(.trailing, 12)
                    scanAction("Choose Photo", symbol: "photo.on.rectangle") {
                        showPhotoPicker = true
                    }
                    scanAction("Take Photo", symbol: "camera.fill", primary: true) {
                        cameraPresented = true
                    }
                    .padding(.top, 4)
                }
                .padding(8)
                .frame(maxWidth: max(230, scanMenuWidth))
                .macroGlass(in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                .transition(reduceMotion ? .opacity :
                    .scale(scale: 0.94, anchor: .bottomTrailing).combined(with: motion.blurFade))
                .mealGuideTarget(.method)
                .padding(.bottom, 86)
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

    private func scanAction(
        _ title: LocalizedStringKey, symbol: String, primary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            Haptics.selection()
            collapseAndRun(action)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 24)
                Text(title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.system(.body, design: .rounded, weight: primary ? .bold : .medium))
            .foregroundStyle(primary ? MacroPalette.actionInk : Color.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(minHeight: primary ? 54 : 48)
            .background(primary ? MacroPalette.actionFill : Color.clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(ResponsivePress())
        .accessibilityLabel(title)
    }

    private func toggleScanMenu() {
        let willOpen = !scanMenuExpanded
        Haptics.play(willOpen ? .unfold : .settle)
        withAnimation(motion.handoff) {
            if willOpen {
                guide = canIntroduceMeal ? .method : nil
                journal.scanIntroduction = nil
                homeDay = journal.todayKey
            } else {
                guide = nil
            }
            scanMenuExpanded = willOpen
        }
    }

    private func closeScanMenu() {
        withAnimation(motion.exit) {
            scanMenuExpanded = false
            if guide == .method { guide = nil }
        }
    }

    private func collapseAndRun(_ action: @escaping () -> Void) {
        guard scanMenuExpanded else { return }
        if guide == .method { guide = .capture }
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
                    submitMeal(photo.input(mode: journal.scanMode, preview: journal.previewBeforeLogging))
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
            submitMeal(input)
        }
    }

    // Only annotate the result created by this walkthrough, even when scans finish out of order.
    private func submitMeal(_ input: ScanInput) {
        guard (guide == .capture || needsFirstMealGuide), !journal.jobs.contains(where: { $0.guided }) else {
            journal.enqueueMeal(input, subscription: subscription)
            return
        }
        guide = nil
        journal.enqueueMeal(input, subscription: subscription, guided: true)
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

// MARK: - First meal

enum FirstMealStep {
    case add, method, capture, review, allowance

    var caption: String {
        switch self {
        case .add: return String(localized: "Start here")
        case .method: return String(localized: "Photo or text?")
        case .capture: return String(localized: "Get it all in the shot")
        case .review: return String(localized: "Look right?")
        case .allowance: return String(localized: "This one’s on us!")
        }
    }
}

private struct GuideTabs: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct MealGuideTargets: PreferenceKey {
    static let defaultValue: [FirstMealStep: Anchor<CGRect>] = [:]
    static func reduce(value: inout [FirstMealStep: Anchor<CGRect>], nextValue: () -> [FirstMealStep: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, newest in newest }
    }
}

extension View {
    func mealGuideTarget(_ step: FirstMealStep) -> some View {
        anchorPreference(key: MealGuideTargets.self, value: .bounds) { [step: $0] }
    }
}

// Point to the live counter once the review closes. Keep this independent
// of editing and of whether the service granted the one-time credit.
private struct ScanAllowanceNote: View {
    let notice: ScanIntroduction
    let target: CGRect
    let size: CGSize
    let dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var phase
    @State private var lifting = false
    @State private var showingGift = false

    var body: some View {
        let lines = notice.explanation.components(separatedBy: "\n")
        let tip = CGPoint(x: target.midX, y: target.maxY + 12)
        let width = min(size.width * 0.32, max(50, abs(tip.x - size.width / 2) + 36))
        let left = tip.x < size.width / 2
        let caption = FirstMealStep.allowance.caption
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.71).ignoresSafeArea()
                .overlay {
                    Capsule().fill(.black)
                        .frame(width: target.width + 8, height: target.height + 8)
                        .position(x: target.midX, y: target.midY)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            IngredientStroke(ink: FirstMealArrow(loop: false), delay: 0.12, duration: 0.32)
                .frame(width: width, height: 88)
                .scaleEffect(x: left ? -1 : 1, y: -1)
                .position(x: tip.x + (left ? width : -width) / 2, y: tip.y + 44)
            Group {
                if showingGift {
                    GuideLettering(text: caption, size: 31, delay: 0.04)
                        .transition(.identity)
                } else {
                    VStack(spacing: 0) {
                        ForEach(lines.indices, id: \.self) { index in
                            GuideLettering(text: lines[index], size: 27,
                                           delay: 0.38 + 0.52 * Double(index), lifting: lifting)
                        }
                    }
                    .transition(.identity)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .lineLimit(1).minimumScaleFactor(0.5)
            .frame(width: size.width - 36)
            .rotationEffect(.degrees(left ? 4 : -4))
            .position(x: size.width / 2, y: tip.y + 150)
        }
        .environment(\.layoutDirection, .leftToRight)
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .onTapGesture(perform: dismiss)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(showingGift ? caption : notice.explanation))
        .accessibilityIdentifier("guide.allowance")
        .accessibilityAction { dismiss() }
        .task(id: phase) {
            guard phase == .active else { return }
            do {
                if !showingGift {
                    lifting = false
                    announce(notice.explanation)
                    try await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 5 : 3.5))
                    guard notice.gifted else { dismiss(); return }
                    if !reduced {
                        lifting = true
                        try await Task.sleep(for: .milliseconds(400))
                    }
                    showingGift = true
                    announce(caption)
                }
                try await Task.sleep(for: .seconds(UIAccessibility.isVoiceOverRunning ? 3 : 1.8))
                dismiss()
            } catch { return }
        }
    }

    private func announce(_ message: String) {
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: message)
        }
    }
}

private struct FirstMealAnnotation: View {
    let step: FirstMealStep
    let target: CGRect
    let size: CGSize
    var review: ScanJob? = nil
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let isPlus = step == .add
        let tipY = target.minY - (isPlus ? 17 : 12)
        let height = min(isPlus ? 144.0 : 104.0, max(0, tipY - 118))
        // Anchor rectangles use physical coordinates, while position measures from the leading edge.
        let targetX = direction == .rightToLeft ? size.width - target.midX : target.midX
        let tipX = step == .review ? size.width * 0.65 : targetX
        let startX = min(size.width * (isPlus ? 0.40 : 0.36), tipX - 42)
        let caption = review?.edited == true ? String(localized: "Updated!") : step.caption
        let lettering = GuideLettering(text: caption, size: isPlus ? 34 : 30, delay: isPlus ? 0.03 : 0.09)
        if height > 28 {
            ZStack(alignment: .topLeading) {
                if isPlus {
                    let diameter = min(target.width, target.height) + 12
                    Circle()
                        .stroke(.white.opacity(0.94), lineWidth: 2.4)
                        .frame(width: diameter, height: diameter)
                        .position(x: targetX, y: target.midY)
                }
                lettering
                    .transition(.identity)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.56)
                    .frame(width: size.width - 42)
                    .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                    .rotationEffect(.degrees(direction == .rightToLeft ? 4 : -4))
                    .position(x: size.width * 0.5, y: tipY - height - 32)
                IngredientStroke(ink: FirstMealArrow(loop: isPlus), delay: lettering.finish,
                                 duration: isPlus ? 0.34 : 0.28)
                    .frame(width: max(34, tipX - startX), height: height)
                    .scaleEffect(x: direction == .rightToLeft ? -1 : 1)
                    .position(x: (startX + tipX) / 2, y: tipY - height / 2)
            }
            .frame(width: size.width, height: size.height)
            .onAppear {
                if UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification: .announcement, argument: caption)
                }
            }
        }
    }
}

private struct FirstMealArrow: Shape {
    let loop: Bool

    func path(in rect: CGRect) -> Path {
        var line = Path()
        let w = rect.width, h = rect.height
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w * x, y: h * y) }
        line.move(to: .zero)
        if loop && h > 85 {
            line.addCurve(to: point(0.51, 0.36), control1: point(0.02, 0.46), control2: point(0.43, 0.64))
            line.addCurve(to: point(0.36, 0.38), control1: point(0.57, 0.13), control2: point(0.32, 0.17))
            line.addCurve(to: point(1, 1), control1: point(0.42, 0.74), control2: point(0.99, 0.4))
        } else {
            line.addCurve(to: point(1, 1), control1: point(0, 0.65), control2: point(1, 0.3))
        }
        line.move(to: CGPoint(x: w - 14, y: h - 15))
        line.addQuadCurve(to: CGPoint(x: w, y: h + 1), control: CGPoint(x: w - 5, y: h - 8))
        line.addQuadCurve(to: CGPoint(x: w + 10, y: h - 18), control: CGPoint(x: w + 4, y: h - 10))
        return line
    }
}
