import Foundation

struct SafeBrowsingThreat: Decodable {
    let matches: [Match]?

    struct Match: Decodable {
        let threatType: String
    }

    var threatType: String? {
        matches?.first?.threatType
    }
}

actor SafeBrowsingChecker {
    static let shared = SafeBrowsingChecker()
    private let ttl: TimeInterval = 20 * 60
    private var cache: [String: (expiresAt: Date, threat: String?)] = [:]

    func check(_ url: URL, apiKey: String) async -> String? {
        guard !apiKey.isEmpty else { return nil }
        let cacheKey = url.absoluteString
        let now = Date()
        cache = cache.filter { $0.value.expiresAt > now }
        if let cached = cache[cacheKey] {
            return cached.threat
        }

        guard var components = URLComponents(string: "https://safebrowsing.googleapis.com/v4/threatMatches:find") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        guard let endpoint = components.url else { return nil }

        var request = URLRequest(url: endpoint, timeoutInterval: 1.5)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "client": ["clientId": "delta-browser", "clientVersion": "1.0"],
            "threatInfo": [
                "threatTypes": [
                    "MALWARE", "SOCIAL_ENGINEERING", "UNWANTED_SOFTWARE",
                    "POTENTIALLY_HARMFUL_APPLICATION"
                ],
                "platformTypes": ["ANY_PLATFORM"],
                "threatEntryTypes": ["URL"],
                "threatEntries": [["url": cacheKey]]
            ]
        ])

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  data.count <= 256 * 1024 else {
                NSLog("Delta Safe Browsing lookup returned an invalid response; allowing navigation")
                return nil
            }
            let threat = try JSONDecoder().decode(SafeBrowsingThreat.self, from: data).threatType
            cache[cacheKey] = (now.addingTimeInterval(ttl), threat)
            return threat
        } catch {
            NSLog("Delta Safe Browsing lookup failed (%@); allowing navigation", String(describing: type(of: error)))
            return nil
        }
    }
}
