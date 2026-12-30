import XCTest
@testable import OnyxCore

final class SemanticIndexTests: XCTestCase {

    private func makeVault(_ files: [String: String]) throws -> (URL, VaultSnapshot) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("onyx-sem-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (rel, body) in files {
            let u = dir.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try body.write(to: u, atomically: true, encoding: .utf8)
        }
        return (dir, VaultSnapshot.scan(root: dir))
    }

    func testCleanMarkdownBodyStripsNoiseAndKeepsProse() {
        let raw = """
        ---
        title: Durable Notes
        tags: [writing, software]
        ---
        # Heading One

        Read [[Plain Text|plain text files]] and [Onyx docs](https://example.com/docs) today.
        Visit https://example.com/raw-link for more.
        <div class="note">Kept inner text</div>

        ```swift
        let hiddenCodeIdentifier = 42
        ```

        Final **bold** paragraph.
        """
        let cleaned = SemanticIndex.cleanMarkdownBody(raw)
        XCTAssertTrue(cleaned.contains("Heading One"))
        XCTAssertTrue(cleaned.contains("plain text files"))
        XCTAssertTrue(cleaned.contains("Onyx docs"))
        XCTAssertTrue(cleaned.contains("Kept inner text"))
        XCTAssertTrue(cleaned.contains("Final bold paragraph."))
        XCTAssertFalse(cleaned.contains("title: Durable Notes"))
        XCTAssertFalse(cleaned.contains("hiddenCodeIdentifier"))
        XCTAssertFalse(cleaned.contains("https://example.com"))
        XCTAssertFalse(cleaned.contains("<div"))
    }

    func testTokenizeAndStem() {
        let toks = SemanticIndex.tokenize("The running chatbots are singing melodies in 2026!", stem: true)
        XCTAssertFalse(toks.contains("the"))
        XCTAssertFalse(toks.contains("are"))
        XCTAssertFalse(toks.contains("2026"))
        XCTAssertTrue(toks.contains("chatbot"))
        XCTAssertTrue(toks.contains("melody"))
    }

    func testRelatedNotesExcludesSelfAndDirectLinks() throws {
        let (dir, snap) = try makeVault([
            "Music Theory.md": """
            # Music Theory
            Harmony, chords, major scales, minor scales, counterpoint, and melodic intervals.
            See also [[Chords]].
            """,
            "Chords.md": """
            # Chords
            Triads, seventh chords, inversions, harmony, scales, and voice leading in music theory.
            """,
            "Scales and Modes.md": """
            # Scales and Modes
            Dorian, Phrygian, Lydian, major scales, minor scales, harmony, intervals, and melodic structure.
            """,
            "Sourdough Bread.md": """
            # Sourdough Bread
            Flour, water, salt, natural fermentation, baking temperature, crust, and crumb structure.
            """,
            "Backlinker.md": """
            # Backlinker
            Harmony, scales, and chords referencing [[Music Theory]] directly.
            """
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        let idx = SemanticIndex.build(snapshot: snap)
        let related = idx.relatedNotes(to: "Music Theory.md", snapshot: snap, limit: 5, excludeDirectLinks: true)
        let paths = related.map(\.path)

        XCTAssertFalse(paths.contains("Music Theory.md"), "Must exclude self")
        XCTAssertFalse(paths.contains("Chords.md"), "Must exclude outgoing wikilink")
        XCTAssertFalse(paths.contains("Backlinker.md"), "Must exclude incoming backlink")
        XCTAssertEqual(paths.first, "Scales and Modes.md", "Unlinked music note should rank first")

        let includingLinks = idx.relatedNotes(to: "Music Theory.md", snapshot: snap, limit: 5, excludeDirectLinks: false)
        XCTAssertTrue(includingLinks.map(\.path).contains("Chords.md"))
    }

    func testSemanticSearchRanksConceptuallyAndExtractsSnippet() throws {
        let (dir, snap) = try makeVault([
            "Baking.md": """
            # Sourdough Starter
            Feed the wild yeast starter with organic wheat flour and warm water before baking a crusty loaf.
            """,
            "Networking.md": """
            # HTTP Clients
            Connection pooling, TLS handshakes, retry backoff, and keep-alive sockets in Python libraries.
            """,
            "Astronomy.md": """
            # Deep Sky Observation
            Telescopes gather starlight from distant galaxies, nebulae, and planetary clusters at night.
            """
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        let idx = SemanticIndex.build(snapshot: snap)
        // Conceptual query without exact title words
        let hits = idx.search("stargazing planets cosmos", snapshot: snap, limit: 5)
        XCTAssertEqual(hits.first?.path, "Astronomy.md")
        XCTAssertFalse(hits.first?.snippet.isEmpty ?? true)

        // Proper-noun / domain query
        let pyHits = idx.search("python tls sockets", snapshot: snap, limit: 5)
        XCTAssertEqual(pyHits.first?.path, "Networking.md")
        XCTAssertTrue(pyHits.first?.snippet.lowercased().contains("tls") ?? false)
    }

    func testFallbackWithoutSystemEmbeddingStillWorks() throws {
        let (dir, snap) = try makeVault([
            "Alpha.md": "Quantum entanglement and photon polarization experiments in physics laboratories.",
            "Beta.md": "Photon polarization and quantum mechanics measurement in optical physics.",
            "Gamma.md": "Gardening tomatoes, basil, compost soil, and summer watering schedules."
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        let idx = SemanticIndex.build(snapshot: snap, useSystemEmbedding: false)
        XCTAssertFalse(idx.stats.usedSystemEmbedding)
        XCTAssertEqual(idx.dim, 0)

        let related = idx.relatedNotes(to: "Alpha.md", snapshot: snap, limit: 5)
        XCTAssertEqual(related.first?.path, "Beta.md")

        let hits = idx.search("tomatoes basil compost", snapshot: snap, limit: 5)
        XCTAssertEqual(hits.first?.path, "Gamma.md")
    }

    func testBinaryCacheSaveLoadInvalidationAndCorruptionRecovery() throws {
        let (dir, snap1) = try makeVault([
            "One.md": "Philosophy of plain text files, durability, and portable personal archives.",
            "Two.md": "Markdown editors, typography, sidenotes, and quiet reading environments."
        ])
        defer { try? FileManager.default.removeItem(at: dir) }

        let cacheURL = dir.appendingPathComponent("cache/semantic-test.bin")

        // Cold build writes cache
        let idx1 = SemanticIndex.build(snapshot: snap1, cacheURL: cacheURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))
        XCTAssertFalse(idx1.stats.loadedFromCache)
        XCTAssertEqual(idx1.stats.reusedFromCache, 0)

        // Warm load reuses 100% from cache
        let idx2 = SemanticIndex.build(snapshot: snap1, cacheURL: cacheURL)
        XCTAssertTrue(idx2.stats.loadedFromCache)
        XCTAssertEqual(idx2.stats.reusedFromCache, 2)

        // Edit one note, add one note, delete one note -> incremental update
        try "Completely rewritten note about ocean sailing, compasses, and wind navigation."
            .write(to: dir.appendingPathComponent("One.md"), atomically: true, encoding: .utf8)
        try "Coastal navigation, charts, tides, and maritime sailing routes."
            .write(to: dir.appendingPathComponent("Three.md"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("Two.md"))

        let snap2 = VaultSnapshot.scan(root: dir)
        let idx3 = idx2.updating(snapshot: snap2, cacheURL: cacheURL)
        XCTAssertEqual(idx3.paths.sorted(), ["One.md", "Three.md"])
        XCTAssertEqual(idx3.stats.reusedFromCache, 0)
        let rel = idx3.relatedNotes(to: "One.md", snapshot: snap2, limit: 5)
        XCTAssertEqual(rel.first?.path, "Three.md")

        // Corrupted cache file is safely ignored and rebuilt
        try Data("CORRUPT_GARBAGE".utf8).write(to: cacheURL)
        let idx4 = SemanticIndex.build(snapshot: snap2, cacheURL: cacheURL)
        XCTAssertEqual(idx4.stats.noteCount, 2)
        XCTAssertFalse(idx4.stats.loadedFromCache)
    }
}
