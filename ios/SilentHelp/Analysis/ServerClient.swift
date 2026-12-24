import Foundation

/// "Smarter checks" (opt-in, default off): asks the SilentHelp server's `/classify`.
///
/// Response shape (app.py `classify` → `_pipeline`):
///   `{"judgment": {"risk_level": "none|low|moderate|high|crisis", "_source": "...", ...},
///     "action": {...}, "l1": {"level": 0-4, ...}}`
/// Mapping: risk_level none/low/moderate/high/crisis → 0/1/2/3/4, then max'd with `l1.level`
/// (the server's own keyword layer). `_source == "fail_safe"` means the server's model call
/// failed and it escalated blindly to "high" — that is not a judgment, so it maps to `nil`
/// and the on-device rules decide. Any network/HTTP/decode error or the 6 s timeout → `nil`.
/// `history` (up to 8 earlier messages from the same sender, oldest first) is passed to the
/// server's classifier as context (app.py validates at most 20 strings).
struct ServerDeepCheck: DeepChecking {
    static let endpoint = URL(string: "https://silenthelp.onrender.com/classify")!
    static let timeout: TimeInterval = 6

    private struct Body: Encodable { let message: String; let history: [String] }
    struct Reply: Decodable {
        struct Judgment: Decodable {
            let risk_level: String?
            let _source: String?
        }
        struct L1: Decodable { let level: Int? }
        let judgment: Judgment?
        let l1: L1?
    }

    static let levels = ["none": 0, "low": 1, "moderate": 2, "high": 3, "crisis": 4]

    static func map(_ r: Reply) -> Int? {
        guard let j = r.judgment, j._source != "fail_safe",
              let name = j.risk_level?.lowercased(), let lvl = levels[name] else { return nil }
        let l1 = min(max(r.l1?.level ?? 0, 0), 4)
        return max(lvl, l1)
    }

    func level(text: String, history: [String]) async -> Int? {
        var req = URLRequest(url: Self.endpoint, timeoutInterval: Self.timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let body = try? JSONEncoder().encode(Body(message: text, history: history)) else { return nil }
        req.httpBody = body
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = Self.timeout
        cfg.timeoutIntervalForResource = Self.timeout
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            return Self.map(try JSONDecoder().decode(Reply.self, from: data))
        } catch {
            return nil
        }
    }
}
