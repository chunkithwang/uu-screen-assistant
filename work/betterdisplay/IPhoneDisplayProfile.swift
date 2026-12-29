import Foundation

struct IPhoneDisplayProfile: Equatable {
    let model: String
    /// Optimal portrait 2× HiDPI logical resolution for macOS virtual displays.
    /// Every entry satisfies 2× pixels <= 5120×2880 (fitting both BetterDisplay and CGVirtualDisplay).
    let viewport: Viewport
    /// Native portrait physical pixels of the iPhone display.
    let nativePixels: Viewport

    private struct Entry {
        let token: String
        let model: String
        let viewport: Viewport
        let nativePixels: Viewport
    }

    private static let nonIPhoneMarkers: [String] = [
        "ipad", "macbook", "imac", "mac mini", "mac studio", "mac pro", "windows", "android"
    ]

    // Ordered from most specific to least specific so "16 pro max" matches before "16 pro" / "16".
    private static let marketingEntries: [Entry] = [
        // iPhone 18 series & Duo (2026)
        Entry(token: "iphone 18 pro max", model: "iPhone 18 Pro Max", viewport: Viewport(660, 1434), nativePixels: Viewport(1320, 2868)),
        Entry(token: "iphone 18 pro",     model: "iPhone 18 Pro",     viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        Entry(token: "iphone 18 plus",    model: "iPhone 18 Plus",    viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        Entry(token: "iphone 18 air",     model: "iPhone 18 Air",     viewport: Viewport(630, 1368), nativePixels: Viewport(1260, 2736)),
        Entry(token: "iphone 18e",        model: "iPhone 18e",        viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        Entry(token: "iphone 18",         model: "iPhone 18",         viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        Entry(token: "iphone duo",        model: "iPhone Duo",        viewport: Viewport(700, 1018), nativePixels: Viewport(1398, 2034)),
        Entry(token: "iphone fold",       model: "iPhone Fold",       viewport: Viewport(700, 1018), nativePixels: Viewport(1398, 2034)),

        // iPhone 17 series & Air (2025-2026)
        Entry(token: "iphone 17 pro max", model: "iPhone 17 Pro Max", viewport: Viewport(660, 1434), nativePixels: Viewport(1320, 2868)),
        Entry(token: "iphone 17 pro",     model: "iPhone 17 Pro",     viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        Entry(token: "iphone 17 air",     model: "iPhone Air",        viewport: Viewport(630, 1368), nativePixels: Viewport(1260, 2736)),
        Entry(token: "iphone 17e",        model: "iPhone 17e",        viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        Entry(token: "iphone 17",         model: "iPhone 17",         viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        Entry(token: "iphone air",        model: "iPhone Air",        viewport: Viewport(630, 1368), nativePixels: Viewport(1260, 2736)),

        // iPhone 16 series (2024-2025)
        Entry(token: "iphone 16 pro max", model: "iPhone 16 Pro Max", viewport: Viewport(660, 1434), nativePixels: Viewport(1320, 2868)),
        Entry(token: "iphone 16 pro",     model: "iPhone 16 Pro",     viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        Entry(token: "iphone 16 plus",    model: "iPhone 16 Plus",    viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        Entry(token: "iphone 16e",        model: "iPhone 16e",        viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        Entry(token: "iphone 16",         model: "iPhone 16",         viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),

        // iPhone 15 series (2023)
        Entry(token: "iphone 15 pro max", model: "iPhone 15 Pro Max", viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        Entry(token: "iphone 15 pro",     model: "iPhone 15 Pro",     viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),
        Entry(token: "iphone 15 plus",    model: "iPhone 15 Plus",    viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        Entry(token: "iphone 15",         model: "iPhone 15",         viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),

        // iPhone 14 series (2022)
        Entry(token: "iphone 14 pro max", model: "iPhone 14 Pro Max", viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        Entry(token: "iphone 14 pro",     model: "iPhone 14 Pro",     viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),
        Entry(token: "iphone 14 plus",    model: "iPhone 14 Plus",    viewport: Viewport(642, 1389), nativePixels: Viewport(1284, 2778)),
        Entry(token: "iphone 14",         model: "iPhone 14",         viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),

        // iPhone 13 series (2021)
        Entry(token: "iphone 13 pro max", model: "iPhone 13 Pro Max", viewport: Viewport(642, 1389), nativePixels: Viewport(1284, 2778)),
        Entry(token: "iphone 13 pro",     model: "iPhone 13 Pro",     viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        Entry(token: "iphone 13 mini",    model: "iPhone 13 mini",    viewport: Viewport(540, 1170), nativePixels: Viewport(1080, 2340)),
        Entry(token: "iphone 13",         model: "iPhone 13",         viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),

        // iPhone 12 series (2020)
        Entry(token: "iphone 12 pro max", model: "iPhone 12 Pro Max", viewport: Viewport(642, 1389), nativePixels: Viewport(1284, 2778)),
        Entry(token: "iphone 12 pro",     model: "iPhone 12 Pro",     viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        Entry(token: "iphone 12 mini",    model: "iPhone 12 mini",    viewport: Viewport(540, 1170), nativePixels: Viewport(1080, 2340)),
        Entry(token: "iphone 12",         model: "iPhone 12",         viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),

        // iPhone 11 / XS / XR / X
        Entry(token: "iphone 11 pro max", model: "iPhone 11 Pro Max", viewport: Viewport(621, 1344), nativePixels: Viewport(1242, 2688)),
        Entry(token: "iphone 11 pro",     model: "iPhone 11 Pro",     viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),
        Entry(token: "iphone 11",         model: "iPhone 11",         viewport: Viewport(540, 1169), nativePixels: Viewport(828, 1792)),
        Entry(token: "iphone xs max",     model: "iPhone XS Max",     viewport: Viewport(621, 1344), nativePixels: Viewport(1242, 2688)),
        Entry(token: "iphone xs",         model: "iPhone XS",         viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),
        Entry(token: "iphone xr",         model: "iPhone XR",         viewport: Viewport(540, 1169), nativePixels: Viewport(828, 1792)),
        Entry(token: "iphone x",          model: "iPhone X",          viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),

        // iPhone SE / 8 / 7 / 6s / 6 (16:9)
        Entry(token: "iphone se",         model: "iPhone SE",         viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
        Entry(token: "iphone 8 plus",     model: "iPhone 8 Plus",     viewport: Viewport(540, 960),  nativePixels: Viewport(1080, 1920)),
        Entry(token: "iphone 8",          model: "iPhone 8",          viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
        Entry(token: "iphone 7 plus",     model: "iPhone 7 Plus",     viewport: Viewport(540, 960),  nativePixels: Viewport(1080, 1920)),
        Entry(token: "iphone 7",          model: "iPhone 7",          viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
        Entry(token: "iphone 6s plus",    model: "iPhone 6s Plus",    viewport: Viewport(540, 960),  nativePixels: Viewport(1080, 1920)),
        Entry(token: "iphone 6s",         model: "iPhone 6s",         viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
        Entry(token: "iphone 6 plus",     model: "iPhone 6 Plus",     viewport: Viewport(540, 960),  nativePixels: Viewport(1080, 1920)),
        Entry(token: "iphone 6",          model: "iPhone 6",          viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
    ]

    private static let hardwareIdentifiers: [String: IPhoneDisplayProfile] = [
        "iphone18,1": IPhoneDisplayProfile(model: "iPhone 17 Pro",     viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        "iphone18,2": IPhoneDisplayProfile(model: "iPhone 17 Pro Max", viewport: Viewport(660, 1434), nativePixels: Viewport(1320, 2868)),
        "iphone18,3": IPhoneDisplayProfile(model: "iPhone 17",         viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        "iphone18,4": IPhoneDisplayProfile(model: "iPhone Air",        viewport: Viewport(630, 1368), nativePixels: Viewport(1260, 2736)),
        "iphone17,1": IPhoneDisplayProfile(model: "iPhone 16 Pro",     viewport: Viewport(603, 1311), nativePixels: Viewport(1206, 2622)),
        "iphone17,2": IPhoneDisplayProfile(model: "iPhone 16 Pro Max", viewport: Viewport(660, 1434), nativePixels: Viewport(1320, 2868)),
        "iphone17,3": IPhoneDisplayProfile(model: "iPhone 16",         viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),
        "iphone17,4": IPhoneDisplayProfile(model: "iPhone 16 Plus",    viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        "iphone17,5": IPhoneDisplayProfile(model: "iPhone 16e",        viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        "iphone16,1": IPhoneDisplayProfile(model: "iPhone 15 Pro",     viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),
        "iphone16,2": IPhoneDisplayProfile(model: "iPhone 15 Pro Max", viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        "iphone15,4": IPhoneDisplayProfile(model: "iPhone 15",         viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),
        "iphone15,5": IPhoneDisplayProfile(model: "iPhone 15 Plus",    viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        "iphone15,2": IPhoneDisplayProfile(model: "iPhone 14 Pro",     viewport: Viewport(590, 1278), nativePixels: Viewport(1179, 2556)),
        "iphone15,3": IPhoneDisplayProfile(model: "iPhone 14 Pro Max", viewport: Viewport(645, 1398), nativePixels: Viewport(1290, 2796)),
        "iphone14,7": IPhoneDisplayProfile(model: "iPhone 14",         viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        "iphone14,8": IPhoneDisplayProfile(model: "iPhone 14 Plus",    viewport: Viewport(642, 1389), nativePixels: Viewport(1284, 2778)),
        "iphone14,2": IPhoneDisplayProfile(model: "iPhone 13 Pro",     viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        "iphone14,3": IPhoneDisplayProfile(model: "iPhone 13 Pro Max", viewport: Viewport(642, 1389), nativePixels: Viewport(1284, 2778)),
        "iphone14,4": IPhoneDisplayProfile(model: "iPhone 13 mini",    viewport: Viewport(540, 1170), nativePixels: Viewport(1080, 2340)),
        "iphone14,5": IPhoneDisplayProfile(model: "iPhone 13",         viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        "iphone14,6": IPhoneDisplayProfile(model: "iPhone SE",         viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
        "iphone13,1": IPhoneDisplayProfile(model: "iPhone 12 mini",    viewport: Viewport(540, 1170), nativePixels: Viewport(1080, 2340)),
        "iphone13,2": IPhoneDisplayProfile(model: "iPhone 12",         viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        "iphone13,3": IPhoneDisplayProfile(model: "iPhone 12 Pro",     viewport: Viewport(585, 1266), nativePixels: Viewport(1170, 2532)),
        "iphone13,4": IPhoneDisplayProfile(model: "iPhone 12 Pro Max", viewport: Viewport(642, 1389), nativePixels: Viewport(1284, 2778)),
        "iphone12,1": IPhoneDisplayProfile(model: "iPhone 11",         viewport: Viewport(540, 1169), nativePixels: Viewport(828, 1792)),
        "iphone12,3": IPhoneDisplayProfile(model: "iPhone 11 Pro",     viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),
        "iphone12,5": IPhoneDisplayProfile(model: "iPhone 11 Pro Max", viewport: Viewport(621, 1344), nativePixels: Viewport(1242, 2688)),
        "iphone12,8": IPhoneDisplayProfile(model: "iPhone SE",         viewport: Viewport(540, 960),  nativePixels: Viewport(750, 1334)),
        "iphone11,2": IPhoneDisplayProfile(model: "iPhone XS",         viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),
        "iphone11,4": IPhoneDisplayProfile(model: "iPhone XS Max",     viewport: Viewport(621, 1344), nativePixels: Viewport(1242, 2688)),
        "iphone11,6": IPhoneDisplayProfile(model: "iPhone XS Max",     viewport: Viewport(621, 1344), nativePixels: Viewport(1242, 2688)),
        "iphone11,8": IPhoneDisplayProfile(model: "iPhone XR",         viewport: Viewport(540, 1169), nativePixels: Viewport(828, 1792)),
        "iphone10,3": IPhoneDisplayProfile(model: "iPhone X",          viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),
        "iphone10,6": IPhoneDisplayProfile(model: "iPhone X",          viewport: Viewport(562, 1218), nativePixels: Viewport(1125, 2436)),
    ]

    static let genericFallback = IPhoneDisplayProfile(
        model: "iPhone",
        viewport: Viewport(590, 1278),
        nativePixels: Viewport(1179, 2556)
    )

    static func match(in controllerNames: [String]) -> IPhoneDisplayProfile? {
        guard controllerNames.count == 1 else { return nil }
        return match(deviceName: controllerNames[0])
    }

    static func match(deviceName raw: String) -> IPhoneDisplayProfile? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower.contains("iphone") else { return nil }
        if nonIPhoneMarkers.contains(where: { lower.contains($0) }) { return nil }

        // Check Apple hardware identifier (e.g. "iPhone17,1") first.
        if let hwRange = lower.range(of: #"iphone[0-9]+,[0-9]+"#, options: .regularExpression) {
            let key = String(lower[hwRange])
            if let profile = hardwareIdentifiers[key] {
                return profile
            }
        }

        let normalized = normalizeForModelMatch(lower)
        for entry in marketingEntries {
            if containsToken(normalized, token: entry.token) {
                return IPhoneDisplayProfile(model: entry.model, viewport: entry.viewport, nativePixels: entry.nativePixels)
            }
        }

        // Fall back to standard 19.5:9 OLED iPhone profile when the name is a generic iPhone name
        // (e.g. "iPhone" or "我的 iPhone") without a specific model suffix.
        if containsToken(normalized, token: "iphone") {
            return genericFallback
        }
        return nil
    }

    private static func normalizeForModelMatch(_ lower: String) -> String {
        var s = lower.replacingOccurrences(of: #"[-_./()（）]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"iphone([0-9a-z])"#, with: "iphone $1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"([0-9])(pro|max|plus|mini|air|duo|fold|se)"#, with: "$1 $2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(pro)(max)"#, with: "$1 $2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(xs)(max)"#, with: "$1 $2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(6s)(plus)"#, with: "$1 $2", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func containsToken(_ haystack: String, token: String) -> Bool {
        let escaped = NSRegularExpression.escapedPattern(for: token)
        let pattern = "(?:^|[^a-z0-9])\(escaped)(?:$|[^a-z0-9])"
        return haystack.range(of: pattern, options: .regularExpression) != nil
    }
}
