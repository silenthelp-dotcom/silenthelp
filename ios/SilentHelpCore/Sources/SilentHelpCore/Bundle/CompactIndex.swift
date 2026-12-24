import Foundation

/// Sorted, newline-separated UTF-8 word list, memory-mapped and binary-searched.
/// Replaces a 234k-entry `Set<String>` (~8 MB dirty, plus the decode peak):
/// mapped file pages are clean and do not count toward an extension's footprint.
public struct SortedWordList: Sendable {
    private let data: Data

    /// `data` must be words sorted by UTF-8 bytes (== code point order), each
    /// followed by "\n".
    public init(data: Data) { self.data = data }

    public func contains(_ word: String) -> Bool {
        let key = Array(word.utf8)
        if key.isEmpty || key.contains(10) { return false }
        return data.withUnsafeBytes { raw -> Bool in
            let p = raw.bindMemory(to: UInt8.self)
            let n = p.count
            var lo = 0, hi = n  // both always line starts (or n)
            while lo < hi {
                var mid = lo + (hi - lo) / 2
                while mid > lo && p[mid - 1] != 10 { mid -= 1 }
                var end = mid
                while end < n && p[end] != 10 { end += 1 }
                // compare key with p[mid..<end]
                var i = 0, order = 0
                while order == 0 {
                    let a = i < key.count, b = mid + i < end
                    if !a && !b { return true }
                    if !a { order = -1 } else if !b { order = 1 }
                    else if key[i] != p[mid + i] { order = key[i] < p[mid + i] ? -1 : 1 }
                    i += 1
                }
                if order < 0 { hi = mid } else { lo = end + 1 }
            }
            return false
        }
    }
}

/// layer1's `_DESPACED_DEL` (delete variant -> run-together keys) in ~1.7 MB
/// instead of ~18 MB: one sorted (FNV-1a hash, key index) pair per variant, no
/// per-entry strings or arrays. Hash buckets are verified exactly (`del` is a
/// deletion variant of the key within its budget), so a hash collision can
/// never add a key Python would not list. Order of `candidates` follows key
/// index; callers must not depend on it (layer1 does not).
struct DeleteVariantIndex: Sendable {
    private let keys: [[Unicode.Scalar]]
    private let keyStrings: [String]
    private let budgets: [Int]
    private let hashes: [UInt64]
    private let refs: [Int32]

    init(keys: [String], budget: (String) -> Int) {
        var pairs: [(UInt64, Int32)] = []
        var ks: [[Unicode.Scalar]] = [], bs: [Int] = []
        for (i, k) in keys.enumerated() {
            let b = budget(k)
            ks.append(Py.scalars(k)); bs.append(b)
            for d in TextPrep.deletes(k, b) { pairs.append((Self.fnv(d), Int32(i))) }
        }
        pairs.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        self.keys = ks
        self.keyStrings = keys
        self.budgets = bs
        self.hashes = pairs.map(\.0)
        self.refs = pairs.map(\.1)
    }

    var count: Int { hashes.count }

    static func fnv(_ s: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    /// Keys `k` with `del` in `deletes(k, budget(k))`.
    func candidates(_ del: String) -> [String] {
        let h = Self.fnv(del)
        var lo = 0, hi = hashes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if hashes[mid] < h { lo = mid + 1 } else { hi = mid }
        }
        var out: [String] = []
        var d: [Unicode.Scalar]?
        var i = lo
        while i < hashes.count && hashes[i] == h {
            let ki = Int(refs[i])
            if d == nil { d = Py.scalars(del) }
            if Self.isDeletion(d!, of: keys[ki], within: budgets[ki]) { out.append(keyStrings[ki]) }
            i += 1
        }
        return out
    }

    /// `d in deletes(k, n)`: `d` is `k` with at most `n` scalars removed.
    static func isDeletion(_ d: [Unicode.Scalar], of k: [Unicode.Scalar], within n: Int) -> Bool {
        let diff = k.count - d.count
        guard diff >= 0 && diff <= n else { return false }
        var j = 0
        for c in k where j < d.count && d[j] == c { j += 1 }
        return j == d.count
    }
}
