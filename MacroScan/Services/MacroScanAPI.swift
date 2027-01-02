import Foundation
import ImageIO
import Network
import Security
import StoreKit
import UIKit
import zlib

/// Lightweight zero-overhead network quality observer for adaptive slow-network upload sizing.
final class ScanNetworkMonitor: @unchecked Sendable {
    static let shared = ScanNetworkMonitor()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var _isConstrainedOrCellular = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let slow = path.isConstrained || path.isExpensive
            self.lock.lock()
            self._isConstrainedOrCellular = slow
            self.lock.unlock()
        }
        monitor.start(queue: DispatchQueue(label: "com.smallcactus.MacroScan.netmon", qos: .utility))
    }

    var isConstrainedOrCellular: Bool {
        lock.lock()
        let v = _isConstrainedOrCellular
        lock.unlock()
        return v
    }
}

enum MacroScanAPIError: LocalizedError {
    case service(code: String?, message: String)
    case failedScan(code: String?, message: String, receipt: ScanValue)
    case canceled
    case timeout
    case invalidImage

    var code: String? {
        if case let .service(code, _) = self { return code }
        if case let .failedScan(code, _, _) = self { return code }
        return nil
    }

    var errorDescription: String? {
        switch self {
        case let .service(_, message), let .failedScan(_, message, _): return message
        case .canceled: return String(localized: "Canceled")
        case .timeout: return String(localized: "The scan timed out. Please try again.")
        case .invalidImage: return String(localized: "Could not read this photo. Please choose another.")
        }
    }
}

struct SessionResponse: Decodable {
    let token: String?
}

// The server sends a small, allowlisted calculation history. Preserve its
// nested numbers across newer server versions without decoding any HTTP headers.
indirect enum ScanValue: Codable, Sendable {
    case object([String: ScanValue]), list([ScanValue]), number(Double), string(String), flag(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let flag = try? c.decode(Bool.self) { self = .flag(flag) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let list = try? c.decode([ScanValue].self) { self = .list(list) }
        else { self = .object(try c.decode([String: ScanValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case let .object(v): try c.encode(v)
        case let .list(v): try c.encode(v)
        case let .number(v): try c.encode(v)
        case let .string(v): try c.encode(v)
        case let .flag(v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
}

struct ScanAPIResponse: Decodable {
    struct MenuPhoto: Decodable { let data: String; let source: String? }
    struct DepthModelDebug: Decodable, Equatable, Sendable {
        struct MeasuredRegion: Decodable, Equatable, Sendable {
            let regionPercent: [Int]
            let depthP10MedianP90MM: [Int]?
            let frameWidthHeightAtMedianMM: [Int]?
            let surfaceSpansMM: [Int]?
            let error: String?

            enum CodingKeys: String, CodingKey {
                case regionPercent, depthP10MedianP90MM, frameWidthHeightAtMedianMM, surfaceSpansMM, error
            }

            init(
                regionPercent: [Int],
                depthP10MedianP90MM: [Int]? = nil,
                frameWidthHeightAtMedianMM: [Int]? = nil,
                surfaceSpansMM: [Int]? = nil,
                error: String? = nil
            ) {
                self.regionPercent = regionPercent
                self.depthP10MedianP90MM = depthP10MedianP90MM
                self.frameWidthHeightAtMedianMM = frameWidthHeightAtMedianMM
                self.surfaceSpansMM = surfaceSpansMM
                self.error = error
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                regionPercent = Self.decodeRoundedInts(c, forKey: .regionPercent) ?? []
                depthP10MedianP90MM = Self.decodeRoundedInts(c, forKey: .depthP10MedianP90MM)
                frameWidthHeightAtMedianMM = Self.decodeRoundedInts(c, forKey: .frameWidthHeightAtMedianMM)
                surfaceSpansMM = Self.decodeRoundedInts(c, forKey: .surfaceSpansMM)
                error = try? c.decodeIfPresent(String.self, forKey: .error)
            }

            private static func decodeRoundedInts(_ c: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys) -> [Int]? {
                if let ints = try? c.decodeIfPresent([Int].self, forKey: key) { return ints }
                if let doubles = try? c.decodeIfPresent([Double].self, forKey: key) {
                    return doubles.map { $0.isFinite ? Int($0.rounded()) : 0 }
                }
                return nil
            }
        }
        struct VisualCheck: Decodable, Equatable, Sendable {
            let scene: String?
            let mainFood: String?
            let grams: Double?
            let calories: Double?
            let protein: Double?
            let carbs: Double?
            let fat: Double?
            let kcal: Int?
            let lower: Int?
            let likely: Int?
            let upper: Int?
            let uncertain: String?

            enum CodingKeys: String, CodingKey {
                case scene, mainFood, grams, calories, protein, carbs, fat, kcal, lower, likely, upper, uncertain
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                scene = try? c.decodeIfPresent(String.self, forKey: .scene)
                mainFood = try? c.decodeIfPresent(String.self, forKey: .mainFood)
                grams = try? c.decodeIfPresent(Double.self, forKey: .grams)
                calories = try? c.decodeIfPresent(Double.self, forKey: .calories)
                protein = try? c.decodeIfPresent(Double.self, forKey: .protein)
                carbs = try? c.decodeIfPresent(Double.self, forKey: .carbs)
                fat = try? c.decodeIfPresent(Double.self, forKey: .fat)
                kcal = (try? c.decodeIfPresent(Int.self, forKey: .kcal)) ?? (try? c.decodeIfPresent(Double.self, forKey: .kcal)).map { Int($0.rounded()) }
                lower = (try? c.decodeIfPresent(Int.self, forKey: .lower)) ?? (try? c.decodeIfPresent(Double.self, forKey: .lower)).map { Int($0.rounded()) }
                likely = (try? c.decodeIfPresent(Int.self, forKey: .likely)) ?? (try? c.decodeIfPresent(Double.self, forKey: .likely)).map { Int($0.rounded()) }
                upper = (try? c.decodeIfPresent(Int.self, forKey: .upper)) ?? (try? c.decodeIfPresent(Double.self, forKey: .upper)).map { Int($0.rounded()) }
                uncertain = try? c.decodeIfPresent(String.self, forKey: .uncertain)
            }
        }
        struct NeuralReconcile: Decodable, Equatable, Sendable {
            let vlmKcal: Int?
            let neuralKcal: Int?
            let neuralGrams: Int?
            let usdaVolKcal: Int?
            let targetKcal: Int?
            let bulkDensity: Double?
            let sigma: Double?
            let source: String?
            let documentedChain: Bool?

            enum CodingKeys: String, CodingKey {
                case vlmKcal, neuralKcal, neuralGrams, usdaVolKcal, targetKcal, bulkDensity, sigma, source, documentedChain
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                func roundedInt(_ key: CodingKeys) -> Int? {
                    if let i = try? c.decodeIfPresent(Int.self, forKey: key) { return i }
                    if let d = try? c.decodeIfPresent(Double.self, forKey: key), d.isFinite { return Int(d.rounded()) }
                    return nil
                }
                vlmKcal = roundedInt(.vlmKcal)
                neuralKcal = roundedInt(.neuralKcal)
                neuralGrams = roundedInt(.neuralGrams)
                usdaVolKcal = roundedInt(.usdaVolKcal)
                targetKcal = roundedInt(.targetKcal)
                bulkDensity = try? c.decodeIfPresent(Double.self, forKey: .bulkDensity)
                sigma = try? c.decodeIfPresent(Double.self, forKey: .sigma)
                source = try? c.decodeIfPresent(String.self, forKey: .source)
                documentedChain = try? c.decodeIfPresent(Bool.self, forKey: .documentedChain)
            }
        }
        let fovDegreesXY: [Int]?
        let relativeDepthUsed: Bool?
        let depthToolOffered: Bool?
        let measuredRegions: [MeasuredRegion]?
        let visualCheck: VisualCheck?
        let neuralReconcile: NeuralReconcile?
    }
    let tutorialGift: Bool
    let menuPhoto: MenuPhoto?
    let menuCrop: [Int]?
    let orderScreenshot: Bool?
    let food: FoodNutrients?
    let reused: Bool?
    let question: String?
    let model: String?
    let profile: String?
    let tools: [String]?
    let basis: String?
    let confidenceCheck: MealConfidenceCheck?
    let looksEaten: Bool?
    let depthDebug: DepthModelDebug?
    let scanReceipt: ScanValue?

    enum CodingKeys: String, CodingKey {
        case tutorialGift, menuPhoto, menuCrop, orderScreenshot, food, reused, question, model, profile, tools, basis, confidenceCheck, looksEaten, depthDebug, scanReceipt
    }

    // Auxiliary telemetry and display fields must never discard a valid meal estimate on decode mismatch.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tutorialGift = (try? c.decode(Bool.self, forKey: .tutorialGift)) == true
        food = try c.decodeIfPresent(FoodNutrients.self, forKey: .food)
        reused = try? c.decodeIfPresent(Bool.self, forKey: .reused)
        question = try? c.decodeIfPresent(String.self, forKey: .question)
        model = try? c.decodeIfPresent(String.self, forKey: .model)
        profile = try? c.decodeIfPresent(String.self, forKey: .profile)
        tools = try? c.decodeIfPresent([String].self, forKey: .tools)
        basis = try? c.decodeIfPresent(String.self, forKey: .basis)
        looksEaten = try? c.decodeIfPresent(Bool.self, forKey: .looksEaten)
        orderScreenshot = try? c.decodeIfPresent(Bool.self, forKey: .orderScreenshot)
        menuPhoto = try? c.decodeIfPresent(MenuPhoto.self, forKey: .menuPhoto)
        if let crop = try? c.decodeIfPresent([Int].self, forKey: .menuCrop) {
            menuCrop = crop
        } else if let cropD = try? c.decodeIfPresent([Double].self, forKey: .menuCrop) {
            menuCrop = cropD.map { $0.isFinite ? Int($0.rounded()) : 0 }
        } else {
            menuCrop = nil
        }
        confidenceCheck = try? c.decodeIfPresent(MealConfidenceCheck.self, forKey: .confidenceCheck)
        scanReceipt = try? c.decodeIfPresent(ScanValue.self, forKey: .scanReceipt)
        depthDebug = try? c.decodeIfPresent(DepthModelDebug.self, forKey: .depthDebug)
    }

    // Legacy servers omit this signal. Keep the review step when evidence is missing.
    var alreadyEaten: Bool { looksEaten ?? food?.looksEaten ?? false }
}

private struct ScanEvent<Result: Decodable>: Decodable {
    var stage: String?
    var title: String?
    var result: Result?
    var error: String?
    var scanReceipt: ScanValue?
}

enum ScanUpdate: Sendable {
    case stage(ScanStage)
    case title(String)
}

typealias ScanProgress = @MainActor @Sendable (ScanUpdate) -> Void

private struct ErrorBody: Decodable {
    let error: String?
    let scanReceipt: ScanValue?
}

private struct DeleteResponse: Decodable {
    let deleted: Bool?
}

actor MacroScanAPI {
    static let shared = MacroScanAPI()

    // TestFlight builds using the signed sandbox override share one scanner.
    // Standard archives stay on production even when the build number matches.
    nonisolated static func scanEndpoint(build: String?) -> URL {
        #if MACROSCAN_BETA_ACCESS
        if let build, let number = Int(build), String(number) == build, (29...62).contains(number) {
            return URL(string: "https://macroscan-service-tf29.antmannacho.workers.dev")!
        }
        #endif
        return URL(string: "https://macroscan-service.antmannacho.workers.dev")!
    }
    nonisolated static var currentEndpointHost: String {
        scanEndpoint(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).host ?? "macroscan-service"
    }
    private let endpoint = MacroScanAPI.scanEndpoint(build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    private let keychainAccount = "macroscan.session.v1"
    private let keychainService = "com.smallcactus.MacroScan"

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 250
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()

    private var lastPrewarmAt: Date = .distantPast

    /// Pre-warms TCP + TLS + HTTP/2-3 keep-alive to the edge worker while the user frames their meal,
    /// eliminating ~0.8–1.5 s of cold connection handshake on high-RTT / slow cellular links.
    func prewarmConnection() async {
        let now = Date()
        guard now.timeIntervalSince(lastPrewarmAt) >= 25 else { return }
        lastPrewarmAt = now
        var req = URLRequest(url: endpoint.appendingPathComponent("health"), timeoutInterval: 6)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        _ = try? await session.data(for: req)
    }

    nonisolated static func gzipCompress(_ input: Data) -> Data? {
        guard !input.isEmpty else { return nil }
        var stream = z_stream()
        guard deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { deflateEnd(&stream) }
        var out = Data(capacity: max(256, input.count / 2))
        let chunkSize = 16384
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var status: Int32 = Z_OK
        input.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)
            repeat {
                buffer.withUnsafeMutableBytes { outRaw in
                    stream.next_out = outRaw.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    status = deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { out.append(contentsOf: buffer[0..<produced]) }
            } while status == Z_OK
        }
        return status == Z_STREAM_END ? out : nil
    }

    // Do not reuse the authenticated scanner session, accept cookies or follow redirects.
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    func submitUsage(_ batch: UsageBatch) async -> Int {
        #if DEBUG || targetEnvironment(simulator)
        guard endpoint.host == "127.0.0.1" else { return 400 }
        #endif
        guard !Task.isCancelled, let data = try? JSONEncoder().encode(batch) else { return 0 }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        let transport = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { transport.invalidateAndCancel() }
        var request = URLRequest(url: endpoint.appendingPathComponent("metrics"), timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("UsageCounts/1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        do {
            let (_, response) = try await transport.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? 0
        } catch { return 0 }
    }

    // MARK: - Keychain Token

    func readToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func saveToken(_ token: String) {
        deleteToken()
        guard let data = token.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

    // MARK: - Session & Account

    private var sessionRequest: Task<String, Error>?

    private func startGuest() async throws -> String {
        var payload: [String: Any] = ["guest": true]
        // Never refresh interactively. A verified download survives reinstall without a login.
        if let receipt = try? await AppTransaction.shared, case .verified = receipt {
            payload["appTransaction"] = receipt.jwsRepresentation
        }
        let resp: SessionResponse = try await post(path: "/session", body: payload, token: nil, timeout: 15)
        guard let token = resp.token, !token.isEmpty else {
            throw MacroScanAPIError.service(code: nil, message: String(localized: "Unable to start a session."))
        }
        saveToken(token)
        return token
    }

    func ensureSession(requiresApple: Bool, rejected: String? = nil) async throws -> String {
        if let saved = readToken(), saved != rejected {
            return saved
        }
        if requiresApple {
            throw MacroScanAPIError.service(code: "sign_in", message: String(localized: "Your session expired. Open Profile → Settings → Help & Support for assistance."))
        }
        if let pending = sessionRequest { return try await pending.value }
        let pending = Task { try await startGuest() }
        sessionRequest = pending
        defer { sessionRequest = nil }
        return try await pending.value
    }

    func readUsage(requiresApple: Bool) async -> UsageCounts? {
        guard let token = try? await ensureSession(requiresApple: requiresApple) else { return nil }
        do {
            return try await post(path: "/usage", body: [:], token: token, timeout: 12)
        } catch let error as MacroScanAPIError where error.code == "sign_in" {
            guard let renewed = try? await ensureSession(requiresApple: requiresApple, rejected: token) else { return nil }
            return try? await post(path: "/usage", body: [:], token: renewed, timeout: 12)
        } catch { return nil }
    }

    func deleteRemoteAccount(requiresApple: Bool) async throws {
        let token = readToken()
        if token == nil && requiresApple {
            throw MacroScanAPIError.service(code: "sign_in", message: String(localized: "Your session expired. Open Profile → Settings → Help & Support for assistance."))
        }
        if let token {
            do {
                let res: DeleteResponse = try await post(path: "/delete", body: [:], token: token, timeout: 15)
                if res.deleted != true {
                    throw MacroScanAPIError.service(code: nil, message: String(localized: "Could not confirm account deletion."))
                }
            } catch let err as MacroScanAPIError {
                if err.code != "sign_in" || requiresApple { throw err }
            }
        }
        deleteToken()
    }

    // Optional text-only suggestions are independent of scan completion.
    func editQuestions(for meal: MealEntry, requiresApple: Bool, homeDefaults: [String] = []) async -> [MealEditSuggestion]? {
        struct Suggestions: Decodable { let suggestions: [MealEditSuggestion]? }
        let meal = meal.fullServing
        guard meal.calories > 0 else { return [] }
        guard !Task.isCancelled, let token = try? await ensureSession(requiresApple: requiresApple),
              !Task.isCancelled else { return [] }
        let body = editSummary(meal, homeDefaults: homeDefaults)
        // nil identifies a transient prefetch failure. An empty response is
        // a legitimate result and must not trigger a second model request.
        let result: Suggestions
        do {
            result = try await post(path: "/edit-suggestions", body: body, token: token, timeout: 7)
        } catch MacroScanAPIError.timeout, MacroScanAPIError.service(code: nil, message: _) {
            return nil
        } catch {
            return []
        }
        var remaining = meal.calories
        return (result.suggestions ?? []).prefix(2).filter { suggestion in
            let delta = suggestion.calorieDelta
            guard !suggestion.text.isEmpty, delta != 0, delta > -remaining,
                  delta <= max(300, meal.calories) else { return false }
            remaining += min(0, delta)
            return true
        }
    }

    private func editSummary(_ meal: MealEntry, homeDefaults: [String]) -> [String: Any] {
        let ingredients = (meal.nutrients.ingredients ?? []).prefix(8).map(\.presentation).filter { !$0.name.isEmpty }
        var body: [String: Any] = [
            "language": Bundle.main.preferredLocalizations.first ?? "en",
            "name": String(meal.displayTitle.prefix(80)),
            "assumption": String((meal.nutrients.details?.bestSummary ?? "").prefix(160)),
            "serving": String(MealCopy.clean(meal.nutrients.details?.servingSize).prefix(100)),
            "mealCalories": meal.calories,
            "ingredients": ingredients.map { String($0.name.prefix(72)) },
            "ingredientGrams": ingredients.map { $0.grams as Any }
        ]
        if !homeDefaults.isEmpty { body["homeDefaults"] = homeDefaults }
        if let clues = meal.nutrients.details?.editClues, !clues.isEmpty {
            body["editClues"] = Array(clues.prefix(2))
        }
        return body
    }

    func editPreview(meal: MealEntry, draft: CalorieDraft, image: String?, requiresApple: Bool,
                     homeDefaults: [String] = []) async -> Int? {
        struct Preview: Decodable { let calories: Int? }
        guard !Task.isCancelled, let token = try? await ensureSession(requiresApple: requiresApple),
              !Task.isCancelled else { return nil }
        let nutrients = ["protein": meal.protein, "carbs": meal.carbs, "fat": meal.fat,
                         "fiber": meal.fiber, "sodium": meal.sodium, "uncertainty": meal.uncertainty]
        var body: [String: Any] = [
            "prior": editSummary(meal, homeDefaults: homeDefaults), "nutrients": nutrients,
            "portion": draft.scale, "note": draft.note,
            "selection": meal.scanMetadata?.selection ?? "all",
            "suggestions": draft.suggestions.map { suggestion -> [String: Any] in
                ["text": suggestion.text, "calorieDelta": suggestion.calorieDelta,
                 "selected": draft.selected.contains(suggestion.text)]
            }
        ]
        if let component = draft.component {
            var request: [String: Any] = ["name": component.name, "grams": component.grams]
            if component.removing { request["remove"] = true }
            body["component"] = request
            // The density lookup doesn't need the original dish, photo or draft.
            var prior: [String: Any] = ["name": String(component.name.prefix(44)), "serving": "",
                "mealCalories": meal.calories, "ingredients": [String](),
                "language": Bundle.main.preferredLocalizations.first ?? "en"]
            if !homeDefaults.isEmpty { prior["homeDefaults"] = homeDefaults }
            body["prior"] = prior
            body["note"] = component.removing ? "remove" : "add"
            body["nutrients"] = [String: Int]()
            body["suggestions"] = [String]()
            body["selection"] = "all"
        } else if let image { body["image"] = image }
        if draft.component == nil, let batch = meal.nutrients.details?.batch, (2...40).contains(batch.count) {
            body["servings"] = batch.count
        }
        let response: Preview? = try? await post(path: "/edit-preview", body: body, token: token, timeout: 3)
        guard let calories = response?.calories, (1...30000).contains(calories) else { return nil }
        if draft.component?.removing == true && calories > Int((Double(meal.calories) * draft.scale).rounded()) {
            return nil
        }
        return calories
    }

    // MARK: - Scan Request

    /// Pure payload builder shared by `scanMeal` and TestFlight scan debug inspection.
    nonisolated static func buildScanPayload(
        base64Image: String?,
        tiles: [String]?,
        cameraEvidence: CameraSample.Evidence? = nil,
        recentScan: RecentScanContext? = nil,
        reference: MealReference? = nil,
        homeDefaults: [String] = [],
        description: String?,
        hint: String?,
        barcode: String?,
        selection: String,
        mode: ScanMode,
        transactionJWS: String?,
        betaProof: String? = nil
    ) -> [String: Any] {
        var body: [String: Any] = [
            "mode": mode.rawValue,
            "selection": selection
        ]
        // Respect per-app language overrides. The region is a formatting
        // preference, never a coordinate or an inferred place of capture.
        body["language"] = Bundle.main.preferredLocalizations.first ?? "en"
        if let region = Locale.current.region?.identifier, region.count == 2 {
            body["region"] = region
        }
        if let base64Image, !base64Image.isEmpty {
            body["image"] = base64Image
            body["includeEditClues"] = true
        }
        if let tiles, tiles.count == 4 { body["tiles"] = tiles }
        if let cameraEvidence, base64Image?.isEmpty == false,
           selection == "all", hint == nil, description == nil, barcode == nil,
           let data = try? JSONEncoder().encode(cameraEvidence),
           let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           fields["depth"] != nil || fields["layers"] != nil || fields["neuralPrior"] != nil || (fields["optics"] as? [String: Any])?.isEmpty == false {
            body["cameraEvidence"] = fields
        }
        if let recentScan, base64Image?.isEmpty == false,
           selection == "all", hint == nil, description == nil, barcode == nil, reference == nil,
           let data = try? JSONEncoder().encode(recentScan),
           let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body["recentScan"] = fields
        }
        if let description, !description.isEmpty { body["description"] = description }
        if let hint, !hint.isEmpty { body["hint"] = hint }
        if let barcode, !barcode.isEmpty { body["barcode"] = barcode }
        if let reference, reference.known != nil {
            // Reuse local values. Even on a paid plan the normal entitlement
            // check applies, without disclosing a previous meal or its weights.
            body = ["mode": mode.rawValue, "selection": "all", "useSavedPortion": true]
        } else {
            if let reference, let grams = reference.grams {
                body["description"] = reference.name
                body["componentGrams"] = grams
            } else if description != nil || hint != nil {
                body["canClarify"] = true
            }
            if !homeDefaults.isEmpty && barcode == nil { body["homeDefaults"] = homeDefaults }
        }
        if let transactionJWS, !transactionJWS.isEmpty { body["transaction"] = transactionJWS }

        #if MACROSCAN_BETA_ACCESS
        if let betaProof {
            body.removeValue(forKey: "transaction")
            body["testFlightAppTransaction"] = betaProof
        }
        #endif
        return body
    }

    func scanMeal(
        base64Image: String?,
        tiles: [String]?,
        cameraEvidence: CameraSample.Evidence? = nil,
        recentScan: RecentScanContext? = nil,
        reference: MealReference? = nil,
        homeDefaults: [String] = [],
        description: String?,
        hint: String?,
        barcode: String?,
        selection: String,
        mode: ScanMode,
        transactionJWS: String?,
        betaProof: String? = nil,
        requiresApple: Bool,
        includeDepthDebug: Bool = false,
        requestID: UUID? = nil, tutorial: Bool = false,
        progress: @escaping ScanProgress
    ) async throws -> ScanAPIResponse {
        let body = Self.buildScanPayload(
            base64Image: base64Image,
            tiles: tiles,
            cameraEvidence: cameraEvidence,
            recentScan: recentScan,
            reference: reference,
            homeDefaults: homeDefaults,
            description: description,
            hint: hint,
            barcode: barcode,
            selection: selection,
            mode: mode,
            transactionJWS: transactionJWS,
            betaProof: betaProof
        )
        let timeout = mode.requestTimeout
        let token = try await ensureSession(requiresApple: requiresApple)
        do {
            return try await post(path: "/scan", body: body, token: token, timeout: timeout,
                                  includeDepthDebug: includeDepthDebug, requestID: requestID, tutorial: tutorial, progress: progress)
        } catch let err as MacroScanAPIError where err.code == "sign_in" {
            let renewed = try await ensureSession(requiresApple: requiresApple, rejected: token)
            return try await post(path: "/scan", body: body, token: renewed, timeout: timeout,
                                  includeDepthDebug: includeDepthDebug, requestID: requestID, tutorial: tutorial, progress: progress)
        }
    }

    // MARK: - HTTP Helper

    private func post<T: Decodable>(
        path: String,
        body: [String: Any],
        token: String?,
        timeout: TimeInterval,
        includeDepthDebug: Bool = false,
        requestID: UUID? = nil, tutorial: Bool = false,
        progress: ScanProgress? = nil
    ) async throws -> T {
        var req = URLRequest(url: endpoint.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let requestID {
            req.setValue(requestID.uuidString, forHTTPHeaderField: "X-Scan-Request")
            if tutorial { req.setValue("1", forHTTPHeaderField: "X-Scan-Tutorial") }
        }
        if path == "/scan" { req.setValue("1", forHTTPHeaderField: "X-Scan-Receipt") }
        if includeDepthDebug {
            req.setValue("1", forHTTPHeaderField: "X-Scan-Debug")
        }
        if let token {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let rawBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        if rawBody.count > 2048, let gz = Self.gzipCompress(rawBody), gz.count + 64 < rawBody.count {
            req.httpBody = gz
            req.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        } else {
            req.httpBody = rawBody
        }

        let data: Data
        let response: URLResponse
        do {
            if let progress {
                req.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
                req.setValue("1", forHTTPHeaderField: "X-Scan-Title")
                if body["mode"] as? String != "fast" { await progress(.stage(.analyze)) }
                let (bytes, headers) = try await session.bytes(for: req)
                response = headers
                if let http = headers as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   headers.mimeType == "application/x-ndjson" {
                    let decoder = JSONDecoder()
                    for try await line in bytes.lines where !line.isEmpty {
                        try Task.checkCancellation()
                        let event = try decoder.decode(ScanEvent<T>.self, from: Data(line.utf8))
                        if let code = event.error { throw serviceError(code == "busy" ? code : "analysis_failed", receipt: event.scanReceipt) }
                        if let result = event.result { return result }
                        if let stage = event.stage.flatMap(ScanStage.init(rawValue:)) { await progress(.stage(stage)) }
                        if let title = event.title { await progress(.title(title)) }
                    }
                    throw serviceError("analysis_failed")
                }
                // Both ordinary JSON results and HTTP errors use the existing decoder.
                var buffer = Data()
                for try await byte in bytes { buffer.append(byte) }
                data = buffer
            } else {
                (data, response) = try await session.data(for: req)
            }
        } catch let error as MacroScanAPIError {
            throw error
        } catch is CancellationError {
            throw MacroScanAPIError.canceled
        } catch is DecodingError {
            throw serviceError("analysis_failed")
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw MacroScanAPIError.canceled
        } catch let urlError as URLError where urlError.code == .timedOut {
            throw MacroScanAPIError.timeout
        } catch {
            throw MacroScanAPIError.service(code: nil, message: String(localized: "The scan service is unavailable. Please try again later."))
        }

        guard let http = response as? HTTPURLResponse else {
            throw MacroScanAPIError.service(code: nil, message: String(localized: "The scan service is unavailable."))
        }

        if !(200...299).contains(http.statusCode) {
            let failure = try? JSONDecoder().decode(ErrorBody.self, from: data)
            throw serviceError(failure?.error, receipt: failure?.scanReceipt)
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw MacroScanAPIError.service(code: "analysis_failed", message: String(localized: "Couldn’t finish this estimate. Try a clearer photo."))
        }
    }

    private func serviceError(_ errCode: String?, receipt: ScanValue? = nil) -> MacroScanAPIError {
        let friendly: String = switch errCode {
        case "app_verification", "testflight_unavailable": String(localized: "Could not verify the app download. Check your App Store connection and try again.")
        case "busy": String(localized: "The scan service is busy. Please try again shortly.")
        case "upgrade": String(localized: "You’ve reached your scan limit for today.")
        case "sign_in": String(localized: "Your session expired. Open Profile → Settings → Help & Support for assistance.")
        case "analysis_failed": String(localized: "Couldn’t finish this estimate. Try a clearer photo or a food description.")
        case "invalid_input": String(localized: "Choose a smaller photo or shorten the description.")
        case "size": String(localized: "Choose a smaller image.")
        default: String(localized: "The scan service is unavailable. Please try again later.")
        }
        if let receipt { return .failedScan(code: errCode, message: friendly, receipt: receipt) }
        return MacroScanAPIError.service(code: errCode, message: friendly)
    }

    // MARK: - Image Preparation (JPEG Resize + 4-Quadrant Detailed Inspection Tiles)

    // Decode camera HEIC/JPEG and library assets off the main thread. Resolve
    // EXIF rotation once, before drawing a selection or exporting quadrants.
    nonisolated static func decodePhoto(_ data: Data) async -> UIImage? {
        await decodeMealPhoto(data, fromGallery: false)?.image
    }

    nonisolated static func decodeMealPhoto(_ data: Data, fromGallery: Bool = true, captureDebugRaw: Bool = false) async -> MealPhoto? {
        await Task.detached(priority: .userInitiated) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1536,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  CGImageSourceGetCount(source) > 0 else { return nil }
            let index = CGImageSourceGetPrimaryImageIndex(source)
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { return nil }
            var sample = fromGallery ? CameraSample.imported(
                source: source, index: index, aspect: Double(frame.width) / Double(frame.height)
            ) : nil
            if captureDebugRaw {
                let raw = DebugRawCapture.fromImageData(data)
                if sample != nil {
                    sample?.rawDebugCapture = raw
                } else {
                    var fallback = CameraSample(metadata: [:], depth: nil)
                    fallback.rawDebugCapture = raw
                    sample = fallback
                }
            }
            return MealPhoto(image: UIImage(cgImage: frame), measurement: sample, fromGallery: fromGallery)
        }.value
    }

    nonisolated static func prepareJPEG(
        from image: UIImage,
        maxSide: CGFloat,
        preferredQuality: CGFloat = 0.72,
        maxBase64Bytes: Int = 3_400_000
    ) -> String? {
        let size = image.size
        guard size.width > 0, size.height > 0, maxSide > 0 else { return nil }
        let scale = min(image.scale, maxSide / max(size.width, size.height))
        let targetSize = CGSize(width: max(1, floor(size.width * scale)), height: max(1, floor(size.height * scale)))

        // Bound pixels independently of device display scale. Drawing also applies EXIF orientation.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }

        let qualities: [CGFloat] = [preferredQuality, min(preferredQuality, 0.58), 0.45]
        for quality in qualities {
            if let data = resized.jpegData(compressionQuality: quality) {
                let b64 = data.base64EncodedString()
                if b64.utf8.count <= maxBase64Bytes {
                    return b64
                }
            }
        }
        return nil
    }

    nonisolated static func quadrantTiles(from base64JPEG: String, budget: Int = 3_150_000) -> [String]? {
        guard let data = Data(base64Encoded: base64JPEG),
              let uiImage = UIImage(data: data),
              let cg = uiImage.cgImage else { return nil }
        let w = cg.width
        let h = cg.height
        guard w >= 200, h >= 200 else { return nil }
        let overlapX = Int(Double(w) * 0.08)
        let overlapY = Int(Double(h) * 0.08)
        let halfW = w / 2
        let halfH = h / 2
        let x = halfW - overlapX, y = halfH - overlapY
        // Extend the outer edges all the way to the final pixel on odd-sized images.
        let rects = [
            CGRect(x: 0, y: 0, width: halfW + overlapX, height: halfH + overlapY),
            CGRect(x: x, y: 0, width: w - x, height: halfH + overlapY),
            CGRect(x: 0, y: y, width: halfW + overlapX, height: h - y),
            CGRect(x: x, y: y, width: w - x, height: h - y)
        ]
        var tiles: [String] = []
        var total = base64JPEG.utf8.count
        for rect in rects {
            guard let crop = cg.cropping(to: rect) else { return nil }
            let tileImg = UIImage(cgImage: crop)
            guard let tileData = tileImg.jpegData(compressionQuality: 0.72) else { return nil }
            let b64 = tileData.base64EncodedString()
            total += b64.utf8.count
            if total > budget { return nil }
            tiles.append(b64)
        }
        return tiles.count == 4 ? tiles : nil
    }
}
