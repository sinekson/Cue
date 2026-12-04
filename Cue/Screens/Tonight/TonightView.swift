import SwiftUI
import UIKit

struct TonightView: View {
    @ObservedObject var model: TonightModel
    let active: Bool
    let onShowDeck: () -> Void
    let onOpen: (MetaItem) -> Void
    let onBack: () -> Void

    @EnvironmentObject private var library: LibraryStore
    @EnvironmentObject private var watched: WatchedStore
    @EnvironmentObject private var profiles: ProfileStore
    @EnvironmentObject private var homeSettings: HomeCatalogSettingsStore
    @FocusState private var focusedID: String?
    /// Returning from Details opened off the Shortlist row.
    @State private var returningToShortlist = false
    @State private var shortlistCommand: FixedFocusRowsCommand?
    @State private var previewKind: TonightModel.Kind = .movie

    private static let shortlistRowID = "tonight.shortlist"

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Morning watch?"
        case 12..<17: return "Afternoon watch?"
        case 17..<22: return "What feels right tonight?"
        default: return "Late-night watch?"
        }
    }

    private var inSessionHub: Bool {
        model.activeSessionKind != nil && !model.shortlist.isEmpty
    }

    var body: some View {
        ZStack {
            ATVBackground()

            if inSessionHub {
                sessionHub
                    .transition(.opacity)
            } else {
                startScreen
                    .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.25), value: inSessionHub)
        .onAppear {
            previewKind = model.kind
            model.loadStartArtIfNeeded()
            model.prewarm(library: library, watched: watched)
            assignDefaultFocus()
        }
        .onChange(of: active) { _, now in
            if now {
                model.loadStartArtIfNeeded()
                model.prewarm(library: library, watched: watched)
                assignDefaultFocus()
            }
        }
        .onChange(of: inSessionHub) { _, hub in
            if !hub {
                returningToShortlist = false
                model.prewarm(library: library, watched: watched)
            }
            assignDefaultFocus()
        }
        .onChange(of: focusedID) { _, new in
            guard let new else { return }
            if new == "session.continue" || new == "session.new" {
                returningToShortlist = false
            }
            if new == "kind.movie" || new.hasPrefix("length.movie.") {
                previewKind = .movie
            } else if new == "kind.show" || new.hasPrefix("length.show.") {
                previewKind = .show
            }
        }
        .onChange(of: profiles.activeProfileID) { _, _ in
            model.resetForProfileChange()
        }
        .onExitCommand { onBack() }
    }

    private func assignDefaultFocus() {
        guard active else { return }
        DispatchQueue.main.async {
            if inSessionHub {
                if returningToShortlist {
                    returningToShortlist = false
                    shortlistCommand = FixedFocusRowsCommand(action: .focusRow(rowID: Self.shortlistRowID))
                } else {
                    focusedID = model.picks.isEmpty ? "session.new" : "session.continue"
                }
            } else if focusedID == nil || focusedID?.hasPrefix("session.") == true {
                focusedID = "kind.\(model.kind.rawValue)"
            }
        }
    }

    // MARK: Cozy Start Screen

    private func launch(kind: TonightModel.Kind, length: TonightModel.Length) {
        model.startSession(kind: kind, length: length, library: library, watched: watched)
        onShowDeck()
    }

    private var startScreen: some View {
        VStack(spacing: 36) {
            HStack(alignment: .center) {
                Text(greeting)
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(CueInk.primary)

                Spacer()

                if model.activeSessionKind != nil && !model.picks.isEmpty {
                    TonightCapsuleButton(icon: "play.fill", title: "Continue Current Session", highlighted: true) {
                        onShowDeck()
                    }
                    .focused($focusedID, equals: "kind.continue")
                    .focusSection()
                }
            }
            .frame(width: 1696)

            HStack(spacing: 0) {
                lengthColumn(for: .movie)
                Spacer().frame(width: 28)
                heroCard(for: .movie)
                Spacer().frame(width: 40)
                heroCard(for: .show)
                Spacer().frame(width: 28)
                lengthColumn(for: .show)
            }
            .frame(height: 720)
        }
        .padding(.top, 136)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func heroCard(for kind: TonightModel.Kind) -> some View {
        TonightShowcaseCard(
            variant: .tall(kind: kind),
            art: model.startArt["hero.\(kind.rawValue)"]
        ) {
            launch(kind: kind, length: .any)
        }
        .focused($focusedID, equals: "kind.\(kind.rawValue)")
    }

    private func lengthColumn(for kind: TonightModel.Kind) -> some View {
        VStack(spacing: 24) {
            ForEach(TonightModel.Length.presets) { option in
                TonightShowcaseCard(
                    variant: .square(
                        icon: option.icon(for: kind),
                        title: option.cardTitle(for: kind),
                        detail: option.cardDetail(for: kind)
                    ),
                    art: model.startArt["length.\(kind.rawValue).\(option.rawValue)"]
                ) {
                    launch(kind: kind, length: option)
                }
                .focused($focusedID, equals: "length.\(kind.rawValue).\(option.rawValue)")
            }
        }
        .frame(width: 224)
        .focusSection()
    }

    // MARK: Session Hub (with FixedFocusRows Shortlist)

    private var sessionHub: some View {
        let sessionLabel = model.activeSessionKind == .show ? "Show" : "Movie"
        let shortlistRow = HomeRow(
            id: Self.shortlistRowID,
            title: "Shortlist",
            items: model.shortlist.map(\.item)
        )

        return ZStack(alignment: .topLeading) {
            FixedFocusRows(
                rows: [shortlistRow],
                featuredRowID: "",
                continueRowID: "",
                active: active,
                destinationRowIDs: [Self.shortlistRowID],
                showcaseTrailers: (homeSettings.heroTrailersEnabled, homeSettings.heroTrailerSound),
                featureRows: true,
                captions: false,
                rowTop: 376,
                onSelect: openFromShortlist,
                onSelectFeatured: { _ in },
                onResume: { _ in },
                onOpenDetails: openFromShortlist,
                titleMenu: { item, _ in shortlistMenu(for: item) },
                upExitRowIDs: [Self.shortlistRowID],
                onUpExit: { _ in
                    returningToShortlist = false
                    focusedID = model.picks.isEmpty ? "session.new" : "session.continue"
                },
                command: shortlistCommand,
                onFocusItem: { _, _ in }
            )
            .frame(width: 1920, height: 1080)

            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Tonight's \(sessionLabel) Session")
                        .font(.system(size: 46, weight: .semibold))
                        .foregroundStyle(CueInk.primary)
                    Text("\(model.shortlist.count) shortlisted so far")
                        .font(.system(size: 23))
                        .foregroundStyle(CueInk.secondary)
                }

                HStack(spacing: 22) {
                    if !model.picks.isEmpty {
                        TonightCapsuleButton(icon: "play.fill", title: "Continue Session", highlighted: true) {
                            onShowDeck()
                        }
                        .focused($focusedID, equals: "session.continue")
                    }

                    TonightCapsuleButton(icon: "arrow.counterclockwise", title: "New Session") {
                        model.endSession()
                    }
                    .focused($focusedID, equals: "session.new")
                }
                .focusSection()
                .onMoveCommand { direction in
                    guard direction == .down else { return }
                    shortlistCommand = FixedFocusRowsCommand(action: .focusRow(rowID: Self.shortlistRowID))
                }
            }
            .padding(.top, 134)
            .padding(.horizontal, FixedFocusMetrics.inset)
        }
        .frame(width: 1920, height: 1080, alignment: .topLeading)
    }

    private func openFromShortlist(_ item: MetaItem) {
        returningToShortlist = true
        onOpen(item)
    }

    private func shortlistMenu(for item: MetaItem) -> [MenuEntry] {
        let remove = MenuEntry(title: "Remove from Shortlist", icon: "heart.slash") {
            guard let pick = model.shortlist.first(where: { $0.id == item.id }) else { return }
            model.removeFromShortlist(pick)
        }
        return [remove] + TitleMenu.shared.entries(for: item)
    }
}

/// Matches Home's `FixedFocusShowcaseCell` construction for both the `4:5` tall
/// hero cards (`576 × 720`) and the `1:1` square Top 10 length cards (`224 × 224`).
private struct TonightShowcaseCard: View {
    enum Variant {
        case tall(kind: TonightModel.Kind)
        case square(icon: String, title: String, detail: String)

        var size: CGSize {
            switch self {
            case .tall: CGSize(width: 576, height: 720)
            case .square: CGSize(width: 224, height: 224)
            }
        }
    }

    let variant: Variant
    let art: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Face(variant: variant, art: art)
        }
        .buttonStyle(TonightPlainButtonStyle())
    }

    private struct Face: View {
        @Environment(\.isFocused) private var isFocused
        let variant: Variant
        let art: String?

        private let shape = RoundedRectangle(cornerRadius: Spotlight.cornerRadius, style: .continuous)

        var body: some View {
            let size = variant.size
            let scale = isFocused ? 1 + FixedFocusMetrics.focusLift(size) : 1
            let isTall: Bool = if case .tall = variant { true } else { false }

            ZStack(alignment: .bottomLeading) {
                Color(white: 0.12)

                TonightFaceFramedPicture(url: art, size: size)

                // Home's `FixedFocusShade` bottom fade: picture stays undimmed down to its middle.
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.45),
                        .init(color: .black.opacity(0.30), location: 0.65),
                        .init(color: .black.opacity(0.65), location: 0.85),
                        .init(color: .black.opacity(0.85), location: 1.00),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                switch variant {
                case .tall(let kind):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: kind.icon)
                                .font(.system(size: 34, weight: .semibold))
                            Text(kind.title)
                                .font(.system(size: 44, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(CueInk.primary)

                        Text("\(kind.subtitle)  •  Any length")
                            .font(Font(TextLevel.infoFont(FixedFocusMetrics.captionSize)))
                            .foregroundStyle(CueInk.body)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 34)

                case .square(let icon, let title, let detail):
                    RadialGradient(
                        colors: [.black.opacity(0.50), .clear],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 150
                    )

                    VStack(alignment: .leading) {
                        Image(systemName: icon)
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(CueInk.primary)

                        Spacer(minLength: 0)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(title)
                                .font(.system(size: 26, weight: .semibold))
                                .foregroundStyle(CueInk.primary)
                                .lineLimit(1)

                            Text(detail)
                                .font(.system(size: 17))
                                .foregroundStyle(CueInk.body)
                                .lineLimit(1)
                        }
                    }
                    .padding(20)
                }
            }
            .environment(\.colorScheme, .dark)
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay {
                if let rim = FixedFocusCardEdge.rim {
                    Image(uiImage: rim)
                        .resizable()
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                shape.strokeBorder(Color(uiColor: FixedFocusRing.color), lineWidth: FixedFocusRing.width)
                    .opacity(isFocused ? 1 : 0)
            }
            .shadow(color: .black.opacity(isFocused ? 0.55 : 0),
                    radius: isFocused ? (isTall ? 26 : 18) : 0,
                    y: isFocused ? (isTall ? 12 : 8) : 0)
            .scaleEffect(scale)
            .animation(FlatControl.focusChange, value: isFocused)
        }
    }
}

/// Face-aware aspect-fill image loader matching `FixedFocusShowcaseCell`'s framing.
private struct TonightFaceFramedPicture: UIViewRepresentable {
    let url: String?
    let size: CGSize

    func makeUIView(context: Context) -> FramedView {
        FramedView()
    }

    func updateUIView(_ uiView: FramedView, context: Context) {
        uiView.configure(url: url, targetSize: size)
    }

    @MainActor
    final class FramedView: UIView {
        private let picture = UIImageView()
        private let placeholder = FixedFocusPlaceholder()
        private var currentURL: String?
        private var cardSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            isUserInteractionEnabled = false
            picture.contentMode = .scaleAspectFill
            addSubview(picture)
            placeholder.layer.cornerRadius = 0
            addSubview(placeholder)
        }

        required init?(coder: NSCoder) { fatalError() }

        func configure(url: String?, targetSize: CGSize) {
            let sizeChanged = cardSize != targetSize
            cardSize = targetSize
            if sizeChanged { setNeedsLayout() }

            guard url != currentURL else { return }
            currentURL = url
            guard let url else {
                picture.image = nil
                placeholder.follow(waiting: true)
                return
            }
            FixedFocusImages.load(
                url,
                into: picture,
                maxDimension: 0,
                fill: PictureSize.fill(targetSize),
                faces: true
            ) { [weak self] waiting in
                guard let self, self.currentURL == url else { return }
                self.placeholder.follow(waiting: waiting)
                if !waiting { self.findFaces(for: url) }
                self.setNeedsLayout()
            }
        }

        private func findFaces(for url: String) {
            guard !PictureFaces.isKnown(url), let cg = picture.image?.cgImage else { return }
            Task { @MainActor [weak self] in
                await PictureFaces.find(url, in: cg)
                guard let self, self.currentURL == url else { return }
                UIView.performWithoutAnimation { self.layoutPicture() }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            placeholder.frame = bounds
            layoutPicture()
        }

        private func layoutPicture() {
            guard bounds.width > 0, bounds.height > 0,
                  let image = picture.image, image.size.height > 0 else {
                picture.frame = bounds
                return
            }
            let aspect = image.size.width / image.size.height
            let across = aspect > bounds.width / bounds.height
            let centre = currentURL.flatMap { PictureFaces.centre($0, across: across) } ?? (aspect < 1 ? 0.4 : 0.5)
            if !across {
                let height = bounds.width / aspect
                let y = min(0, max(bounds.height - height, bounds.height / 2 - centre * height))
                picture.frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
            } else {
                let width = bounds.height * aspect
                let x = min(0, max(bounds.width - width, bounds.width / 2 - centre * width))
                picture.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            }
        }
    }
}

struct TonightCapsuleButton: View {
    let icon: String
    let title: String
    var highlighted: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Face(icon: icon, title: title, highlighted: highlighted)
        }
        .buttonStyle(TonightPlainButtonStyle())
    }

    private struct Face: View {
        @Environment(\.isFocused) private var isFocused
        let icon: String
        let title: String
        let highlighted: Bool

        var body: some View {
            let fg = isFocused ? Color.black : CueInk.primary
            let bg: Color = if isFocused {
                .white
            } else if highlighted {
                Color.white.opacity(0.24)
            } else {
                FlatControl.rest
            }
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                Text(title)
                    .font(.system(size: 22, weight: .medium))
            }
            .foregroundStyle(fg)
            .padding(.horizontal, 28)
            .padding(.vertical, 15)
            .background(Capsule().fill(bg))
            .overlay {
                if highlighted && !isFocused {
                    Capsule().strokeBorder(Color.white.opacity(0.42), lineWidth: 1.5)
                }
            }
            .scaleEffect(isFocused ? 1.05 : 1.0)
            .animation(FlatControl.focusChange, value: isFocused)
        }
    }
}

private struct TonightPlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
