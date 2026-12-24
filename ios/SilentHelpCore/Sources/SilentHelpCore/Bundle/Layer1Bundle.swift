import Foundation

/// Untyped JSON, for the parts of the bundle whose shape is open-ended
/// (raw database docs, compiled-rule ids, `tables`).
public enum JSONValue: Decodable, Sendable, Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        // Every failed `try?` creates a DecodingError whose call-stack array is
        // autoreleased (~2 KB each). Strings are tried first (most nodes are
        // strings), and the failed probes are drained per node: without this the
        // bundle decode pinned ~90 MB, far past a keyboard extension's limit.
        let v: JSONValue? = autoreleasepool {
            if let s = try? c.decode(String.self) { return .string(s) }
            if let b = try? c.decode(Bool.self) { return .bool(b) }
            if let i = try? c.decode(Int.self) { return .int(i) }
            if let d = try? c.decode(Double.self) { return .double(d) }
            return nil
        }
        if let v { self = v; return }
        if let a = autoreleasepool(invoking: { try? c.decode([JSONValue].self) }) { self = .array(a); return }
        self = .object(try c.decode([String: JSONValue].self))
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var int: Int? { if case .int(let i) = self { return i }; return nil }
    public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var object: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}

/// `ios/tools/export_layer1.py` output: everything layer1 / context_signals
/// read at runtime. Python is the source of truth; nothing here is hand-copied.
public struct Layer1Bundle: Decodable, Sendable {
    /// Per-level regexes layer1 builds at import, exported verbatim.
    public struct Compiled: Decodable, Sendable {
        public let rules: [[JSONValue]]
        public let templates: [[JSONValue]]
        public let exactRe: String?
        public let rootsRe: String?
        public let pairRe: String?
        public let neg: [String?]

        enum CodingKeys: String, CodingKey {
            case rules, templates, neg
            case exactRe = "exact_re", rootsRe = "roots_re", pairRe = "pair_re"
        }
    }

    public struct Level: Decodable, Sendable {
        public let file: String
        public let level: Int
        public let category: String
        public let name: String
        public let doc: JSONValue
        public let compiled: Compiled
    }

    public let version: Int
    public let db: [Level]
    public let dbPhrases: [String]
    public let commonWords: Set<String>
    public let typoGuardWords: Set<String>
    /// layer1's `_SYSTEM_WORDS`, from `system_words.txt` (not the JSON).
    public let systemWords: SortedWordList
    /// Module-level regex sources by Python variable name (`NAME[i]` for list members),
    /// already rewritten to ICU syntax with Python's `\b`/`\w` meaning.
    public let patterns: [String: String]
    /// `NAME -> NAME[i] -> template` (`$1` groups, `\$` literal).
    public let patternReplacements: [String: [String: String]]
    /// Non-regex module-level tables (sets as sorted lists, dicts, scalars).
    public let tables: [String: JSONValue]
    /// Insertion order of each dict table (the bundle is written with sorted keys).
    public let tableKeyOrder: [String: [String]]

    private let cache = RegexCache()

    enum CodingKeys: String, CodingKey {
        case version, db, patterns, tables
        case dbPhrases = "db_phrases", commonWords = "common_words"
        case typoGuardWords = "typo_guard_words"
        case patternReplacements = "pattern_replacements"
        case tableKeyOrder = "table_key_order"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        db = try c.decode([Level].self, forKey: .db)
        dbPhrases = try c.decode([String].self, forKey: .dbPhrases)
        commonWords = Set(try c.decode([String].self, forKey: .commonWords))
        typoGuardWords = Set(try c.decode([String].self, forKey: .typoGuardWords))
        systemWords = try Self.loadSystemWords()
        patterns = try c.decode([String: String].self, forKey: .patterns)
        patternReplacements = try c.decode([String: [String: String]].self, forKey: .patternReplacements)
        tables = try c.decode([String: JSONValue].self, forKey: .tables)
        tableKeyOrder = try c.decodeIfPresent([String: [String]].self, forKey: .tableKeyOrder) ?? [:]
    }

    static func loadSystemWords() throws -> SortedWordList {
        guard let url = Bundle.module.url(forResource: "system_words", withExtension: "txt") else {
            fatalError("system_words.txt missing from SilentHelpCore resources")
        }
        return SortedWordList(data: try Data(contentsOf: url, options: .alwaysMapped))
    }

    public static let shared: Layer1Bundle = {
        guard let url = Bundle.module.url(forResource: "layer1_bundle", withExtension: "json") else {
            fatalError("layer1_bundle.json missing from SilentHelpCore resources")
        }
        do {
            return try JSONDecoder().decode(Layer1Bundle.self, from: Data(contentsOf: url))
        } catch {
            fatalError("layer1_bundle.json unreadable: \(error)")
        }
    }()

    /// Compiled module-level pattern (cached). Traps on an unknown name or an
    /// ICU syntax error: both are exporter bugs, not runtime conditions.
    public func pattern(_ name: String) -> NSRegularExpression {
        cache.get(name) {
            guard let src = patterns[name] else { fatalError("no bundle pattern \(name)") }
            return Self.compile(src, name: name)
        }
    }

    /// Replacement template exported for list-held pattern `NAME[i]`.
    public func replacement(_ name: String) -> String {
        let table = String(name[..<(name.firstIndex(of: "[") ?? name.endIndex)])
        guard let t = patternReplacements[table]?[name] else { fatalError("no replacement for \(name)") }
        return t
    }

    static func compile(_ src: String, name: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: src)
        } catch {
            fatalError("bundle pattern \(name) does not compile under ICU: \(error)")
        }
    }

    // MARK: tables

    public func table(_ name: String) -> JSONValue {
        guard let v = tables[name] else { fatalError("no bundle table \(name)") }
        return v
    }

    public func stringList(_ name: String) -> [String] {
        (table(name).array ?? []).map { $0.string! }
    }

    public func stringSet(_ name: String) -> Set<String> { Set(stringList(name)) }

    public func stringMap(_ name: String) -> [String: String] {
        (table(name).object ?? [:]).mapValues { $0.string! }
    }

    public func intMap(_ name: String) -> [String: Int] {
        (table(name).object ?? [:]).mapValues { $0.int! }
    }

    public func int(_ name: String) -> Int { table(name).int! }

    /// Python dict iteration order of table `name`.
    public func keyOrder(_ name: String) -> [String] {
        guard let k = tableKeyOrder[name] else { fatalError("no key order for table \(name)") }
        return k
    }

    /// `list(NAME.items())` of a str -> int dict, in Python insertion order.
    public func orderedIntPairs(_ name: String) -> [(String, Int)] {
        let m = intMap(name)
        return keyOrder(name).map { ($0, m[$0]!) }
    }

    /// Set of string tuples (Python `set[tuple[str, ...]]`), as `[[String]]`.
    public func tupleList(_ name: String) -> [[String]] {
        (table(name).array ?? []).map { ($0.array ?? []).map { $0.string! } }
    }
}

/// Thread-safe name -> regex cache.
final class RegexCache: @unchecked Sendable {
    private var map: [String: NSRegularExpression] = [:]
    private let lock = NSLock()

    func get(_ key: String, make: () -> NSRegularExpression) -> NSRegularExpression {
        lock.lock(); defer { lock.unlock() }
        if let r = map[key] { return r }
        let r = make()
        map[key] = r
        return r
    }
}
