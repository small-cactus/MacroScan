# Only operate on the throwaway copy created by run.sh.
abort unless File.realpath(Dir.pwd) == File.realpath(ENV.fetch('TEST_WORKSPACE'))
require 'xcodeproj'
p=Xcodeproj::Project.open('MacroScan.xcodeproj')
app=p.targets.find{|t| t.name=='MacroScan'}
app.build_configurations.each{|c| c.build_settings['PRODUCT_BUNDLE_IDENTIFIER']=ENV.fetch('TEST_APP_ID')}
t=p.new_target(:unit_test_bundle,'Checks',:ios,'16.4')
t.add_dependency(app)
t.build_configurations.each do |c|
 c.build_settings.merge!({'PRODUCT_BUNDLE_IDENTIFIER'=>ENV.fetch('TEST_APP_ID') + '.tests' ,'SWIFT_VERSION'=>'5.0','GENERATE_INFOPLIST_FILE'=>'YES','TEST_HOST'=>'$(BUILT_PRODUCTS_DIR)/MacroScan.app/MacroScan','BUNDLE_LOADER'=>'$(TEST_HOST)','CODE_SIGN_STYLE'=>'Automatic','TARGETED_DEVICE_FAMILY'=>'1','SUPPORTED_PLATFORMS'=>'iphonesimulator','LD_RUNPATH_SEARCH_PATHS'=>'$(inherited) @executable_path/Frameworks @loader_path/Frameworks'})
end
t.add_file_references(%w[Checks.swift ScanChecks.swift DepthFixture.swift].map { |name| p.main_group.new_file(name) })
f=p.main_group.new_file("MacroScan/MacroScan.storekit")
t.resources_build_phase.add_file_reference(f)
%w[metric-disparity.jpg relative-disparity.jpg].each do |name|
  t.resources_build_phase.add_file_reference(p.main_group.new_file(name))
end
app.resources_build_phase.add_file_reference(f)
# Only the throwaway host and tests compile the internal-only switch.
[app, t].each do |target|
  target.build_configurations.each do |c|
    c.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS']='$(inherited) DEBUG MACROSCAN_BETA_ACCESS'
  end
end
p.save
s='MacroScan.xcodeproj/xcshareddata/xcschemes/MacroScan.xcscheme'
File.write(s,File.read(s).sub('<Testables>',%Q{<Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="#{t.uuid}" BuildableName="Checks.xctest" BlueprintName="Checks" ReferencedContainer="container:MacroScan.xcodeproj"/></TestableReference>}))
File.write(s, File.read(s).sub('</TestAction>',%Q{<StoreKitConfigurationFileReference identifier="../../MacroScan/MacroScan.storekit"/></TestAction>}))

ui=p.new_target(:ui_test_bundle,'Journeys',:ios,'16.4')
ui.add_dependency(app)
ui.build_configurations.each do |c|
 c.build_settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS']='ISOLATED_PHOTOS' if ENV['ISOLATED_PHOTOS']=='1'
 c.build_settings.merge!({'PRODUCT_BUNDLE_IDENTIFIER'=>ENV.fetch('TEST_APP_ID') + '.journeys', 'SWIFT_VERSION'=>'5.0','GENERATE_INFOPLIST_FILE'=>'YES','TEST_TARGET_NAME'=>'MacroScan','CODE_SIGN_STYLE'=>'Automatic','TARGETED_DEVICE_FAMILY'=>'1','SUPPORTED_PLATFORMS'=>'iphonesimulator','LD_RUNPATH_SEARCH_PATHS'=>'$(inherited) @executable_path/Frameworks @loader_path/Frameworks'})
end
ui.add_file_references([p.main_group.new_file("Journeys.swift")])
p.save
# The hosted StoreKit session must configure the disposable app before UI launches.
File.write(s,File.read(s).sub('</Testables>',%Q{<TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="#{ui.uuid}" BuildableName="Journeys.xctest" BlueprintName="Journeys" ReferencedContainer="container:MacroScan.xcodeproj"/></TestableReference></Testables>}))

# Only the throwaway simulator host can feed a known frame to the shutter.
# Preserve the normal black simulator state for the unavailable camera check.
camera='MacroScan/Views/CameraView.swift'
source=File.read(camera)
def inject(source, anchor, replacement)
  abort "Capture seam missing: #{anchor}" unless source.include?(anchor)
  source.sub!(anchor, replacement)
end
inject(source, 'authState = .unavailable', <<~'SWIFT')
    switch ProcessInfo.processInfo.environment["CHECK_CAMERA"] {
    case "depth-preview":
        authState = .authorized
        realityRenderer?.sceneAvailable.send(true)
        realityRenderer?.previewActivity.send(.measuring)
    case "local-preview":
        authState = .authorized
        realityRenderer?.previewActivity.send(.analyzing)
    case "barcode", "frame", "error": authState = .authorized
    case "denied": authState = .denied
    default: authState = .unavailable
    }
SWIFT
inject(source, 'let requestedFlash = flashSetting.avFlashMode', <<~'SWIFT')
    if let fixture = ProcessInfo.processInfo.environment["CHECK_CAMERA"] {
        let data: Data?
        let sample: CameraSample?
        if fixture == "frame" && ProcessInfo.processInfo.environment["CHECK_DEPTH_FIXTURE"] == "yes" {
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480))
            let img = renderer.image { ctx in
                UIImage(named: "WelcomeBowl")?.draw(in: CGRect(x: 0, y: 0, width: 640, height: 480))
            }
            data = img.jpegData(compressionQuality: 0.9)
            var dist = [Float](repeating: 410, count: 80 * 60)
            for y in 0..<60 {
                for x in 0..<80 {
                    let dx = Float(x) - 39.5, dy = Float(y) - 29.5
                    let r = hypot(dx, dy)
                    let mound = max(0, 1 - (r / 20) * (r / 20)) * 55
                    dist[y * 80 + x] = 410 - mound
                }
            }
            let meter = PortionMeter(distances: dist, horizontalSpan: 1.28, verticalSpan: 0.96)
            let meta: [String: Any] = [
                kCGImagePropertyOrientation as String: 1,
                kCGImagePropertyExifDictionary as String: [
                    kCGImagePropertyExifFocalLength as String: 6.86,
                    kCGImagePropertyExifFocalLenIn35mmFilm as String: 24,
                    kCGImagePropertyExifFNumber as String: 1.78,
                    kCGImagePropertyExifExposureTime as String: 0.0167,
                    kCGImagePropertyExifISOSpeedRatings as String: [125],
                    kCGImagePropertyExifFlash as String: 0
                ]
            ]
            sample = CameraSample(metadata: meta, depth: meter, captureOrigin: .lidarCamera,
                                  depthDiagnosticNote: "LiDAR 1× absolute depth captured (80×60)")
        } else {
            data = UIImage(named: "WelcomeBowl")?.jpegData(compressionQuality: 0.94)
            sample = nil
        }
        sessionQueue.async {
            self.pendingPhoto = (42, completion)
            self.finishPhoto(id: 42, data: fixture == "frame" || fixture == "barcode" ? data : nil, measurement: fixture == "frame" ? sample : nil)
            self.finishPhoto(id: 42, data: nil)
        }
        return
    }
    let requestedFlash = flashSetting.avFlashMode
SWIFT
inject(source, 'controller.acceptsLiveBarcodes = ready', <<~'SWIFT')
    controller.acceptsLiveBarcodes = ready
    if ready, ProcessInfo.processInfo.environment["CHECK_CAMERA"] == "barcode" {
        controller.receiveBarcodes(["4006381333931", "96385074"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) {
            controller.receiveBarcodes(["4006381333931"])
            controller.receiveBarcodes(["4006381333931"])
        }
    }
SWIFT
File.write(camera, source)

api='MacroScan/Services/MacroScanAPI.swift'
source=File.read(api)
inject(source, 'func readUsage(requiresApple: Bool) async -> UsageCounts? {', <<~'SWIFT')
    func readUsage(requiresApple: Bool) async -> UsageCounts? {
        if ProcessInfo.processInfo.environment["CHECK_OFFER"] == "last-scan" {
            return UsageCounts(day: AppDateKey.utcDayString(), scans: 3)
        }
SWIFT
File.write(api, source)

rootView='MacroScan/Views/MacroScanApp.swift'
source=File.read(rootView)
inject(source, 'journal.usePaidScanModes(productID != nil || subscription.betaScanProof != nil)', 'journal.usePaidScanModes(productID != nil || subscription.betaScanProof != nil || ProcessInfo.processInfo.environment["CHECK_PAID_EDITOR"] == "yes")')
# Force a normal cache eviction while the actual history row stays mounted.
inject(source, '            if phase == .active {', <<~'SWIFT')
            if phase == .background { journal.dropTestThumbs() }
            if phase == .active {
SWIFT
File.write(rootView,source)

journal='MacroScan/Services/JournalStore.swift'
source=File.read(journal)
inject(source, '    func thumbnail(for id: String)', <<~'SWIFT'.chomp)
    func dropTestThumbs() {
        thumbnails.removeAllObjects()
        objectWillChange.send()
    }
    func thumbnail(for id: String)
SWIFT
inject(source, '        loadState()', <<~'SWIFT')
        loadState()
        if ProcessInfo.processInfo.environment["CHECK_PAID_EDITOR"] == "yes" { usePaidScanModes(true) }
        if ProcessInfo.processInfo.environment["CHECK_GOALS"] == "yes" {
            // Each UI journey seeds its own journal. A previous test's meals can
            // otherwise trigger a review or offer over an unrelated detail view.
            try? FileManager.default.removeItem(at: pendingURL)
            entries = []
            let firstRun = ProcessInfo.processInfo.environment["CHECK_FIRST_MEAL"] == "yes"
            if firstRun { hasEverScanned = false }
            defaults.set(firstRun ? 0 : 1, forKey: "ms_scan_orb_opens")
            defaults.removeObject(forKey: "ms_quota")
            defaults.removeObject(forKey: "ms_home_preparation")
            if ProcessInfo.processInfo.environment["CHECK_QUESTIONS"] == "yes" {
                jobs = ["Which dish did you mean?", "What was in your bowl?"].enumerated().map { i, question in
                    let photo = i == 1 ? UIImage(named: "WelcomeBowl") : nil
                    return ScanJob(id: UUID().uuidString, label: "Meal photo", thumbnail: photo,
                                   status: .failed(message: question, code: "clarify"), mode: .fast,
                                   followUp: ScanInput(image: photo, description: i == 0 ? "My meal" : nil))
                }
            }
            if ProcessInfo.processInfo.environment["CHECK_MEAL_HISTORY"] == "yes" {
                // A second helping becomes the second logged meal. Keep StoreKit's
                // review sheet from covering the two rows this journey verifies.
                ReviewTiming.markRequested()
                remember(CookingHabit.signals(in: "I never cook with oil"))
                entries = [MealEntry(scanId: "meal", date: MealEntry.isoString(), productName: "Salmon bowl",
                  nutrients: FoodNutrients(name: "Salmon bowl", calories: .init(amount: 546),
                    proteins: .init(amount: 36), carbohydrates: .init(amount: 59), fats: .init(amount: 19),
                    ingredients: [.init(name: "Salmon", grams: 135), .init(name: "White rice", grams: 160),
                                  .init(name: "Avocado", grams: 45)]))]
            }
            defaults.set(true, forKey: "ms_first_meal_logged")
        }
        // Seed only account state. The actual settings, onboarding and scan-limit
        // flows must present their own paywalls in the UI tests.
        if let offer = ProcessInfo.processInfo.environment["CHECK_OFFER"] {
            profile = nil
            if offer == "typed" { defaults.removeObject(forKey: "ms_first_meal_logged") }
            if offer == "first-meal" {
                defaults.removeObject(forKey: "ms_first_meal_logged")
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1))
                    self.commitEntry(MealEntry(scanId: "first", date: MealEntry.isoString(), productName: "Salmon bowl",
                        nutrients: FoodNutrients(calories: NutrientAmount(amount: 640)), typedEntry: false), replacesId: nil)
                }
            }
            if offer == "last-scan" {
                let day = AppDateKey.utcDayString()
                usage = UsageCounts(day: day, scans: Self.dailyScanLimit(isPlus: false))
            }
        }
        if ProcessInfo.processInfo.environment["CHECK_GOALS"] == "yes" {
            goals = .default
            if ProcessInfo.processInfo.environment["CHECK_PRIOR"] == "yes" {
                // A second meal can present the system rating sheet over the saved row.
                ReviewTiming.markRequested()
                entries = [MealEntry(scanId: "prior", date: MealEntry.isoString(), productName: "Breakfast",
                                     nutrients: FoodNutrients(calories: NutrientAmount(amount: 680)))]
            }
        }
SWIFT
File.write(journal, source)

# Only the isolated camera journey needs the actual paid editor.
plans='MacroScan/Services/SubscriptionManager.swift'
source=File.read(plans)
inject(source, '        guard let id = activeProductID else { return false }', <<~'SWIFT')
        if ProcessInfo.processInfo.environment["CHECK_PAID_EDITOR"] == "yes" { return true }
        guard let id = activeProductID else { return false }
SWIFT
inject(source, '        var result = try? await AppTransaction.shared', <<~'SWIFT')
        if ProcessInfo.processInfo.environment["CHECK_INTERNAL_DOWNLOAD"] == "yes" {
            isTestFlight = true
            scanDebugMode = UserDefaults.standard.bool(forKey: Self.scanDebugKey)
            testFlightDownload = "fixture-only"
            testFlightUnlimited = UserDefaults.standard.bool(forKey: Self.betaKey)
            return
        }
        var result = try? await AppTransaction.shared
SWIFT
File.write(plans, source)
