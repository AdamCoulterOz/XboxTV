import Foundation
import Observation
import SwiftUI

enum HomeShelfLayout {
    static let horizontalInset: CGFloat = 20
    static let squareCardSize = CGSize(width: 328, height: 328)
}

@MainActor
@Observable
final class HomeLibraryModel {
    private(set) var sections: [GameShelf] = []

    @ObservationIgnored private var didStartLoading = false

    private let service = XboxCatalogService()
    private let snapshotStore = HomeSnapshotStore()
    private let diagnosticsStore = HomeDiagnosticsStore()
    private let mruCaptureCleanup = MRUCaptureCleanup()

    func load() async {
        guard didStartLoading == false else { return }
        didStartLoading = true
        await mruCaptureCleanup.removeCapturedPayloads()

        var cachedSections: [GameShelf] = []
        if let cached = await snapshotStore.load(), cached.isEmpty == false {
            cachedSections = cached
            applySections(cached)
        }

        var liveSections: [GameShelf] = []
        do {
            let updates = await service.homeSectionUpdates()
            for try await shelf in updates {
                liveSections.upsert(shelf)
                let mergedSections = merge(liveSections: liveSections, fallbackSections: cachedSections)
                if shouldApply(liveSections: mergedSections, over: cachedSections) {
                    applySections(mergedSections)
                }
            }

            let mergedSections = merge(liveSections: liveSections, fallbackSections: cachedSections)
            guard mergedSections.isEmpty == false else {
                await diagnosticsStore.save(.emptySuccess)
                return
            }

            if shouldApply(liveSections: mergedSections, over: cachedSections) {
                applySections(mergedSections)
                await snapshotStore.save(mergedSections)
                await diagnosticsStore.save(.success(shelves: mergedSections))
            } else {
                await diagnosticsStore.save(.keptCache(rejectedShelves: mergedSections, cachedShelves: cachedSections))
            }
        } catch {
            await diagnosticsStore.save(.failure(error: error, currentShelves: sections))
        }
    }

    private func applySections(_ nextSections: [GameShelf]) {
        guard nextSections != sections else { return }
        sections = nextSections
    }

    private func merge(liveSections: [GameShelf], fallbackSections: [GameShelf]) -> [GameShelf] {
        guard fallbackSections.isEmpty == false else {
            return liveSections
        }

        let liveByID = Dictionary(liveSections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let cachedIDs = Set(fallbackSections.map(\.id))
        let overlaidShelves = fallbackSections.map { cachedShelf in
            guard let liveShelf = liveByID[cachedShelf.id] else {
                return cachedShelf
            }
            return shouldReplace(cachedShelf: cachedShelf, liveShelf: liveShelf) ? liveShelf : cachedShelf
        }
        let newLiveShelves = liveSections.filter { shelf in
            cachedIDs.contains(shelf.id) == false && HomeShelfQuality.isCompleteForSnapshot(shelf)
        }
        return overlaidShelves + newLiveShelves
    }

    private func shouldReplace(cachedShelf: GameShelf, liveShelf: GameShelf) -> Bool {
        guard cachedShelf.items.isEmpty == false else { return liveShelf.items.isEmpty == false }
        guard liveShelf.items.isEmpty == false else { return false }

        let liveArtworkCount = liveShelf.items.filter { $0.primaryArtworkURL != nil }.count
        guard liveArtworkCount == liveShelf.items.count else { return false }
        if liveShelf.showsCaption && cachedShelf.items.allSatisfy(\.variants.isEmpty) {
            return true
        }

        let cachedVariantCount = cachedShelf.items.reduce(0) { $0 + max($1.variants.count, 1) }
        let liveVariantCount = liveShelf.items.reduce(0) { $0 + max($1.variants.count, 1) }
        if liveVariantCount >= cachedVariantCount {
            return true
        }

        return liveShelf.items.count >= cachedShelf.items.count
    }

    private func shouldApply(liveSections: [GameShelf], over cachedSections: [GameShelf]) -> Bool {
        guard cachedSections.isEmpty == false else { return true }
        let cachedBrowseShelves = cachedSections.filter { $0.showsCaption }.count
        let liveBrowseShelves = liveSections.filter { $0.showsCaption }.count
        guard cachedBrowseShelves > 0 else { return true }
        return liveBrowseShelves > 0
    }
}

private extension Array where Element == GameShelf {
    mutating func upsert(_ shelf: GameShelf) {
        if let index = firstIndex(where: { $0.id == shelf.id }) {
            self[index] = shelf
        } else {
            append(shelf)
        }
    }
}

private extension Array where Element == CatalogProduct {
    func deduplicatedByProductID() -> [CatalogProduct] {
        var seen = Set<String>()
        return filter { product in
            seen.insert(product.productID).inserted
        }
    }
}

private extension Array where Element == GameEditionReference {
    func deduplicatedByEditionID() -> [GameEditionReference] {
        var seen = Set<String>()
        return filter { edition in
            seen.insert(edition.productID).inserted
        }
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private actor HomeSnapshotStore {
    private let fileURL: URL

    init() {
        fileURL = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "home-sections.json")
    }

    func load() async -> [GameShelf]? {
        do {
            let data = try Data(contentsOf: fileURL)
            let snapshot = try JSONDecoder().decode([HomeSnapshotShelf].self, from: data)
            let shelves = snapshot.map(\.gameShelf).filter(HomeShelfQuality.isCompleteForSnapshot)
            let artworkCount = shelves.flatMap(\.items).filter { $0.primaryArtworkURL != nil }.count
            guard artworkCount > 0 else { return nil }
            try repairSnapshotIfNeeded(
                shelves: shelves,
                originalCount: snapshot.count,
                hasLegacyCardIDs: snapshot.contains(where: \.hasLegacyCardIDs)
            )
            return shelves
        } catch {
            return loadLegacyJumpBackIn()
        }
    }

    func save(_ shelves: [GameShelf]) async {
        do {
            let artworkCount = shelves.flatMap(\.items).filter { $0.primaryArtworkURL != nil }.count
            guard artworkCount > 0 else { return }
            let snapshot = shelves.map(HomeSnapshotShelf.init)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
        }
    }

    private func loadLegacyJumpBackIn() -> [GameShelf]? {
        let legacyURL = fileURL.deletingLastPathComponent().appending(path: "jump-back-in.json")
        do {
            let data = try Data(contentsOf: legacyURL)
            let cards = try JSONDecoder().decode([LegacyJumpBackInCard].self, from: data).map(\.gameCard)
            guard cards.contains(where: { $0.primaryArtworkURL != nil }) else { return nil }
            return [XboxCatalogService.jumpBackInShelf(items: cards)]
        } catch {
            return nil
        }
    }

    private func repairSnapshotIfNeeded(
        shelves: [GameShelf],
        originalCount: Int,
        hasLegacyCardIDs: Bool
    ) throws {
        guard shelves.count != originalCount || hasLegacyCardIDs else { return }
        guard shelves.isEmpty == false else { return }
        let snapshot = shelves.map(HomeSnapshotShelf.init)
        let data = try JSONEncoder().encode(snapshot)
        try data.write(to: fileURL, options: [.atomic])
    }
}

private enum HomeShelfQuality {
    static func isCompleteForSnapshot(_ shelf: GameShelf) -> Bool {
        guard shelf.items.isEmpty == false else { return false }
        let artworkCount = shelf.items.filter { $0.primaryArtworkURL != nil }.count
        guard artworkCount == shelf.items.count else { return false }

        guard shelf.showsCaption else {
            return true
        }

        return shelf.items.count >= 6
    }
}

private actor HomeDiagnosticsStore {
    private let fileURL: URL

    init() {
        fileURL = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "home-diagnostics.json")
    }

    func save(_ event: HomeDiagnosticsEvent) async {
        do {
            let data = try JSONEncoder().encode(event)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
        }
    }
}

private actor MRUCaptureCleanup {
    private let payloadURL: URL
    private let schemaURL: URL

    init() {
        let directory = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
        payloadURL = directory.appending(path: "mru-payload.json")
        schemaURL = directory.appending(path: "mru-schema.json")
    }

    func removeCapturedPayloads() async {
        try? FileManager.default.removeItem(at: payloadURL)
        try? FileManager.default.removeItem(at: schemaURL)
    }
}

private struct HomeDiagnosticsEvent: Encodable {
    let status: String
    let error: String?
    let shelves: [ShelfSummary]

    static var emptySuccess: HomeDiagnosticsEvent {
        HomeDiagnosticsEvent(status: "success-empty", error: nil, shelves: [])
    }

    static func success(shelves: [GameShelf]) -> HomeDiagnosticsEvent {
        HomeDiagnosticsEvent(status: "success", error: nil, shelves: shelves.map(ShelfSummary.init))
    }

    static func failure(error: Error, currentShelves: [GameShelf]) -> HomeDiagnosticsEvent {
        HomeDiagnosticsEvent(
            status: "failure",
            error: String(describing: error),
            shelves: currentShelves.map(ShelfSummary.init)
        )
    }

    static func keptCache(rejectedShelves: [GameShelf], cachedShelves: [GameShelf]) -> HomeDiagnosticsEvent {
        HomeDiagnosticsEvent(
            status: "kept-cache",
            error: "Rejected live refresh with \(rejectedShelves.filter { $0.showsCaption }.count) browse shelves over cached \(cachedShelves.filter { $0.showsCaption }.count)",
            shelves: cachedShelves.map(ShelfSummary.init)
        )
    }

    struct ShelfSummary: Encodable {
        let title: String
        let items: Int
        let artworkItems: Int
        let firstTileURL: URL?
        let firstPosterURL: URL?

        init(shelf: GameShelf) {
            title = shelf.title
            items = shelf.items.count
            artworkItems = shelf.items.filter { $0.primaryArtworkURL != nil }.count
            firstTileURL = shelf.items.first?.tileURL
            firstPosterURL = shelf.items.first?.posterURL
        }
    }
}

private struct HomeSnapshotShelf: Codable {
    let title: String
    let cardWidth: Double
    let cardHeight: Double
    let spacing: Double
    let showsArtworkText: Bool
    let showsCaption: Bool
    let items: [HomeSnapshotCard]

    init(shelf: GameShelf) {
        title = shelf.title
        cardWidth = shelf.cardSize.width
        cardHeight = shelf.cardSize.height
        spacing = shelf.spacing
        showsArtworkText = shelf.showsArtworkText
        showsCaption = shelf.showsCaption
        items = shelf.items.map(HomeSnapshotCard.init)
    }

    var gameShelf: GameShelf {
        GameShelf(
            title: title,
            cardSize: showsCaption ? HomeShelfLayout.squareCardSize : CGSize(width: cardWidth, height: cardHeight),
            spacing: spacing,
            showsArtworkText: showsArtworkText,
            showsCaption: showsCaption,
            items: items.enumerated().map { index, item in
                item.gameCard(fallbackIdentity: "\(title)|\(index)")
            }
        )
    }

    var hasLegacyCardIDs: Bool {
        items.contains { $0.id == nil }
    }
}

private struct HomeSnapshotCard: Codable {
    let id: String?
    let title: String
    let eyebrow: String
    let lastPlayedAt: String?
    let tileURL: URL?
    let posterURL: URL?
    let backgroundURL: URL?
    let shortDescription: String?
    let publisherName: String?
    let developerName: String?
    let releaseDate: String?
    let platforms: [String]?
    let variants: [GameCardVariant]?
    let editionReferences: [GameEditionReference]?

    init(card: GameCard) {
        id = card.id
        title = card.title
        eyebrow = card.eyebrow
        lastPlayedAt = card.lastPlayedAt
        tileURL = card.tileURL
        posterURL = card.posterURL
        backgroundURL = card.backgroundURL
        shortDescription = card.shortDescription
        publisherName = card.publisherName
        developerName = card.developerName
        releaseDate = card.releaseDate
        platforms = card.platforms
        variants = card.variants
        editionReferences = card.editionReferences
    }

    func gameCard(fallbackIdentity: String) -> GameCard {
        GameCard(
            id: id ?? fallbackIdentity,
            title: title,
            eyebrow: eyebrow,
            lastPlayedAt: lastPlayedAt,
            tileURL: tileURL,
            posterURL: posterURL,
            backgroundURL: backgroundURL,
            colors: [.gray],
            shortDescription: shortDescription,
            publisherName: publisherName,
            developerName: developerName,
            releaseDate: releaseDate,
            platforms: platforms ?? [],
            variants: variants ?? [],
            editionReferences: editionReferences ?? []
        )
    }
}

private struct LegacyJumpBackInCard: Decodable {
    let title: String
    let eyebrow: String?
    let posterURL: URL?

    var gameCard: GameCard {
        GameCard(
            id: "legacy-jump-back-in|\(title)|\(posterURL?.absoluteString ?? "")",
            title: title,
            eyebrow: eyebrow ?? "Resume",
            lastPlayedAt: nil,
            tileURL: nil,
            posterURL: posterURL,
            backgroundURL: nil,
            colors: [.gray],
            shortDescription: nil,
            publisherName: nil,
            developerName: nil,
            releaseDate: nil,
            platforms: [],
            variants: [],
            editionReferences: []
        )
    }
}

actor XboxCatalogService {
    private static let categoryRowLimit = 12
    fileprivate static let categoryProductLimit = 24

    private let auth = MicrosoftDeviceAuthService()

    func homeSectionUpdates() -> AsyncThrowingStream<GameShelf, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let credentials = try await auth.refreshXCloudCredentials()

                    if let resolvedJumpBackIn = try? await jumpBackInCards(credentials: credentials),
                       resolvedJumpBackIn.isEmpty == false {
                        continuation.yield(Self.jumpBackInShelf(items: resolvedJumpBackIn))
                    }

                    let categoryUpdates = try await categoryShelfUpdates(authorizationToken: credentials.gsToken)
                    for try await categoryShelf in categoryUpdates {
                        continuation.yield(categoryShelf)
                    }

                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func backgroundArtworkURL(for card: GameCard, credentials: XCloudCredentials) async -> URL? {
        let productIDs = card.variants
            .map(\.productID)
            .filter { $0.nonEmptyTrimmed != nil }
        guard productIDs.isEmpty == false else { return nil }
        guard let products = try? await hydrateProducts(productIDs: productIDs, authorizationToken: credentials.gsToken) else {
            return nil
        }
        return products.first(where: { $0.backgroundURL != nil })?.backgroundURL
    }

    private func jumpBackInCards(credentials: XCloudCredentials) async throws -> [GameCard] {
        let mru = try await loadMRU(credentials: credentials)
        let productIDs = mru.compactMap(\.details?.productID)
        let catalog = try await hydrateProducts(productIDs: productIDs, authorizationToken: credentials.gsToken)
        let byProductID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.productID, $0) })

        return mru.compactMap { title in
            guard let productID = title.details?.productID else { return nil }
            let product = byProductID[productID]
            let name = product?.title ?? title.details?.name ?? productID
            return GameCard(
                id: "jump-back-in|\(productID)",
                title: name,
                eyebrow: "Resume",
                lastPlayedAt: title.titleHistory?.lastTimePlayed,
                tileURL: product?.tileURL,
                posterURL: product?.posterURL,
                backgroundURL: product?.backgroundURL,
                colors: [.green, .cyan, .blue],
                shortDescription: product?.shortDescription,
                publisherName: product?.publisherName,
                developerName: product?.developerName,
                releaseDate: product?.releaseDate,
                platforms: product?.availablePlatforms ?? [],
                variants: product.map { [$0.gameCardVariant] } ?? [],
                editionReferences: product?.editionReferences ?? []
            )
        }
    }

    private func categoryShelfUpdates(authorizationToken: String) async throws -> AsyncThrowingStream<GameShelf, Error> {
        let discovery = try await discoverSiglRows()
        let rows = Array(orderedVisibleRows(from: discovery).prefix(Self.categoryRowLimit))

        return AsyncThrowingStream { continuation in
            let task = Task {
                let rowProductIDs = await fetchVisibleRowProductIDs(rows: rows)
                var nextIndex = 0
                var pending: [Int: GameShelf] = [:]

                await withTaskGroup(of: IndexedShelf?.self) { group in
                    for (index, rowProductIDs) in rowProductIDs.enumerated() {
                        group.addTask {
                            await self.hydrateShelf(
                                index: index,
                                row: rowProductIDs.row,
                                productIDs: rowProductIDs.productIDs,
                                authorizationToken: authorizationToken
                            )
                        }
                    }

                    for await indexedShelf in group {
                        guard let indexedShelf else { continue }
                        pending[indexedShelf.index] = indexedShelf.shelf

                        while let readyShelf = pending.removeValue(forKey: nextIndex) {
                            continuation.yield(readyShelf)
                            nextIndex += 1
                        }
                    }
                }

                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func fetchVisibleRowProductIDs(rows: [SiglRow]) async -> [RowProductIDs] {
        await withTaskGroup(of: IndexedRowProductIDs?.self) { group in
            for (index, row) in rows.enumerated() {
                group.addTask {
                    guard let productIDs = try? await self.fetchSiglProductIDs(siglID: row.siglID) else {
                        return nil
                    }
                    let capped = Array(productIDs.prefix(Self.categoryProductLimit))
                    guard capped.isEmpty == false else { return nil }
                    return IndexedRowProductIDs(index: index, row: row, productIDs: capped)
                }
            }

            var indexedRows: [IndexedRowProductIDs] = []
            for await indexedRow in group {
                if let indexedRow {
                    indexedRows.append(indexedRow)
                }
            }

            return indexedRows
                .sorted { $0.index < $1.index }
                .map { RowProductIDs(row: $0.row, productIDs: $0.productIDs) }
        }
    }

    private func hydrateShelf(
        index: Int,
        row: SiglRow,
        productIDs: [String],
        authorizationToken: String
    ) async -> IndexedShelf? {
        guard let products = try? await hydrateProducts(productIDs: productIDs, authorizationToken: authorizationToken) else {
            return nil
        }

        let byProductID = Dictionary(uniqueKeysWithValues: products.map { ($0.productID, $0) })
        let orderedProducts = productIDs.compactMap { byProductID[$0] }
        let cards = Self.groupedCards(from: orderedProducts, row: row)

        guard cards.isEmpty == false else { return nil }
        return IndexedShelf(index: index, shelf: Self.squareShelf(title: row.label, items: cards))
    }

    private static func groupedCards(from products: [CatalogProduct], row: SiglRow) -> [GameCard] {
        let streamableProducts = products.filter(\.isCloudPlayable)
        guard streamableProducts.isEmpty == false else { return [] }

        var groups: [CatalogProductGroup] = []
        var groupIndexByKey: [String: Int] = [:]

        for product in streamableProducts {
            let keys = product.groupingKeys
            let matchedIndexes = Set(keys.compactMap { groupIndexByKey[$0] })
            let targetIndex: Int

            if let firstIndex = matchedIndexes.min() {
                targetIndex = firstIndex
                groups[targetIndex].products.append(product)

                for index in matchedIndexes where index != targetIndex {
                    groups[targetIndex].products.append(contentsOf: groups[index].products)
                    groups[index].products.removeAll()
                }
            } else {
                targetIndex = groups.count
                groups.append(CatalogProductGroup(products: [product]))
            }

            for key in groups[targetIndex].products.flatMap(\.groupingKeys) {
                groupIndexByKey[key] = targetIndex
            }
        }

        return groups.compactMap { group in
            let products = group.products.deduplicatedByProductID()
            guard let representative = products.first else { return nil }
            return GameCard(
                id: "catalog|\(row.alias)|\(representative.groupIdentity)",
                title: representative.title ?? representative.productID,
                eyebrow: row.label,
                lastPlayedAt: nil,
                tileURL: representative.tileURL,
                posterURL: representative.posterURL,
                backgroundURL: representative.backgroundURL,
                colors: [.gray],
                shortDescription: representative.shortDescription,
                publisherName: representative.publisherName,
                developerName: representative.developerName,
                releaseDate: representative.releaseDate,
                platforms: representative.availablePlatforms,
                variants: products.map(\.gameCardVariant),
                editionReferences: products.flatMap(\.editionReferences).deduplicatedByEditionID()
            )
        }
    }

    static func jumpBackInShelf(items: [GameCard]) -> GameShelf {
        GameShelf(
            title: "Jump Back In",
            cardSize: CGSize(width: 370, height: 555),
            spacing: 36,
            showsArtworkText: false,
            showsCaption: false,
            items: items
        )
    }

    private static func squareShelf(title: String, items: [GameCard]) -> GameShelf {
        GameShelf(
            title: title,
            cardSize: HomeShelfLayout.squareCardSize,
            spacing: 30,
            showsArtworkText: false,
            showsCaption: true,
            items: items
        )
    }

    private func loadMRU(credentials: XCloudCredentials) async throws -> [CloudTitle] {
        var request = URLRequest(url: URL(string: "\(credentials.host)/v2/titles/mru?mr=20")!)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(credentials.gsToken)", forHTTPHeaderField: "Authorization")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CatalogFailure.http(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try JSONDecoder().decode(CloudTitlesResponse.self, from: data).results
    }

    private func hydrateProducts(productIDs: [String], authorizationToken: String) async throws -> [CatalogProduct] {
        let uniqueIDs = Array(Set(productIDs)).sorted()
        guard uniqueIDs.isEmpty == false else { return [] }

        var merged: [CatalogProduct] = []
        for batch in uniqueIDs.chunked(into: 100) {
            guard let products = try? await hydrateProductBatch(productIDs: batch, authorizationToken: authorizationToken) else {
                continue
            }
            merged.append(contentsOf: products)
        }
        return merged
    }

    private func hydrateProductBatch(productIDs: [String], authorizationToken: String) async throws -> [CatalogProduct] {
        guard productIDs.isEmpty == false else { return [] }

        var components = URLComponents(string: "https://catalog.gamepass.com/v3/products")!
        components.queryItems = [
            URLQueryItem(name: "market", value: "AU"),
            URLQueryItem(name: "language", value: "en-AU"),
            URLQueryItem(name: "hydration", value: "RemoteHighSapphire0")
        ]

        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("0.0", forHTTPHeaderField: "ms-cv")
        request.setValue("Xbox Cloud Gaming Web", forHTTPHeaderField: "calling-app-name")
        request.setValue("21.0.0", forHTTPHeaderField: "calling-app-version")
        request.setValue("Bearer \(authorizationToken)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(HydrateRequest(Products: productIDs))

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CatalogFailure.http(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try JSONDecoder().decode(HydrateResponse.self, from: data).Products
    }

    private func discoverSiglRows() async throws -> [SiglRow] {
        let playURL = URL(string: "https://www.xbox.com/en-US/play")!
        let html = try await fetchText(url: playURL)
        var rows: [SiglRow] = []
        var seenAliases = Set<String>()

        if let nextDataJSON = Self.extractNextDataJSON(from: html) {
            appendUnique(Self.discoverRowsFromNextData(nextDataJSON), seenAliases: &seenAliases, to: &rows)
        }

        for jsURL in Self.discoverClientJSURLs(from: html, pageURL: playURL) {
            guard let jsText = try? await fetchText(url: jsURL) else { continue }
            appendUnique(Self.discoverRowsFromClientJS(jsText), seenAliases: &seenAliases, to: &rows)
        }

        let fallbackOrder = [
            "recently-added",
            "popular",
            "action-adventure",
            "family-friendly",
            "fighters",
            "indies",
            "rpgs",
            "shooters",
            "simulations",
            "strategies",
            "ea-play",
            "free-to-play"
        ]
        for alias in fallbackOrder where seenAliases.insert(alias).inserted {
            guard let siglID = Self.fallbackAliasToSiglID[alias] else { continue }
            rows.append(SiglRow(alias: alias, label: Self.displayLabel(for: alias), siglID: siglID))
        }

        return rows
    }

    private func orderedVisibleRows(from rows: [SiglRow]) -> [SiglRow] {
        let excludedAliases: Set<String> = [
            "all-games",
            "buy-and-stream",
            "leaving-soon",
            "mouse-and-keyboard",
            "touch"
        ]

        let visible = rows.filter { excludedAliases.contains($0.alias) == false }
        let byAlias = Dictionary(visible.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
        var ordered: [SiglRow] = []
        var seenAliases = Set<String>()

        for alias in ["recently-added", "popular"] {
            if let row = byAlias[alias], seenAliases.insert(alias).inserted {
                ordered.append(row)
            }
        }

        for row in visible where seenAliases.insert(row.alias).inserted {
            ordered.append(row)
        }

        return ordered
    }

    private func fetchSiglProductIDs(siglID: String) async throws -> [String] {
        var components = URLComponents(string: "https://catalog.gamepass.com/sigls/v2")!
        components.queryItems = [
            URLQueryItem(name: "id", value: siglID),
            URLQueryItem(name: "language", value: "en-AU"),
            URLQueryItem(name: "market", value: "AU")
        ]
        let data = try await fetchData(url: components.url!)
        return try Self.parseSiglProductIDs(from: data)
    }

    private func fetchText(url: URL) async throws -> String {
        let data = try await fetchData(url: url)
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func fetchData(url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("application/json, text/html, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw CatalogFailure.http(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return data
    }

    private func appendUnique(_ newRows: [SiglRow], seenAliases: inout Set<String>, to rows: inout [SiglRow]) {
        for row in newRows where seenAliases.insert(row.alias).inserted {
            rows.append(row)
        }
    }
}

private extension XboxCatalogService {
    static let fallbackAliasToSiglID: [String: String] = [
        "all-games": "1bf84c2b-0643-4591-893f-d9edb703f692",
        "buy-and-stream": "e78d9a61-5ef4-43af-b400-edba1250b18e",
        "recently-added": "06323672-b8c8-43cc-b0de-32d5a9834749",
        "leaving-soon": "31ff2361-2772-4622-849b-f4f1abb4ad1b",
        "popular": "6a589fa0-d493-472b-8e20-3813699d7056",
        "action-adventure": "f913b4be-6ca1-44ac-946a-1a481602595c",
        "family-friendly": "c51f789c-cc6c-4f31-b9ed-0cc97b04d455",
        "fighters": "d34a6cdb-e678-4193-89a1-0dc86360cfa7",
        "indies": "36f22fa5-3d2e-4b1d-818f-4308ab0ffa2e",
        "rpgs": "455e5b52-9454-41ad-a00a-9f2d5e9d6549",
        "shooters": "725d2704-860d-4bdf-a827-ac93dc729a96",
        "simulations": "cd6e5cbb-9f14-4d0d-bb38-a4b22b10f403",
        "strategies": "67aaebe2-6215-4258-aeab-2c837bc7e34c",
        "ea-play": "e8e34eab-2bdb-4680-8fb8-28ce7a507bce",
        "mouse-and-keyboard": "3aa7a358-f15b-476b-af7e-134a250c08a0",
        "touch": "9c86f07a-f3e8-45ad-82a0-a1f759597059",
        "free-to-play": "FreeToPlay"
    ]

    static func normalizeAlias(_ label: String) -> String {
        var normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        normalized = normalized.replacingOccurrences(of: "&", with: "and")
        normalized = normalized.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: "-", options: .regularExpression)
        normalized = normalized.replacingOccurrences(of: #"-{2,}"#, with: "-", options: .regularExpression)
        normalized = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return normalized
    }

    static func displayLabel(for alias: String) -> String {
        alias
            .split(separator: "-")
            .map { token in
                let lowercased = token.lowercased()
                switch lowercased {
                case "rpgs":
                    return "RPGs"
                case "ea":
                    return "EA"
                default:
                    return lowercased.prefix(1).uppercased() + lowercased.dropFirst()
                }
            }
            .joined(separator: " ")
    }

    static func extractNextDataJSON(from html: String) -> String? {
        let pattern = #"<script[^>]+id=["']__NEXT_DATA__["'][^>]*>(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, options: [], range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html) else {
            return nil
        }
        return String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func discoverRowsFromNextData(_ jsonString: String) -> [SiglRow] {
        guard let data = jsonString.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        var rows: [SiglRow] = []
        var seenAliases = Set<String>()
        walkJSON(object) { dict in
            let siglID = (dict["siglId"] as? String) ?? (dict["channelId"] as? String)
            let label = (dict["label"] as? String) ?? (dict["name"] as? String) ?? (dict["title"] as? String)
            guard let siglID, siglID.isEmpty == false, let label, label.isEmpty == false else { return }
            let alias = normalizeAlias(label)
            guard alias.isEmpty == false, seenAliases.insert(alias).inserted else { return }
            rows.append(SiglRow(alias: alias, label: label, siglID: siglID))
        }
        return rows
    }

    static func discoverClientJSURLs(from html: String, pageURL: URL) -> [URL] {
        let pattern = #"<script[^>]+src=["']([^"']+\.js(?:\?[^"']*)?)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let matches = regex.matches(in: html, options: [], range: NSRange(html.startIndex..., in: html))
        let urls = matches.compactMap { match -> URL? in
            guard let range = Range(match.range(at: 1), in: html) else { return nil }
            return URL(string: String(html[range]), relativeTo: pageURL)?.absoluteURL
        }

        let uniqueURLs = Array(Set(urls)).sorted { lhs, rhs in
            lhs.absoluteString < rhs.absoluteString
        }
        let preferredPlayXboxURLs = uniqueURLs.filter {
            $0.absoluteString.contains("assets.play.xbox.com/playxbox/")
        }
        return preferredPlayXboxURLs.isEmpty ? uniqueURLs : preferredPlayXboxURLs
    }

    static func discoverRowsFromClientJS(_ jsText: String) -> [SiglRow] {
        var rows: [SiglRow] = []
        var seenAliases = Set<String>()

        for (alias, fallbackSiglID) in fallbackAliasToSiglID {
            guard seenAliases.insert(alias).inserted else { continue }
            let aliasPattern = NSRegularExpression.escapedPattern(for: alias)
            let patterns = [
                "\(aliasPattern).{0,300}?([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})",
                "([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}).{0,300}?\(aliasPattern)"
            ]

            let discoveredSiglID = patterns.compactMap { pattern in
                firstMatch(in: jsText, pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators], captureGroup: 1)
            }.first

            let siglID = discoveredSiglID ?? fallbackSiglID
            rows.append(SiglRow(alias: alias, label: displayLabel(for: alias), siglID: siglID))
        }

        return rows
    }

    static func parseSiglProductIDs(from data: Data) throws -> [String] {
        let object = try JSONSerialization.jsonObject(with: data)
        var output: [String] = []
        var seen = Set<String>()

        func appendIfNeeded(_ value: String?) {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), value.isEmpty == false else { return }
            guard seen.insert(value).inserted else { return }
            output.append(value)
        }

        if let list = object as? [[String: Any]] {
            for item in list {
                appendIfNeeded(item["id"] as? String)
            }
            return output
        }

        if let dict = object as? [String: Any] {
            let candidates = (dict["products"] as? [[String: Any]])
                ?? (dict["items"] as? [[String: Any]])
                ?? (dict["data"] as? [[String: Any]])
                ?? []
            for item in candidates {
                appendIfNeeded(item["id"] as? String)
            }
            return output
        }

        return output
    }

    private static func walkJSON(_ value: Any, visitor: ([String: Any]) -> Void) {
        if let dict = value as? [String: Any] {
            visitor(dict)
            for child in dict.values {
                walkJSON(child, visitor: visitor)
            }
            return
        }
        if let array = value as? [Any] {
            for item in array {
                walkJSON(item, visitor: visitor)
            }
        }
    }

    private static func firstMatch(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options,
        captureGroup: Int
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options),
              let match = regex.firstMatch(in: text, options: [], range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: captureGroup), in: text) else {
            return nil
        }
        return String(text[range])
    }
}

private struct SiglRow: Sendable {
    let alias: String
    let label: String
    let siglID: String
}

private struct RowProductIDs: Sendable {
    let row: SiglRow
    let productIDs: [String]
}

private struct IndexedRowProductIDs: Sendable {
    let index: Int
    let row: SiglRow
    let productIDs: [String]
}

private struct IndexedShelf: Sendable {
    let index: Int
    let shelf: GameShelf
}

private struct CatalogProductGroup {
    var products: [CatalogProduct]
}

private extension Array {
    func chunked(into size: Int) -> [[Element]] {
        guard size > 0, isEmpty == false else { return isEmpty ? [] : [self] }
        var result: [[Element]] = []
        result.reserveCapacity((count + size - 1) / size)
        var index = startIndex
        while index < endIndex {
            let next = self.index(index, offsetBy: size, limitedBy: endIndex) ?? endIndex
            result.append(Array(self[index..<next]))
            index = next
        }
        return result
    }
}

struct XCloudCredentials: Sendable {
    let gsToken: String
    let connectUserToken: String
    let host: String
    let regionName: String?
}

private struct CloudTitlesResponse: Decodable {
    let results: [CloudTitle]
}

private struct CloudTitle: Decodable {
    let titleID: String?
    let details: Details?
    let titleHistory: TitleHistory?

    enum CodingKeys: String, CodingKey {
        case titleID = "titleId"
        case details
        case titleHistory
    }

    struct Details: Decodable {
        let productID: String?
        let name: String?

        enum CodingKeys: String, CodingKey {
            case productID = "productId"
            case name
        }
    }

    struct TitleHistory: Decodable {
        let lastTimePlayed: String?
    }
}

private struct HydrateRequest: Encodable {
    let Products: [String]
}

private struct HydrateResponse: Decodable {
    let Products: [CatalogProduct]

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let array = try? container.decode([CatalogProduct].self, forKey: .Products) {
            Products = array
            return
        }

        let dictionary = try container.decode([String: CatalogProduct].self, forKey: .Products)
        Products = dictionary.map { key, value in
            value.withFallbackProductID(key)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case Products
    }
}

private struct CatalogProduct: Decodable {
    let productID: String
    let storeID: String?
    let title: String?
    let tile: CatalogImage?
    let poster: CatalogImage?
    let hero: CatalogImage?
    let titledHero: CatalogImage?
    let superHeroArt: CatalogImage?
    let localizedProperties: [LocalizedProperty]
    let shortDescription: String?
    let publisherName: String?
    let developerName: String?
    let releaseDate: String?
    let xcloudTitleID: String?
    let xboxTitleID: String?
    let compareEditions: [CatalogEditionReference]
    let streamability: CatalogStreamability?
    let availablePlatforms: [String]
    let xcloudOfferings: [String: CatalogOffering]

    var tileURL: URL? {
        let image = tile ?? localizedImage(matchingAny: ["tile", "boxart", "box art", "cover"])
        return image?.url.flatMap(Self.urlFromCatalogPath)
    }

    var posterURL: URL? {
        let image = poster ?? localizedImage(matchingAny: ["poster", "boxart", "box art", "cover"])
        return image?.url.flatMap(Self.urlFromCatalogPath)
    }

    var backgroundURL: URL? {
        let image = hero
            ?? superHeroArt
            ?? titledHero
            ?? localizedImage(
                matchingAny: [
                    "superheroart",
                    "super hero",
                    "hero",
                    "titledhero",
                    "titled hero",
                    "landscape",
                    "screenshot",
                    "background",
                    "key art",
                    "keyart"
                ],
                fallbackToAny: false
            )
        return image?.url.flatMap(Self.urlFromCatalogPath)
    }

    var isCloudPlayable: Bool {
        if streamability?.withGPU == true { return true }
        if availablePlatforms.contains(where: { $0.caseInsensitiveCompare("XCloud") == .orderedSame }) { return true }
        return xcloudOfferings.isEmpty == false
    }

    var groupingKeys: [String] {
        let candidates = [
            xcloudTitleID.map { "xcloud:\($0)" },
            xboxTitleID.map { "xbox:\($0)" }
        ]
        let keys = candidates.compactMap { $0?.nonEmptyTrimmed }
        return keys.isEmpty ? ["product:\(productID)"] : keys
    }

    var groupIdentity: String {
        if let xboxTitleID = xboxTitleID?.nonEmptyTrimmed {
            return "xbox:\(xboxTitleID)"
        }
        if let xcloudTitleID = xcloudTitleID?.nonEmptyTrimmed {
            return "xcloud:\(xcloudTitleID)"
        }
        return "product:\(productID)"
    }

    var gameCardVariant: GameCardVariant {
        GameCardVariant(
            productID: productID,
            title: title ?? productID,
            xcloudTitleID: xcloudTitleID,
            xboxTitleID: xboxTitleID
        )
    }

    var editionReferences: [GameEditionReference] {
        compareEditions.map { edition in
            GameEditionReference(productID: edition.productID, title: edition.title)
        }
    }

    enum CodingKeys: String, CodingKey {
        case productID = "ProductId"
        case storeID = "StoreId"
        case title = "ProductTitle"
        case tile = "Image_Tile"
        case poster = "Image_Poster"
        case hero = "Image_Hero"
        case titledHero = "Image_TitledHero"
        case superHeroArt = "Image_SuperHeroArt"
        case localizedProperties = "LocalizedProperties"
        case shortDescription = "ProductDescriptionShort"
        case publisherName = "PublisherName"
        case developerName = "DeveloperName"
        case releaseDate = "OriginalReleaseDate"
        case xcloudTitleID = "XCloudTitleId"
        case xboxTitleID = "XboxTitleId"
        case compareEditions = "CompareEditions"
        case streamability = "Streamability"
        case availablePlatforms = "AvailablePlatforms"
        case xcloudOfferings = "XCloudOfferings"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        productID = try container.decodeIfPresent(String.self, forKey: .productID)
            ?? container.decodeIfPresent(String.self, forKey: .storeID)
            ?? ""
        storeID = try container.decodeIfPresent(String.self, forKey: .storeID)
        tile = try container.decodeIfPresent(CatalogImage.self, forKey: .tile)
        poster = try container.decodeIfPresent(CatalogImage.self, forKey: .poster)
        hero = try container.decodeIfPresent(CatalogImage.self, forKey: .hero)
        titledHero = try container.decodeIfPresent(CatalogImage.self, forKey: .titledHero)
        superHeroArt = try container.decodeIfPresent(CatalogImage.self, forKey: .superHeroArt)
        localizedProperties = Self.decodeLocalizedProperties(from: container)
        title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? localizedProperties.compactMap(\.title).first
        shortDescription = try container.decodeIfPresent(String.self, forKey: .shortDescription)
        publisherName = try container.decodeIfPresent(String.self, forKey: .publisherName)
        developerName = try container.decodeIfPresent(String.self, forKey: .developerName)
        releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        xcloudTitleID = try container.decodeIfPresent(String.self, forKey: .xcloudTitleID)
        xboxTitleID = try container.decodeIfPresent(String.self, forKey: .xboxTitleID)
        compareEditions = try container.decodeIfPresent([CatalogEditionReference].self, forKey: .compareEditions) ?? []
        streamability = try container.decodeIfPresent(CatalogStreamability.self, forKey: .streamability)
        availablePlatforms = try container.decodeIfPresent([String].self, forKey: .availablePlatforms) ?? []
        xcloudOfferings = try container.decodeIfPresent([String: CatalogOffering].self, forKey: .xcloudOfferings) ?? [:]
    }

    private init(
        productID: String,
        storeID: String?,
        title: String?,
        tile: CatalogImage?,
        poster: CatalogImage?,
        hero: CatalogImage?,
        titledHero: CatalogImage?,
        superHeroArt: CatalogImage?,
        localizedProperties: [LocalizedProperty],
        shortDescription: String?,
        publisherName: String?,
        developerName: String?,
        releaseDate: String?,
        xcloudTitleID: String?,
        xboxTitleID: String?,
        compareEditions: [CatalogEditionReference],
        streamability: CatalogStreamability?,
        availablePlatforms: [String],
        xcloudOfferings: [String: CatalogOffering]
    ) {
        self.productID = productID
        self.storeID = storeID
        self.title = title
        self.tile = tile
        self.poster = poster
        self.hero = hero
        self.titledHero = titledHero
        self.superHeroArt = superHeroArt
        self.localizedProperties = localizedProperties
        self.shortDescription = shortDescription
        self.publisherName = publisherName
        self.developerName = developerName
        self.releaseDate = releaseDate
        self.xcloudTitleID = xcloudTitleID
        self.xboxTitleID = xboxTitleID
        self.compareEditions = compareEditions
        self.streamability = streamability
        self.availablePlatforms = availablePlatforms
        self.xcloudOfferings = xcloudOfferings
    }

    func withFallbackProductID(_ fallback: String) -> CatalogProduct {
        CatalogProduct(
            productID: productID.isEmpty ? fallback : productID,
            storeID: storeID,
            title: title,
            tile: tile,
            poster: poster,
            hero: hero,
            titledHero: titledHero,
            superHeroArt: superHeroArt,
            localizedProperties: localizedProperties,
            shortDescription: shortDescription,
            publisherName: publisherName,
            developerName: developerName,
            releaseDate: releaseDate,
            xcloudTitleID: xcloudTitleID,
            xboxTitleID: xboxTitleID,
            compareEditions: compareEditions,
            streamability: streamability,
            availablePlatforms: availablePlatforms,
            xcloudOfferings: xcloudOfferings
        )
    }

    private func localizedImage(matchingAny fragments: [String], fallbackToAny: Bool = true) -> CatalogImage? {
        let images = localizedProperties.flatMap(\.images)
        if let match = images.first(where: { image in
            guard let purpose = image.purpose?.lowercased() else { return false }
            return fragments.contains { purpose.contains($0) }
        }) {
            return match
        }
        return fallbackToAny ? images.first(where: { $0.url != nil }) : nil
    }

    private static func decodeLocalizedProperties(
        from container: KeyedDecodingContainer<CodingKeys>
    ) -> [LocalizedProperty] {
        if let array = try? container.decode([LocalizedProperty].self, forKey: .localizedProperties) {
            return array
        }
        if let single = try? container.decode(LocalizedProperty.self, forKey: .localizedProperties) {
            return [single]
        }
        if let dictionary = try? container.decode([String: LocalizedProperty].self, forKey: .localizedProperties) {
            return Array(dictionary.values)
        }
        return []
    }

    private static func urlFromCatalogPath(_ raw: String) -> URL? {
        if raw.hasPrefix("//") {
            return URL(string: "https:\(raw)")
        }
        return URL(string: raw)
    }
}

private struct CatalogImage: Decodable {
    let url: String?
    let purpose: String?

    enum CodingKeys: String, CodingKey {
        case URL
        case Url
        case url
        case URI
        case Uri
        case uri
        case ImagePurpose
        case Purpose
        case purpose
    }

    init(from decoder: Decoder) throws {
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            url = value
            purpose = nil
            return
        }

        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keys: [CodingKeys] = [.URL, .Url, .url, .URI, .Uri, .uri]
        var resolvedURL: String?
        for key in keys {
            if let value = try container.decodeIfPresent(String.self, forKey: key) {
                resolvedURL = value
                break
            }
        }
        url = resolvedURL
        purpose = try container.decodeIfPresent(String.self, forKey: .ImagePurpose)
            ?? container.decodeIfPresent(String.self, forKey: .Purpose)
            ?? container.decodeIfPresent(String.self, forKey: .purpose)
    }
}

private struct CatalogEditionReference: Decodable {
    let productID: String
    let title: String

    enum CodingKeys: String, CodingKey {
        case productID
        case ProductId
        case storeID = "StoreId"
        case title = "productTitle"
        case ProductTitle
        case Title
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        productID = try container.decodeIfPresent(String.self, forKey: .productID)
            ?? container.decodeIfPresent(String.self, forKey: .ProductId)
            ?? container.decodeIfPresent(String.self, forKey: .storeID)
            ?? ""
        title = try container.decodeIfPresent(String.self, forKey: .title)
            ?? container.decodeIfPresent(String.self, forKey: .ProductTitle)
            ?? container.decodeIfPresent(String.self, forKey: .Title)
            ?? productID
    }
}

private struct CatalogStreamability: Decodable {
    let withGPU: Bool?

    enum CodingKeys: String, CodingKey {
        case withGPU = "WithGPU"
    }
}

private struct CatalogOffering: Decodable {}

private struct LocalizedProperty: Decodable {
    let title: String?
    let images: [CatalogImage]

    enum CodingKeys: String, CodingKey {
        case ProductTitle
        case Title
        case title
        case Images
        case images
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decodeIfPresent(String.self, forKey: .ProductTitle)
            ?? container.decodeIfPresent(String.self, forKey: .Title)
            ?? container.decodeIfPresent(String.self, forKey: .title)

        if let array = try? container.decode([CatalogImage].self, forKey: .Images) {
            images = array
        } else if let dictionary = try? container.decode([String: CatalogImage].self, forKey: .Images) {
            images = Array(dictionary.values)
        } else if let array = try? container.decode([CatalogImage].self, forKey: .images) {
            images = array
        } else if let dictionary = try? container.decode([String: CatalogImage].self, forKey: .images) {
            images = Array(dictionary.values)
        } else {
            images = []
        }
    }
}

private enum CatalogFailure: Error {
    case http(statusCode: Int)
}
