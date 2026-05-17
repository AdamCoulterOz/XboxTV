import ImageIO
import SwiftUI
import UIKit

struct HomeView: View {
    @State private var library = HomeLibraryModel()
    @State private var streamRequest: StreamLaunchRequest?

    var body: some View {
        NavigationStack {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 43) {
                    ForEach(library.sections) { section in
                        GameShelfView(section: section) { card in
                            streamRequest = StreamLaunchRequest(card: card)
                        }
                            .equatable()
                            .padding(.bottom, section.addsExtraSpacingAfter ? 28 : 0)
                    }
                }
                .padding(.top, 46)
                .padding(.bottom, 96)
            }
            .scrollClipDisabled()
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: GameCard.self) { card in
                GameDetailView(card: card) {
                    streamRequest = StreamLaunchRequest(card: card)
                }
            }
        }
        .fullScreenCover(item: $streamRequest) { request in
            StreamControllerInputHost {
                CloudStreamView(request: request) {
                    streamRequest = nil
                }
            }
            .ignoresSafeArea()
            .interactiveDismissDisabled(true)
        }
        .task {
            await library.load()
        }
    }
}

private struct GameShelfView: Equatable, View {
    let section: GameShelf
    let onPlay: (GameCard) -> Void

    @State private var liftsTitleForFocusedCard = false

    nonisolated static func == (lhs: GameShelfView, rhs: GameShelfView) -> Bool {
        lhs.section == rhs.section
    }

    private let titleFont = UIFont.systemFont(ofSize: 42, weight: .semibold)

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(section.title)
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(.white.opacity(0.50))
                .padding(.horizontal, HomeShelfLayout.horizontalInset)
                .offset(y: liftsTitleForFocusedCard ? -18 : 0)
                .animation(.tvCardCompanion, value: liftsTitleForFocusedCard)

            ScrollView(.horizontal) {
                HStack(spacing: section.spacing) {
                    ForEach(section.items) { item in
                        GameCardTile(
                            item: item,
                            cardSize: section.cardSize,
                            showsArtworkText: section.showsArtworkText,
                            showsCaption: section.showsCaption,
                            supportsJumpBackInActions: section.supportsJumpBackInActions,
                            coordinateSpaceName: coordinateSpaceName,
                            onPlay: onPlay
                        )
                        .equatable()
                    }
                }
                .padding(.horizontal, HomeShelfLayout.horizontalInset)
            }
            .scrollClipDisabled()
        }
        .coordinateSpace(name: coordinateSpaceName)
        .onPreferenceChange(FocusedCardFramePreferenceKey.self) { frames in
            let nextValue = frames.values.first.map(shouldLiftTitle(for:)) ?? false
            guard nextValue != liftsTitleForFocusedCard else { return }
            withAnimation(.tvCardCompanion) {
                liftsTitleForFocusedCard = nextValue
            }
        }
    }

    private func shouldLiftTitle(for focusedCardFrame: CGRect) -> Bool {
        let measuredWidth = (section.title as NSString).size(withAttributes: [.font: titleFont]).width
        let titleStart = HomeShelfLayout.horizontalInset
        let titleEnd = titleStart + measuredWidth + 24
        return focusedCardFrame.minX < titleEnd && focusedCardFrame.maxX > titleStart
    }

    private var coordinateSpaceName: String {
        "home-shelf-\(section.id)"
    }
}

private struct GameCardTile: Equatable, View {
    let item: GameCard
    let cardSize: CGSize
    let showsArtworkText: Bool
    let showsCaption: Bool
    let supportsJumpBackInActions: Bool
    let coordinateSpaceName: String
    let onPlay: (GameCard) -> Void

    @FocusState private var isArtworkFocused: Bool

    nonisolated static func == (lhs: GameCardTile, rhs: GameCardTile) -> Bool {
        lhs.item == rhs.item
            && lhs.cardSize == rhs.cardSize
            && lhs.showsArtworkText == rhs.showsArtworkText
            && lhs.showsCaption == rhs.showsCaption
            && lhs.supportsJumpBackInActions == rhs.supportsJumpBackInActions
            && lhs.coordinateSpaceName == rhs.coordinateSpaceName
    }

    var body: some View {
        if showsCaption {
            VStack(alignment: .center, spacing: 16) {
                artworkButton

                Text(item.title)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(isArtworkFocused ? .white.opacity(0.78) : .white.opacity(0.42))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(width: cardSize.width, height: 86, alignment: .top)
                    .offset(y: isArtworkFocused ? 22 : 4)
                    .animation(.tvCardCompanion, value: isArtworkFocused)
            }
        } else if supportsJumpBackInActions {
            VStack(alignment: .center, spacing: 14) {
                artworkButton

                VStack(alignment: .center, spacing: 5) {
                    Text(item.title)
                        .font(.system(size: 27, weight: .medium))
                        .foregroundStyle(isArtworkFocused ? .white.opacity(0.76) : .white.opacity(0.46))
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let lastPlayed = item.relativeLastPlayedText {
                        Text(lastPlayed)
                            .font(.system(size: 22, weight: .regular))
                            .foregroundStyle(.white.opacity(isArtworkFocused ? 0.48 : 0.34))
                            .lineLimit(1)
                    }
                }
                .frame(width: cardSize.width, height: 66, alignment: .top)
                .offset(y: isArtworkFocused ? 15 : 0)
                .animation(.tvCardCompanion, value: isArtworkFocused)
            }
        } else {
            artworkButton
        }
    }

    @ViewBuilder
    private var artworkButton: some View {
        let link = NavigationLink(value: item) {
            GameCardArtworkView(
                item: item,
                size: cardSize,
                showsText: showsArtworkText,
                prefersSquareArtwork: showsCaption
            )
            .equatable()
            .hoverEffect(.highlight)
        }
        .buttonStyle(.borderless)
        .focused($isArtworkFocused)
        .background {
            if isArtworkFocused {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: FocusedCardFramePreferenceKey.self,
                        value: [item.id: proxy.frame(in: .named(coordinateSpaceName))]
                    )
                }
            }
        }

        if supportsJumpBackInActions {
            link.contextMenu {
                Button {
                    onPlay(item)
                } label: {
                    Label("Play Now", systemImage: "play.fill")
                }

                NavigationLink(value: item) {
                    Label("View Details", systemImage: "info.circle")
                }

                Button(role: .destructive) {
                } label: {
                    Label("Remove", systemImage: "minus.circle")
                }
                .disabled(true)
            }
        } else {
            link
        }
    }
}

private struct GameDetailView: View {
    let card: GameCard
    let onPlay: () -> Void

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 44) {
                HStack(alignment: .top, spacing: 56) {
                    GameCardArtworkView(
                        item: card,
                        size: CGSize(width: 420, height: 420),
                        showsText: false,
                        prefersSquareArtwork: true
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                    VStack(alignment: .leading, spacing: 24) {
                        Text(card.title)
                            .font(.system(size: 58, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)

                        if let summary = card.shortDescription?.nonEmptyTrimmed {
                            Text(summary)
                                .font(.system(size: 28, weight: .regular))
                                .foregroundStyle(.white.opacity(0.66))
                                .lineLimit(5)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.bottom, 18)
                        }

                        Button {
                            onPlay()
                        } label: {
                            Label("Play Now", systemImage: "play.fill")
                                .font(.system(size: 30, weight: .semibold))
                                .padding(.horizontal, 18)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: 920, alignment: .leading)
                }

                detailSections
            }
            .padding(.horizontal, 72)
            .padding(.top, 80)
            .padding(.bottom, 110)
        }
        .scrollClipDisabled()
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background(AppBackground())
    }

    @ViewBuilder
    private var detailSections: some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 24) {
                DetailField(label: "Publisher", value: card.publisherName)
                DetailField(label: "Developer", value: card.developerName)
                DetailField(label: "Release", value: card.formattedReleaseDate)
            }
            .frame(width: 520, alignment: .leading)

            VStack(alignment: .leading, spacing: 24) {
                let playableVersionTitles = card.playableVersionTitles
                if playableVersionTitles.count > 1 {
                    DetailList(title: "Playable Versions", values: playableVersionTitles)
                }

                let editionTitles = card.playableEditionTitles
                if editionTitles.count > 1 {
                    DetailList(title: "Editions", values: editionTitles)
                }
            }
            .frame(maxWidth: 740, alignment: .leading)
        }
    }
}

private struct DetailField: View {
    let label: String
    let value: String?

    var body: some View {
        if let value = value?.nonEmptyTrimmed {
            VStack(alignment: .leading, spacing: 7) {
                Text(label)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
                Text(value)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.white.opacity(0.74))
            }
        }
    }
}

private struct DetailList: View {
    let title: String
    let values: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.white.opacity(0.42))
            ForEach(values.uniqued(), id: \.self) { value in
                Text(value)
                    .font(.system(size: 27, weight: .medium))
                    .foregroundStyle(.white.opacity(0.74))
                    .lineLimit(2)
            }
        }
    }
}

private struct FocusedCardFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

private extension Animation {
    static var tvCardCompanion: Animation {
        .snappy(duration: 0.12, extraBounce: 0)
    }
}

private struct GameCardArtworkView: Equatable, View {
    let item: GameCard
    let size: CGSize
    let showsText: Bool
    let prefersSquareArtwork: Bool

    nonisolated static func == (lhs: GameCardArtworkView, rhs: GameCardArtworkView) -> Bool {
        lhs.item == rhs.item
            && lhs.size == rhs.size
            && lhs.showsText == rhs.showsText
            && lhs.prefersSquareArtwork == rhs.prefersSquareArtwork
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if item.primaryArtworkURL != nil {
                CachedArtworkImage(
                    urls: item.artworkURLs(prefersSquare: prefersSquareArtwork),
                    targetSize: size
                )
            } else {
                placeholder
            }

            if showsText {
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.eyebrow)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.82))
                    Text(item.title)
                        .font(size.height > 360 ? .title.weight(.bold) : .title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                }
                .padding(22)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private var placeholder: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
    }
}

private struct CachedArtworkImage: View {
    let urls: [URL]
    let targetSize: CGSize

    @Environment(\.displayScale) private var displayScale
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: displayScale, orientation: .up)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .task(id: request) {
            await loadImage()
        }
    }

    private var placeholder: some View {
        Rectangle()
            .fill(.white.opacity(0.08))
    }

    private var request: ArtworkImageRequest {
        let maximumPointDimension = max(targetSize.width, targetSize.height)
        let maximumPixelDimension = Int(ceil(maximumPointDimension * max(displayScale, 1) * 1.25))
        return ArtworkImageRequest(urls: urls, maximumPixelDimension: maximumPixelDimension)
    }

    private func loadImage() async {
        do {
            let decoded = try await ArtworkImageCache.shared.image(for: request)
            guard Task.isCancelled == false else { return }
            image = decoded
        } catch {
            guard Task.isCancelled == false else { return }
            image = nil
        }
    }
}

private struct ArtworkImageRequest: Hashable {
    let urls: [URL]
    let maximumPixelDimension: Int
}

private actor ArtworkImageCache {
    static let shared = ArtworkImageCache()

    private let cache: URLCache
    private let session: URLSession
    private var decodedImages: [ArtworkImageRequest: CGImage] = [:]

    private init() {
        let directory = FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "ArtworkURLCache", directoryHint: .isDirectory)

        let cache = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            directory: directory
        )

        let configuration = URLSessionConfiguration.default
        configuration.urlCache = cache
        configuration.requestCachePolicy = .returnCacheDataElseLoad

        self.cache = cache
        session = URLSession(configuration: configuration)
    }

    func image(for request: ArtworkImageRequest) async throws -> CGImage {
        if let cached = decodedImages[request] {
            return cached
        }

        for url in request.urls {
            do {
                let data = try await data(for: url)
                guard let image = Self.downsampleImage(
                    from: data,
                    maximumPixelDimension: request.maximumPixelDimension
                ) else {
                    continue
                }
                decodedImages[request] = image
                return image
            } catch {
                continue
            }
        }

        throw URLError(.cannotDecodeContentData)
    }

    private func data(for url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad)
        if let cached = cache.cachedResponse(for: request) {
            return cached.data
        }

        let (data, response) = try await session.data(for: request)
        cache.storeCachedResponse(CachedURLResponse(response: response, data: data), for: request)
        return data
    }

    private static func downsampleImage(from data: Data, maximumPixelDimension: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelDimension
        ]

        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct GameShelf: Equatable, Identifiable {
    let title: String
    let cardSize: CGSize
    let spacing: CGFloat
    let showsArtworkText: Bool
    let showsCaption: Bool
    let items: [GameCard]

    var id: String {
        title
    }

    var addsExtraSpacingAfter: Bool {
        title == "Jump Back In"
    }

    var supportsJumpBackInActions: Bool {
        title == "Jump Back In"
    }

    static let sampleSections: [GameShelf] = [
        GameShelf(
            title: "Jump Back In",
            cardSize: CGSize(width: 370, height: 555),
            spacing: 36,
            showsArtworkText: false,
            showsCaption: false,
            items: GameCard.samples
        ),
        GameShelf(
            title: "Recently Added",
            cardSize: HomeShelfLayout.squareCardSize,
            spacing: 30,
            showsArtworkText: false,
            showsCaption: true,
            items: GameCard.samples.rotated(by: 2)
        ),
        GameShelf(
            title: "Popular",
            cardSize: HomeShelfLayout.squareCardSize,
            spacing: 30,
            showsArtworkText: false,
            showsCaption: true,
            items: GameCard.samples.rotated(by: 4)
        ),
        GameShelf(
            title: "Action Adventure",
            cardSize: HomeShelfLayout.squareCardSize,
            spacing: 30,
            showsArtworkText: false,
            showsCaption: true,
            items: GameCard.samples.rotated(by: 6)
        ),
        GameShelf(
            title: "Family Friendly",
            cardSize: HomeShelfLayout.squareCardSize,
            spacing: 30,
            showsArtworkText: false,
            showsCaption: true,
            items: GameCard.samples.rotated(by: 8)
        )
    ]
}

struct GameCard: Equatable, Hashable, Identifiable {
    let id: String
    let title: String
    let eyebrow: String
    let lastPlayedAt: String?
    let tileURL: URL?
    let posterURL: URL?
    let backgroundURL: URL?
    let colors: [Color]
    let shortDescription: String?
    let publisherName: String?
    let developerName: String?
    let releaseDate: String?
    let platforms: [String]
    let variants: [GameCardVariant]
    let editionReferences: [GameEditionReference]

    static func == (lhs: GameCard, rhs: GameCard) -> Bool {
        lhs.id == rhs.id
            && lhs.title == rhs.title
            && lhs.eyebrow == rhs.eyebrow
            && lhs.lastPlayedAt == rhs.lastPlayedAt
            && lhs.tileURL == rhs.tileURL
            && lhs.posterURL == rhs.posterURL
            && lhs.backgroundURL == rhs.backgroundURL
            && lhs.shortDescription == rhs.shortDescription
            && lhs.publisherName == rhs.publisherName
            && lhs.developerName == rhs.developerName
            && lhs.releaseDate == rhs.releaseDate
            && lhs.platforms == rhs.platforms
            && lhs.variants == rhs.variants
            && lhs.editionReferences == rhs.editionReferences
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    var primaryArtworkURL: URL? {
        posterURL ?? tileURL
    }

    var relativeLastPlayedText: String? {
        guard let date = parsedDate(from: lastPlayedAt) else { return nil }
        let elapsed = max(Date().timeIntervalSince(date), 0)
        let units: [(singular: String, plural: String, seconds: TimeInterval)] = [
            ("year", "years", 365.25 * 24 * 60 * 60),
            ("month", "months", 30.4375 * 24 * 60 * 60),
            ("week", "weeks", 7 * 24 * 60 * 60),
            ("day", "days", 24 * 60 * 60),
            ("hour", "hours", 60 * 60)
        ]
        let selected = units.first { elapsed >= $0.seconds } ?? units.last!
        let value = max(elapsed / selected.seconds, 0.1)
        let rounded = (value * 10).rounded() / 10
        let formatted = rounded.truncatingRemainder(dividingBy: 1) == 0
            ? String(Int(rounded))
            : String(format: "%.1f", rounded)
        let unit = rounded == 1 ? selected.singular : selected.plural
        return "\(formatted) \(unit) ago"
    }

    func artworkURLs(prefersSquare: Bool) -> [URL] {
        let preferred = prefersSquare ? [tileURL, posterURL] : [posterURL, tileURL]
        var seen = Set<URL>()
        return preferred.compactMap { url in
            guard let url, seen.insert(url).inserted else { return nil }
            return url
        }
    }

    var formattedReleaseDate: String? {
        guard let releaseDate = releaseDate?.nonEmptyTrimmed else { return nil }
        guard let date = parsedDate(from: releaseDate) else { return releaseDate }

        let displayFormatter = DateFormatter()
        displayFormatter.locale = Locale(identifier: "en_AU")
        displayFormatter.dateStyle = .medium
        displayFormatter.timeStyle = .none
        return displayFormatter.string(from: date)
    }

    private func parsedDate(from value: String?) -> Date? {
        guard let value = value?.nonEmptyTrimmed else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]

        let dateOnly = ISO8601DateFormatter()
        dateOnly.formatOptions = [.withFullDate]

        let formatters = [fractional, standard, dateOnly]
        return formatters.compactMap { $0.date(from: value) }.first
    }

    var playableVersionTitles: [String] {
        variants
            .map(\.title)
            .filter { $0.nonEmptyTrimmed != nil }
            .uniqued()
    }

    var playableEditionTitles: [String] {
        let playableProductIDs = Set(variants.map(\.productID))
        return editionReferences
            .filter { playableProductIDs.contains($0.productID) }
            .map(\.title)
            .filter { $0.nonEmptyTrimmed != nil }
            .uniqued()
    }

    var preferredCloudTitleID: String? {
        variants.compactMap(\.xcloudTitleID).first(where: { $0.nonEmptyTrimmed != nil })
            ?? variants.compactMap(\.xboxTitleID).first(where: { $0.nonEmptyTrimmed != nil })
            ?? variants.map(\.productID).first(where: { $0.nonEmptyTrimmed != nil })
    }

    static let samples: [GameCard] = [
        GameCard(id: "sample-halo", title: "Halo: The Master Chief Collection", eyebrow: "Resume", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.green, .cyan, .blue], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-forza", title: "Forza Horizon 5", eyebrow: "Recently played", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.pink, .orange, .yellow], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-doom", title: "Doom: The Dark Ages", eyebrow: "Game Pass", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.red, .orange, .black], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-sea-of-thieves", title: "Sea of Thieves", eyebrow: "Cloud gaming", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.teal, .blue, .indigo], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-minecraft-dungeons", title: "Minecraft Dungeons", eyebrow: "Family friendly", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.green, .mint, .brown], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-indiana-jones", title: "Indiana Jones", eyebrow: "Adventure", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.brown, .orange, .yellow], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-avowed", title: "Avowed", eyebrow: "Popular", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.purple, .indigo, .cyan], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-psychonauts-2", title: "Psychonauts 2", eyebrow: "Recently added", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.purple, .pink, .orange], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-ori", title: "Ori and the Will of the Wisps", eyebrow: "Family friendly", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.blue, .cyan, .white], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: []),
        GameCard(id: "sample-gears-5", title: "Gears 5", eyebrow: "Action adventure", lastPlayedAt: nil, tileURL: nil, posterURL: nil, backgroundURL: nil, colors: [.red, .gray, .black], shortDescription: nil, publisherName: nil, developerName: nil, releaseDate: nil, platforms: [], variants: [], editionReferences: [])
    ]
}

struct GameCardVariant: Codable, Equatable, Hashable, Sendable {
    let productID: String
    let title: String
    let xcloudTitleID: String?
    let xboxTitleID: String?
}

struct GameEditionReference: Codable, Equatable, Hashable, Sendable {
    let productID: String
    let title: String
}

private extension Array {
    func rotated(by offset: Int) -> [Element] {
        guard isEmpty == false else { return self }
        let index = offset % count
        return Array(self[index...]) + Array(self[..<index])
    }
}

private extension Array where Element == String {
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { value in
            seen.insert(value).inserted
        }
    }
}

private extension String {
    var nonEmptyTrimmed: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
