import Foundation
import Accelerate
import CryptoKit
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// A single semantically related note or meaning-search match.
public struct SemanticHit: Identifiable, Hashable, Sendable {
    public let path: String
    public let score: Float
    public let snippet: String

    public var id: String { path }

    public init(path: String, score: Float, snippet: String = "") {
        self.path = path
        self.score = score
        self.snippet = snippet
    }
}

/// Build and cache telemetry for a `SemanticIndex`.
public struct SemanticStats: Sendable, Equatable {
    public let noteCount: Int
    public let embeddedCount: Int
    public let reusedFromCache: Int
    public let usedSystemEmbedding: Bool
    public let buildMillis: Int
    public let loadedFromCache: Bool
}

/// 100% on-device semantic index combining Apple's local `NLEmbedding.wordEmbedding`
/// (TF × IDF² weighted and corpus mean-centered) with a sparse stemmed TF-IDF layer
/// for proper nouns, domain terms, and graceful fallback when system embeddings are absent.
///
/// Immutable after construction so SwiftUI views and background tasks can read it lock-free.
public final class SemanticIndex: @unchecked Sendable {
    private static let cacheMagic: [UInt8] = Array("ONYXSEM1".utf8)
    private static let cacheVersion: UInt32 = 1
    private static let maxBodyChars = 12_000
    private static let maxTopTerms = 48

    private struct CachedEntry: Sendable {
        let path: String
        let contentHash: UInt64
        let tokenCount: UInt16
        let rawVector: [Float]          // length == dim, or empty if no dense vector
        let termCounts: [(String, UInt16)]
        let titleTerms: [String]
    }

    public let paths: [String]
    public let dim: Int
    public let stats: SemanticStats

    private let pathToIndex: [String: Int]
    private let contentHashes: [UInt64]
    private let tokenCounts: [UInt16]
    private let hasDense: [Bool]
    private let rawVectors: [Float]           // N * dim (un-centered, unit length)
    private let centeredVectors: [Float]      // N * dim (mean-centered, unit length)
    private let meanVector: [Float]           // dim
    private let topTermCounts: [[(String, UInt16)]]
    private let titleTerms: [[String]]

    // Sparse TF-IDF layer (stemmed terms)
    private let vocab: [String: UInt32]
    private let idf: [Float]
    private let docSparse: [[(termId: UInt32, weight: Float)]]
    private let inverted: [UInt32: [(docIdx: Int, weight: Float)]]
    private let useSystemEmbedding: Bool

    private init(
        entries: [CachedEntry],
        dim: Int,
        useSystemEmbedding: Bool,
        stats: SemanticStats
    ) {
        let n = entries.count
        self.dim = dim
        self.useSystemEmbedding = useSystemEmbedding
        self.stats = stats

        var paths = [String]()
        paths.reserveCapacity(n)
        var p2i = [String: Int](minimumCapacity: n)
        var hashes = [UInt64]()
        hashes.reserveCapacity(n)
        var tCounts = [UInt16]()
        tCounts.reserveCapacity(n)
        var hasDense = [Bool]()
        hasDense.reserveCapacity(n)
        var rawFlat = [Float](repeating: 0, count: n * dim)
        var topTerms = [[(String, UInt16)]]()
        topTerms.reserveCapacity(n)
        var titles = [[String]]()
        titles.reserveCapacity(n)

        var mean = [Float](repeating: 0, count: dim)
        var denseCount = 0

        for (i, e) in entries.enumerated() {
            paths.append(e.path)
            p2i[e.path] = i
            hashes.append(e.contentHash)
            tCounts.append(e.tokenCount)
            topTerms.append(e.termCounts)
            titles.append(e.titleTerms)

            if dim > 0 && e.rawVector.count == dim {
                let offset = i * dim
                rawFlat.replaceSubrange(offset..<(offset + dim), with: e.rawVector)
                vDSP_vadd(mean, 1, e.rawVector, 1, &mean, 1, vDSP_Length(dim))
                hasDense.append(true)
                denseCount += 1
            } else {
                hasDense.append(false)
            }
        }

        // Compute corpus mean and centered unit vectors (only when the vault is large enough
        // for a meaningful corpus centroid; small vaults use raw unit vectors directly).
        var centeredFlat = rawFlat
        if dim > 0 && denseCount >= 20 {
            var invCount = 1.0 / Float(denseCount)
            vDSP_vsmul(mean, 1, &invCount, &mean, 1, vDSP_Length(dim))
            let negMean = mean.map { -$0 }
            var tmp = [Float](repeating: 0, count: dim)
            for i in 0..<n where hasDense[i] {
                let offset = i * dim
                rawFlat.withUnsafeBufferPointer { buf in
                    let src = buf.baseAddress! + offset
                    vDSP_vadd(src, 1, negMean, 1, &tmp, 1, vDSP_Length(dim))
                }
                var normSq: Float = 0
                vDSP_dotpr(tmp, 1, tmp, 1, &normSq, vDSP_Length(dim))
                if normSq > 1e-12 {
                    var inv = 1.0 / sqrt(normSq)
                    vDSP_vsmul(tmp, 1, &inv, &tmp, 1, vDSP_Length(dim))
                    centeredFlat.replaceSubrange(offset..<(offset + dim), with: tmp)
                }
            }
        } else {
            mean = [Float](repeating: 0, count: dim)
        }

        // Build sparse TF-IDF vocabulary, per-doc normalized vectors, and inverted index
        var df: [String: Int] = [:]
        df.reserveCapacity(max(64, n * 16))
        for terms in topTerms {
            for (t, _) in terms { df[t, default: 0] += 1 }
        }
        var vocab = [String: UInt32](minimumCapacity: df.count)
        var idf = [Float]()
        idf.reserveCapacity(df.count)
        let nf = Float(max(1, n))
        for (term, freq) in df {
            let id = UInt32(idf.count)
            vocab[term] = id
            idf.append(log((nf + 1.0) / (Float(freq) + 1.0)) + 1.0)
        }

        var docSparse = Array(repeating: [(termId: UInt32, weight: Float)](), count: n)
        var inverted: [UInt32: [(docIdx: Int, weight: Float)]] = [:]
        inverted.reserveCapacity(df.count)

        for i in 0..<n {
            let terms = topTerms[i]
            guard !terms.isEmpty else { continue }
            var pairs = [(termId: UInt32, weight: Float)]()
            pairs.reserveCapacity(terms.count)
            var normSq: Float = 0
            for (t, tf) in terms {
                guard let tid = vocab[t] else { continue }
                let w = (1.0 + log(Float(max(1, tf)))) * idf[Int(tid)]
                pairs.append((tid, w))
                normSq += w * w
            }
            if normSq > 1e-12 {
                let inv = 1.0 / sqrt(normSq)
                for j in 0..<pairs.count {
                    let nw = pairs[j].weight * inv
                    pairs[j].weight = nw
                    inverted[pairs[j].termId, default: []].append((i, nw))
                }
                docSparse[i] = pairs
            }
        }

        self.paths = paths
        self.pathToIndex = p2i
        self.contentHashes = hashes
        self.tokenCounts = tCounts
        self.hasDense = hasDense
        self.rawVectors = rawFlat
        self.centeredVectors = centeredFlat
        self.meanVector = mean
        self.topTermCounts = topTerms
        self.titleTerms = titles
        self.vocab = vocab
        self.idf = idf
        self.docSparse = docSparse
        self.inverted = inverted
    }

    // MARK: - Cache Location

    /// Cache path inside `~/Library/Caches/Onyx/` so the vault itself stays 100% clean.
    public static func cacheURL(for vaultRoot: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = caches.appendingPathComponent("Onyx", isDirectory: true)
        let digest = SHA256.hash(data: Data(vaultRoot.standardizedFileURL.path.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("semantic-\(hex).bin")
    }

    // MARK: - Build & Incremental Update

    /// Build a semantic index for `snapshot`, reusing unchanged entries from `cacheURL` when available.
    public static func build(
        snapshot: VaultSnapshot,
        cacheURL: URL? = nil,
        useSystemEmbedding: Bool = true
    ) -> SemanticIndex {
        let t0 = CFAbsoluteTimeGetCurrent()
        let cachedByPath: [String: CachedEntry]
        let loadedFromCache: Bool
        if let cacheURL, let loaded = readCache(from: cacheURL) {
            cachedByPath = Dictionary(uniqueKeysWithValues: loaded.entries.map { ($0.path, $0) })
            loadedFromCache = true
        } else {
            cachedByPath = [:]
            loadedFromCache = false
        }

        return buildInternal(
            snapshot: snapshot,
            existingByPath: cachedByPath,
            cacheURL: cacheURL,
            useSystemEmbedding: useSystemEmbedding,
            loadedFromCache: loadedFromCache,
            t0: t0
        )
    }

    /// Incrementally update this index against a newer `VaultSnapshot`, only re-embedding
    /// added or modified notes and dropping deleted notes.
    public func updating(snapshot: VaultSnapshot, cacheURL: URL? = nil) -> SemanticIndex {
        let t0 = CFAbsoluteTimeGetCurrent()
        var existing: [String: CachedEntry] = [:]
        existing.reserveCapacity(paths.count)
        for i in 0..<paths.count {
            let rv: [Float]
            if dim > 0 && hasDense[i] {
                let offset = i * dim
                rv = Array(rawVectors[offset..<(offset + dim)])
            } else {
                rv = []
            }
            existing[paths[i]] = CachedEntry(
                path: paths[i],
                contentHash: contentHashes[i],
                tokenCount: tokenCounts[i],
                rawVector: rv,
                termCounts: topTermCounts[i],
                titleTerms: titleTerms[i]
            )
        }
        return Self.buildInternal(
            snapshot: snapshot,
            existingByPath: existing,
            cacheURL: cacheURL,
            useSystemEmbedding: useSystemEmbedding,
            loadedFromCache: false,
            t0: t0
        )
    }

    private static func buildInternal(
        snapshot: VaultSnapshot,
        existingByPath: [String: CachedEntry],
        cacheURL: URL?,
        useSystemEmbedding: Bool,
        loadedFromCache: Bool,
        t0: CFAbsoluteTime
    ) -> SemanticIndex {
        let sortedPaths = snapshot.notes.keys.sorted()
        let n = sortedPaths.count

        let systemDim: Int = {
            guard useSystemEmbedding else { return 0 }
            #if canImport(NaturalLanguage)
            return NLEmbedding.wordEmbedding(for: .english)?.dimension ?? 0
            #else
            return 0
            #endif
        }()

        var entries = Array<CachedEntry?>(repeating: nil, count: n)
        var toEmbedIndices: [Int] = []
        toEmbedIndices.reserveCapacity(n)
        var reused = 0

        for (i, p) in sortedPaths.enumerated() {
            guard let note = snapshot.notes[p] else { continue }
            let h = contentHash(note.content)
            if let old = existingByPath[p],
               old.contentHash == h,
               (systemDim == 0 || old.rawVector.count == systemDim || old.tokenCount == 0) {
                entries[i] = old
                reused += 1
            } else {
                toEmbedIndices.append(i)
            }
        }

        if !toEmbedIndices.isEmpty {
            let m = toEmbedIndices.count
            let cores = max(1, min(ProcessInfo.processInfo.activeProcessorCount, m))
            var tokenized = Array(repeating: (surface: [String: Int](), stemmed: [String: Int](), title: [String](), count: 0), count: m)

            tokenized.withUnsafeMutableBufferPointer { buf in
                DispatchQueue.concurrentPerform(iterations: cores) { worker in
                    var k = worker
                    while k < m {
                        let idx = toEmbedIndices[k]
                        let p = sortedPaths[idx]
                        if let note = snapshot.notes[p] {
                            let extracted = extractProse(from: note)
                            let surfaceToks = tokenize(extracted.weightedText, stem: false)
                            var surfCounts: [String: Int] = [:]
                            surfCounts.reserveCapacity(min(256, surfaceToks.count))
                            var stemCounts: [String: Int] = [:]
                            stemCounts.reserveCapacity(min(256, surfaceToks.count))
                            for t in surfaceToks {
                                surfCounts[t, default: 0] += 1
                                let st = Self.stem(t)
                                stemCounts[st, default: 0] += 1
                            }
                            let tToks = Array(Set(tokenize(extracted.titleText, stem: true)))
                            buf[k] = (surfCounts, stemCounts, tToks, surfaceToks.count)
                        }
                        k += cores
                    }
                }
            }

            var df: [String: Int] = [:]
            df.reserveCapacity(max(64, n * 12))
            for e in entries {
                if let e {
                    for (t, _) in e.termCounts { df[t, default: 0] += 1 }
                }
            }
            for item in tokenized {
                for t in item.stemmed.keys { df[t, default: 0] += 1 }
            }
            let nf = Float(max(1, n))

            var built = Array<CachedEntry?>(repeating: nil, count: m)
            built.withUnsafeMutableBufferPointer { outBuf in
                DispatchQueue.concurrentPerform(iterations: cores) { worker in
                    #if canImport(NaturalLanguage)
                    let emb: NLEmbedding? = systemDim > 0 ? NLEmbedding.wordEmbedding(for: .english) : nil
                    #else
                    let emb: AnyObject? = nil
                    #endif
                    var k = worker
                    while k < m {
                        let idx = toEmbedIndices[k]
                        let p = sortedPaths[idx]
                        guard let note = snapshot.notes[p] else { k += cores; continue }
                        let item = tokenized[k]

                        let scoredTerms: [(String, UInt16, Float)] = item.stemmed.map { (t, c) in
                            let idfVal = log((nf + 1.0) / (Float(df[t] ?? 1) + 1.0)) + 1.0
                            let w = (1.0 + log(Float(c))) * idfVal
                            return (t, UInt16(min(Int(UInt16.max), c)), w)
                        }
                        let top = scoredTerms
                            .sorted { $0.2 > $1.2 }
                            .prefix(maxTopTerms)
                            .map { ($0.0, $0.1) }

                        var vec = [Float]()
                        #if canImport(NaturalLanguage)
                        if let emb, systemDim > 0, !item.surface.isEmpty {
                            var acc = [Float](repeating: 0, count: systemDim)
                            var wsum: Float = 0
                            for (term, count) in item.surface {
                                let rawVec = emb.vector(for: term) ?? emb.vector(for: Self.stem(term))
                                guard let rawVec, rawVec.count == systemDim else { continue }
                                let st = Self.stem(term)
                                let idfVal = log((nf + 1.0) / (Float(df[st] ?? 1) + 1.0)) + 1.0
                                let w = (1.0 + log(Float(count))) * idfVal * idfVal
                                for d in 0..<systemDim {
                                    acc[d] += Float(rawVec[d]) * w
                                }
                                wsum += w
                            }
                            if wsum > 0 {
                                var normSq: Float = 0
                                vDSP_dotpr(acc, 1, acc, 1, &normSq, vDSP_Length(systemDim))
                                if normSq > 1e-12 {
                                    var inv = 1.0 / sqrt(normSq)
                                    vDSP_vsmul(acc, 1, &inv, &acc, 1, vDSP_Length(systemDim))
                                    vec = acc
                                }
                            }
                        }
                        #endif

                        outBuf[k] = CachedEntry(
                            path: p,
                            contentHash: contentHash(note.content),
                            tokenCount: UInt16(min(Int(UInt16.max), item.count)),
                            rawVector: vec,
                            termCounts: Array(top),
                            titleTerms: item.title
                        )
                        k += cores
                    }
                }
            }

            for k in 0..<m {
                if let e = built[k] {
                    entries[toEmbedIndices[k]] = e
                }
            }
        }

        let finalEntries = entries.compactMap { $0 }
        let embeddedCount = finalEntries.reduce(0) { $0 + ($1.rawVector.count == systemDim && systemDim > 0 ? 1 : 0) }
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)

        let cacheChanged = !toEmbedIndices.isEmpty || finalEntries.count != existingByPath.count || !loadedFromCache
        if let cacheURL, cacheChanged {
            writeCache(entries: finalEntries, dim: systemDim, to: cacheURL)
        }

        let stats = SemanticStats(
            noteCount: finalEntries.count,
            embeddedCount: embeddedCount,
            reusedFromCache: reused,
            usedSystemEmbedding: systemDim > 0,
            buildMillis: ms,
            loadedFromCache: loadedFromCache && toEmbedIndices.isEmpty && finalEntries.count == existingByPath.count
        )

        return SemanticIndex(
            entries: finalEntries,
            dim: systemDim,
            useSystemEmbedding: useSystemEmbedding,
            stats: stats
        )
    }

    // MARK: - Related Notes

    /// Return the top conceptually related notes to `path`.
    /// When `excludeDirectLinks` is true, notes already linked from/to `path` (or listed in
    /// `partOf` / `related` fields) are excluded so the list surfaces *new* connections.
    public func relatedNotes(
        to path: String,
        snapshot: VaultSnapshot,
        limit: Int = 8,
        excludeDirectLinks: Bool = true
    ) -> [SemanticHit] {
        guard let srcIdx = pathToIndex[path], limit > 0 else { return [] }
        let n = paths.count
        guard n > 1 else { return [] }

        var excluded: Set<String> = [path]
        if excludeDirectLinks {
            if let note = snapshot.notes[path] {
                for l in note.summary.links {
                    if let resolved = snapshot.resolve(l.target, from: path) {
                        excluded.insert(resolved)
                    }
                }
                for ml in note.summary.markdownLinks {
                    if let resolved = snapshot.resolve(ml, from: path) {
                        excluded.insert(resolved)
                    }
                }
            }
            if let sources = snapshot.backlinks[path] {
                excluded.formUnion(sources)
            }
            for r in snapshot.related(to: path) { excluded.insert(r) }
            for p in snapshot.parents(of: path) { excluded.insert(p) }
            for p in snapshot.parts(of: path) { excluded.insert(p) }
        }

        // Dense cosine scores via Accelerate BLAS (cblas_sgemv)
        var denseScores = [Float](repeating: 0, count: n)
        let srcHasDense = dim > 0 && hasDense[srcIdx]
        if srcHasDense {
            let offset = srcIdx * dim
            centeredVectors.withUnsafeBufferPointer { mat in
                let base = mat.baseAddress!
                let queryPtr = base + offset
                denseScores.withUnsafeMutableBufferPointer { out in
                    vDSP_mmul(
                        base, 1,
                        queryPtr, 1,
                        out.baseAddress!, 1,
                        vDSP_Length(n), 1, vDSP_Length(dim)
                    )
                }
            }
        }

        // Sparse cosine scores via inverted index
        var sparseScores = [Float](repeating: 0, count: n)
        let srcSparse = docSparse[srcIdx]
        for (tid, w) in srcSparse {
            guard let postings = inverted[tid] else { continue }
            for (docIdx, dw) in postings {
                sparseScores[docIdx] += w * dw
            }
        }

        let minThreshold: Float = srcHasDense ? 0.16 : 0.08
        var scored: [(Int, Float)] = []
        scored.reserveCapacity(min(n, 128))

        for i in 0..<n {
            if i == srcIdx { continue }
            let p = paths[i]
            if excluded.contains(p) { continue }
            let tc = tokenCounts[i]
            if tc < 4 { continue }

            let rawScore: Float
            if srcHasDense && hasDense[i] {
                rawScore = 0.78 * max(0, denseScores[i]) + 0.22 * sparseScores[i]
            } else {
                rawScore = sparseScores[i]
            }
            let conf = min(1.0, Float(tc) / 14.0)
            let finalScore = rawScore * (0.65 + 0.35 * conf)
            if finalScore >= minThreshold {
                scored.append((i, finalScore))
            }
        }

        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return paths[$0.0] < paths[$1.0]
        }

        return scored.prefix(limit).map { (idx, sc) in
            SemanticHit(path: paths[idx], score: min(1.0, sc), snippet: "")
        }
    }

    // MARK: - Semantic Search

    /// Search the vault by meaning / concept. Combines mean-centered dense word embeddings
    /// with stemmed TF-IDF lexical matching and title boost, returning ranked hits with
    /// the most relevant prose snippet from each note.
    public func search(
        _ query: String,
        snapshot: VaultSnapshot,
        limit: Int = 40
    ) -> [SemanticHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !paths.isEmpty, limit > 0 else { return [] }

        let surfaceToks = Self.tokenize(trimmed, stem: false)
        let stemmedToks = surfaceToks.map(Self.stem)
        guard !surfaceToks.isEmpty else { return [] }

        let n = paths.count
        let nf = Float(max(1, n))

        var denseScores = [Float](repeating: 0, count: n)
        var queryRawVec = [Float]()
        var hasDenseQuery = false

        #if canImport(NaturalLanguage)
        let wordEmb: NLEmbedding? = (useSystemEmbedding && dim > 0) ? NLEmbedding.wordEmbedding(for: .english) : nil
        if let wordEmb, dim > 0 {
            var acc = [Float](repeating: 0, count: dim)
            var wsum: Float = 0
            for t in surfaceToks {
                let rawVec = wordEmb.vector(for: t) ?? wordEmb.vector(for: Self.stem(t))
                guard let rawVec, rawVec.count == dim else { continue }
                let st = Self.stem(t)
                let idfVal: Float
                if let tid = vocab[st] {
                    idfVal = idf[Int(tid)]
                } else {
                    idfVal = log(nf + 1.0) + 1.0
                }
                let w = idfVal * idfVal
                for d in 0..<dim { acc[d] += Float(rawVec[d]) * w }
                wsum += w
            }
            if wsum > 0 {
                var normSq: Float = 0
                vDSP_dotpr(acc, 1, acc, 1, &normSq, vDSP_Length(dim))
                if normSq > 1e-12 {
                    var inv = 1.0 / sqrt(normSq)
                    vDSP_vsmul(acc, 1, &inv, &acc, 1, vDSP_Length(dim))
                    queryRawVec = acc

                    var centeredQ = [Float](repeating: 0, count: dim)
                    let negMean = meanVector.map { -$0 }
                    vDSP_vadd(acc, 1, negMean, 1, &centeredQ, 1, vDSP_Length(dim))
                    var cNormSq: Float = 0
                    vDSP_dotpr(centeredQ, 1, centeredQ, 1, &cNormSq, vDSP_Length(dim))
                    if cNormSq > 1e-12 {
                        var cInv = 1.0 / sqrt(cNormSq)
                        vDSP_vsmul(centeredQ, 1, &cInv, &centeredQ, 1, vDSP_Length(dim))
                        hasDenseQuery = true
                        centeredVectors.withUnsafeBufferPointer { mat in
                            denseScores.withUnsafeMutableBufferPointer { out in
                                vDSP_mmul(
                                    mat.baseAddress!, 1,
                                    centeredQ, 1,
                                    out.baseAddress!, 1,
                                    vDSP_Length(n), 1, vDSP_Length(dim)
                                )
                            }
                        }
                    }
                }
            }
        }
        #else
        let wordEmb: AnyObject? = nil
        #endif

        var sparseScores = [Float](repeating: 0, count: n)
        var qWeights: [UInt32: Float] = [:]
        let uniqueStemmed = Array(Set(stemmedToks))
        let variants = Self.morphVariants(for: uniqueStemmed, vocab: vocab)
        for st in uniqueStemmed {
            if let tid = vocab[st] {
                qWeights[tid] = max(qWeights[tid] ?? 0, idf[Int(tid)])
            }
            for v in variants[st] ?? [] {
                guard let tid = vocab[v] else { continue }
                qWeights[tid] = max(qWeights[tid] ?? 0, 0.9 * idf[Int(tid)])
            }
        }
        var qSparse = [(UInt32, Float)]()
        var qNormSq: Float = 0
        for (tid, w) in qWeights {
            qSparse.append((tid, w))
            qNormSq += w * w
        }
        if qNormSq > 1e-12 {
            let inv = 1.0 / sqrt(qNormSq)
            for (tid, w) in qSparse {
                let qw = w * inv
                guard let postings = inverted[tid] else { continue }
                for (docIdx, dw) in postings {
                    sparseScores[docIdx] += qw * dw
                }
            }
        }

        let queryTermSet = Set(uniqueStemmed)
        // Query terms (or their morphological relatives) that are rare in the vault carry the topic;
        // notes containing one get a bonus so a distinctive word isn't drowned out by the phrase.
        var informative: [UInt32: Float] = [:]
        var informativeMass: Float = 0
        for (tid, w) in qWeights {
            let dfShare = Float(inverted[tid]?.count ?? 0) / nf
            if dfShare <= 0.03 {
                informative[tid] = w
                informativeMass += w
            }
        }
        let variantSet = Set(variants.values.joined())
        let minThreshold: Float = hasDenseQuery ? 0.15 : 0.05
        var scored: [(Int, Float)] = []
        scored.reserveCapacity(min(n, 128))

        for i in 0..<n {
            let tc = tokenCounts[i]
            if tc == 0 { continue }

            var titleHits = 0
            for tt in titleTerms[i] where queryTermSet.contains(tt) || variantSet.contains(tt) {
                titleHits += 1
            }
            let titleBonus: Float = titleHits > 0
                ? 0.14 * min(1.0, Float(titleHits) / Float(max(1, queryTermSet.count)))
                : 0

            let dense = (hasDenseQuery && hasDense[i]) ? max(0, denseScores[i]) : 0
            let sparse = sparseScores[i]
            var rareBonus: Float = 0
            if informativeMass > 0 {
                var hit: Float = 0
                for (tid, _) in docSparse[i] {
                    if let w = informative[tid] { hit += w }
                }
                rareBonus = 0.16 * min(1.0, hit / informativeMass)
            }

            let base: Float
            if hasDenseQuery && hasDense[i] {
                base = 0.62 * dense + 0.38 * sparse
            } else {
                base = sparse
            }

            let conf = min(1.0, Float(tc) / 10.0)
            let finalScore = (base * (0.72 + 0.28 * conf)) + titleBonus + rareBonus
            if finalScore >= minThreshold {
                scored.append((i, finalScore))
            }
        }

        scored.sort {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return paths[$0.0] < paths[$1.0]
        }

        let top = scored.prefix(limit)
        var vecCache: [String: [Float]?] = [:]
        vecCache.reserveCapacity(256)
        return top.map { (idx, sc) in
            let path = paths[idx]
            let snippet: String
            if let note = snapshot.notes[path] {
                snippet = Self.bestSnippet(
                    in: note.content,
                    queryTerms: queryTermSet,
                    queryRawVec: queryRawVec,
                    wordEmb: wordEmb,
                    vecCache: &vecCache
                )
            } else {
                snippet = ""
            }
            return SemanticHit(path: path, score: min(1.0, sc), snippet: snippet)
        }
    }

    // MARK: - Prose Extraction & Tokenization

    public struct ExtractedProse: Sendable {
        public let titleText: String
        public let weightedText: String
    }

    /// Clean markdown, frontmatter, code blocks, URLs, and HTML into representative prose.
    public static func extractProse(from note: NoteRecord) -> ExtractedProse {
        var headerParts = [note.title]
        if note.name != note.title { headerParts.append(note.name) }
        headerParts.append(contentsOf: note.aliases)
        headerParts.append(contentsOf: note.summary.tags.map { $0.replacingOccurrences(of: "/", with: " ") })
        let titleText = headerParts.joined(separator: " ")

        let headingText = note.summary.headings.prefix(24).map(\.text).joined(separator: " ")
        let body = cleanMarkdownBody(note.content, maxChars: maxBodyChars)

        let weighted = [titleText, titleText, titleText, headingText, headingText, body]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return ExtractedProse(titleText: titleText, weightedText: weighted)
    }

    public static func cleanMarkdownBody(_ raw: String, maxChars: Int = 12_000) -> String {
        let content = stripFrontmatter(raw)
        var out = String()
        out.reserveCapacity(min(content.count, maxChars))
        var inFence = false

        for lineSub in content.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = lineSub.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            if trimmed.hasPrefix("![") || trimmed.hasPrefix("---") || trimmed.hasPrefix("***") { continue }
            if trimmed.hasPrefix("|") && trimmed.contains("---") { continue }
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { continue }

            let cleaned = stripInlineNoise(trimmed)
            if !cleaned.isEmpty {
                if !out.isEmpty { out.append(" ") }
                out.append(cleaned)
                if out.count >= maxChars { break }
            }
        }
        return out
    }

    private static func stripFrontmatter(_ raw: String) -> String {
        guard raw.hasPrefix("---\n") || raw.hasPrefix("---\r\n") else { return raw }
        let start = raw.index(raw.startIndex, offsetBy: 4)
        if let r = raw.range(of: "\n---\n", range: start..<raw.endIndex)
            ?? raw.range(of: "\n---\r\n", range: start..<raw.endIndex) {
            return String(raw[r.upperBound...])
        }
        if raw.hasSuffix("\n---") { return "" }
        return raw
    }

    private static func stripInlineNoise(_ line: String) -> String {
        var s = line
        while s.hasPrefix("#") || s.hasPrefix(">") || s.hasPrefix(" ") {
            s.removeFirst()
        }
        if s.hasPrefix("- [ ] ") || s.hasPrefix("- [x] ") || s.hasPrefix("- [X] ") {
            s.removeFirst(6)
        } else if s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("+ ") {
            s.removeFirst(2)
        }
        if s.isEmpty { return "" }

        var out = String()
        out.reserveCapacity(s.count)
        let chars = Array(s)
        let count = chars.count
        var i = 0
        while i < count {
            let c = chars[i]
            if c == "<" {
                if let end = chars[(i + 1)..<count].firstIndex(of: ">"), end - i < 120 {
                    i = end + 1
                    out.append(" ")
                    continue
                }
            }
            if c == "[" && i + 1 < count && chars[i + 1] == "[" {
                if let close = findDoubleBracket(chars, from: i + 2) {
                    let inner = String(chars[(i + 2)..<close])
                    let display: String
                    if let pipe = inner.lastIndex(of: "|") {
                        display = String(inner[inner.index(after: pipe)...])
                    } else if let hash = inner.firstIndex(of: "#") {
                        display = String(inner[..<hash])
                    } else {
                        display = inner
                    }
                    out.append(display)
                    i = close + 2
                    continue
                }
            }
            if c == "]" && i + 1 < count && chars[i + 1] == "(" {
                if let close = chars[(i + 2)..<count].firstIndex(of: ")") {
                    i = close + 1
                    out.append(" ")
                    continue
                }
            }
            if c == "h" && i + 7 < count && chars[i + 1] == "t" && chars[i + 2] == "t" && chars[i + 3] == "p" {
                let tail = String(chars[i..<min(count, i + 8)])
                if tail.hasPrefix("http://") || tail.hasPrefix("https://") {
                    while i < count && !chars[i].isWhitespace && chars[i] != ")" && chars[i] != "]" {
                        i += 1
                    }
                    continue
                }
            }
            if c != "*" && c != "_" && c != "`" && c != "[" && c != "]" && c != "~" {
                out.append(c)
            }
            i += 1
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    private static func findDoubleBracket(_ chars: [Character], from start: Int) -> Int? {
        var i = start
        let limit = chars.count - 1
        while i < limit {
            if chars[i] == "]" && chars[i + 1] == "]" { return i }
            i += 1
        }
        return nil
    }

    private static func bestSnippet(
        in content: String,
        queryTerms: Set<String>,
        queryRawVec: [Float],
        wordEmb: AnyObject?,
        vecCache: inout [String: [Float]?]
    ) -> String {
        let body = stripFrontmatter(content)
        var bestLine = ""
        var bestScore: Float = -1
        var inFence = false
        var scanned = 0
        var embeddedLines = 0

        #if canImport(NaturalLanguage)
        let emb = wordEmb as? NLEmbedding
        #endif

        for lineSub in body.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = lineSub.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { inFence.toggle(); continue }
            if inFence { continue }
            if trimmed.hasPrefix("![") || trimmed.hasPrefix("---") || trimmed.hasPrefix("|") { continue }
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") { continue }

            let cleaned = stripInlineNoise(trimmed)
            if cleaned.count < 18 { continue }
            scanned += 1
            if scanned > 40 { break }

            let toks = tokenize(cleaned, stem: false)
            if toks.isEmpty { continue }

            var lexicalHits: Float = 0
            for t in toks {
                if queryTerms.contains(stem(t)) { lexicalHits += 1 }
            }
            var score = lexicalHits * 2.0

            #if canImport(NaturalLanguage)
            if let emb, !queryRawVec.isEmpty, embeddedLines < 10 && bestScore < 4.0 {
                embeddedLines += 1
                let dim = queryRawVec.count
                var acc = [Float](repeating: 0, count: dim)
                var count = 0
                for t in toks.prefix(14) {
                    let cached: [Float]?
                    if let entry = vecCache[t] {
                        cached = entry
                    } else if let raw = emb.vector(for: t) ?? emb.vector(for: stem(t)), raw.count == dim {
                        let fv = raw.map(Float.init)
                        vecCache[t] = fv
                        cached = fv
                    } else {
                        vecCache[t] = nil
                        cached = nil
                    }
                    if let fv = cached {
                        vDSP_vadd(acc, 1, fv, 1, &acc, 1, vDSP_Length(dim))
                        count += 1
                    }
                }
                if count > 0 {
                    var normSq: Float = 0
                    vDSP_dotpr(acc, 1, acc, 1, &normSq, vDSP_Length(dim))
                    if normSq > 1e-12 {
                        var dot: Float = 0
                        vDSP_dotpr(acc, 1, queryRawVec, 1, &dot, vDSP_Length(dim))
                        score += max(0, dot / sqrt(normSq))
                    }
                }
            }
            #endif

            if score > bestScore {
                bestScore = score
                bestLine = cleaned
                if bestScore >= 6.0 { break }
            }
        }

        if bestLine.count > 140 {
            let cut = bestLine.index(bestLine.startIndex, offsetBy: 137)
            return String(bestLine[..<cut]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return bestLine
    }

    public static func tokenize(_ text: String, stem applyStem: Bool = false) -> [String] {
        var out: [String] = []
        out.reserveCapacity(min(512, text.count / 5))
        var cur = ""
        cur.reserveCapacity(16)
        var hasLetter = false

        @inline(__always)
        func flush() {
            if cur.count >= 3 && hasLetter && !stopwords.contains(cur) {
                out.append(applyStem ? stem(cur) : cur)
            }
            cur.removeAll(keepingCapacity: true)
            hasLetter = false
        }

        for scalar in text.lowercased().unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 0xC0 && CharacterSet.letters.contains(scalar)) {
                cur.unicodeScalars.append(scalar)
                hasLetter = true
            } else if scalar.value >= 48 && scalar.value <= 57 {
                cur.unicodeScalars.append(scalar)
            } else if !cur.isEmpty {
                flush()
            }
        }
        if !cur.isEmpty { flush() }
        return out
    }

    /// Derivational relatives of query terms that occur in the vault vocabulary, so a search for
    /// "sycophantic" also matches notes about "sycophancy".
    static func morphVariants(for terms: [String], vocab: [String: UInt32]) -> [String: [String]] {
        let keys = Array(vocab.keys)
        var out: [String: [String]] = [:]
        for t in terms {
            guard t.count >= 6 else { continue }
            let ta = Array(t.utf8)
            var found: [String] = []
            for k in keys where k != t && k.count >= 6 {
                let ka = Array(k.utf8)
                var same = 0
                let lim = min(ta.count, ka.count)
                while same < lim && ta[same] == ka[same] { same += 1 }
                let shorter = min(ta.count, ka.count)
                if same >= 6 && shorter - same <= 2 && abs(ta.count - ka.count) <= 4 {
                    found.append(k)
                }
            }
            if !found.isEmpty { out[t] = found }
        }
        return out
    }

    /// Lightweight, predictable English suffix normalizer for lexical & OOV matching.
    public static func stem(_ word: String) -> String {
        guard word.count >= 5 else { return word }
        if word.hasSuffix("ies") && word.count >= 6 { return String(word.dropLast(3)) + "y" }
        if word.hasSuffix("ing") && word.count >= 6 { return String(word.dropLast(3)) }
        if word.hasSuffix("ed") && word.count >= 5 { return String(word.dropLast(2)) }
        if word.hasSuffix("es") && word.count >= 5 && !word.hasSuffix("ees") { return String(word.dropLast(2)) }
        if word.hasSuffix("s") && !word.hasSuffix("ss") && !word.hasSuffix("us") && !word.hasSuffix("is") {
            return String(word.dropLast())
        }
        if word.hasSuffix("ly") && word.count >= 6 { return String(word.dropLast(2)) }
        return word
    }

    /// Fast 64-bit FNV-1a content hash for cache invalidation.
    public static func contentHash(_ s: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 {
            h ^= UInt64(b)
            h &*= 1099511628211
        }
        return h
    }

    private static let stopwords: Set<String> = [
        "the", "and", "for", "that", "with", "this", "from", "have", "are", "was", "were",
        "will", "would", "could", "should", "into", "about", "your", "their", "there", "they",
        "them", "then", "than", "when", "what", "where", "which", "while", "been", "being",
        "just", "like", "more", "most", "some", "such", "only", "also", "very", "much", "many",
        "even", "still", "over", "after", "before", "between", "through", "under", "again",
        "further", "once", "here", "both", "each", "other", "does", "doing", "done", "make",
        "made", "because", "until", "against", "during", "without", "within", "along", "not",
        "but", "you", "all", "can", "her", "his", "one", "our", "out", "who", "how", "its",
        "may", "now", "way", "any", "new", "has", "had", "she", "him", "did", "get", "got",
        "too", "use", "used", "using", "via", "etc", "www", "com", "org", "net", "http", "https", "why", "dont", "cant", "wont", "didnt", "isnt", "arent", "really", "actually", "thing", "things"
    ]

    // MARK: - Binary Disk Cache

    private static func writeCache(entries: [CachedEntry], dim: Int, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var data = Data()
        data.reserveCapacity(entries.count * (dim * 4 + 256))
        data.append(contentsOf: cacheMagic)
        appendUInt32(&data, cacheVersion)
        appendUInt32(&data, UInt32(dim))
        appendUInt32(&data, UInt32(entries.count))

        for e in entries {
            appendString(&data, e.path)
            appendUInt64(&data, e.contentHash)
            appendUInt16(&data, e.tokenCount)
            if dim > 0 && e.rawVector.count == dim {
                data.append(1)
                e.rawVector.withUnsafeBytes { data.append(contentsOf: $0) }
            } else {
                data.append(0)
            }
            appendUInt16(&data, UInt16(min(Int(UInt16.max), e.termCounts.count)))
            for (t, c) in e.termCounts.prefix(Int(UInt16.max)) {
                appendString(&data, t)
                appendUInt16(&data, c)
            }
            appendUInt16(&data, UInt16(min(Int(UInt16.max), e.titleTerms.count)))
            for t in e.titleTerms.prefix(Int(UInt16.max)) {
                appendString(&data, t)
            }
        }

        try? data.write(to: url, options: .atomic)
    }

    private static func readCache(from url: URL) -> (dim: Int, entries: [CachedEntry])? {
        guard let data = try? Data(contentsOf: url), data.count >= 20 else { return nil }
        var offset = 0
        guard Array(data[0..<8]) == cacheMagic else { return nil }
        offset = 8
        guard let ver = readUInt32(data, &offset), ver == cacheVersion,
              let dimU32 = readUInt32(data, &offset),
              let countU32 = readUInt32(data, &offset) else { return nil }
        let dim = Int(dimU32)
        let count = Int(countU32)
        guard dim >= 0 && dim <= 4096 && count >= 0 && count <= 500_000 else { return nil }

        var entries = [CachedEntry]()
        entries.reserveCapacity(count)

        for _ in 0..<count {
            guard let path = readString(data, &offset),
                  let hash = readUInt64(data, &offset),
                  let tCount = readUInt16(data, &offset),
                  offset < data.count else { return nil }
            let hasVec = data[offset]
            offset += 1
            var rawVec = [Float]()
            if hasVec == 1 {
                let byteCount = dim * MemoryLayout<Float>.size
                guard offset + byteCount <= data.count else { return nil }
                rawVec = [Float](repeating: 0, count: dim)
                _ = rawVec.withUnsafeMutableBytes { dst in
                    data.copyBytes(to: dst, from: offset..<(offset + byteCount))
                }
                offset += byteCount
            }
            guard let termCount = readUInt16(data, &offset) else { return nil }
            var terms = [(String, UInt16)]()
            terms.reserveCapacity(Int(termCount))
            for _ in 0..<termCount {
                guard let t = readString(data, &offset),
                      let c = readUInt16(data, &offset) else { return nil }
                terms.append((t, c))
            }
            guard let titleCount = readUInt16(data, &offset) else { return nil }
            var titles = [String]()
            titles.reserveCapacity(Int(titleCount))
            for _ in 0..<titleCount {
                guard let t = readString(data, &offset) else { return nil }
                titles.append(t)
            }
            entries.append(CachedEntry(
                path: path,
                contentHash: hash,
                tokenCount: tCount,
                rawVector: rawVec,
                termCounts: terms,
                titleTerms: titles
            ))
        }
        return (dim, entries)
    }

    private static func appendUInt16(_ d: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func appendUInt32(_ d: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func appendUInt64(_ d: inout Data, _ v: UInt64) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
    }

    private static func appendString(_ d: inout Data, _ s: String) {
        let utf8 = Array(s.utf8)
        appendUInt32(&d, UInt32(utf8.count))
        d.append(contentsOf: utf8)
    }

    private static func readUInt16(_ d: Data, _ offset: inout Int) -> UInt16? {
        guard offset + 2 <= d.count else { return nil }
        var v: UInt16 = 0
        _ = withUnsafeMutableBytes(of: &v) { d.copyBytes(to: $0, from: offset..<(offset + 2)) }
        offset += 2
        return UInt16(littleEndian: v)
    }

    private static func readUInt32(_ d: Data, _ offset: inout Int) -> UInt32? {
        guard offset + 4 <= d.count else { return nil }
        var v: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &v) { d.copyBytes(to: $0, from: offset..<(offset + 4)) }
        offset += 4
        return UInt32(littleEndian: v)
    }

    private static func readUInt64(_ d: Data, _ offset: inout Int) -> UInt64? {
        guard offset + 8 <= d.count else { return nil }
        var v: UInt64 = 0
        _ = withUnsafeMutableBytes(of: &v) { d.copyBytes(to: $0, from: offset..<(offset + 8)) }
        offset += 8
        return UInt64(littleEndian: v)
    }

    private static func readString(_ d: Data, _ offset: inout Int) -> String? {
        guard let lenU32 = readUInt32(d, &offset) else { return nil }
        let len = Int(lenU32)
        guard len >= 0 && offset + len <= d.count else { return nil }
        let sub = d[offset..<(offset + len)]
        offset += len
        return String(decoding: sub, as: UTF8.self)
    }
}
