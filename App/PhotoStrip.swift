import SwiftUI

/// The photos opened together (``PhotoModel/photos``), as a strip of thumbnails in the window's
/// toolbar, `width` wide and faded out at its ends: a click opens one, and the one open is ringed.
/// Under the pointer the thumbnails grow, the nearest the most, down over the photo and over their
/// neighbours, as the Dock's icons do, so the strip can be thin and its photos still told apart.
/// The window's title names the one under the pointer (``PhotoModel/hoveredPhoto``).
/// View › Show Thumbnails hides and shows it, which the app keeps for the next launch
/// (``PhotoModel/showsThumbnails``).
///
/// Drawn here: neither SwiftUI nor AppKit has a control that magnifies under the pointer
/// (`scrollTransition` follows the scrolling, not the pointer). Accessibility finds an AppKit
/// slider in the thumbnails' place (``SliderElement``), its value the open photo's name and place
/// among them: thumbnails as elements of their own would come and go as the strip scrolls.
struct PhotoStrip: View {
    let model: PhotoModel
    /// How wide the strip is, in points: the room the toolbar has for it (``ContentView``).
    let width: CGFloat
    /// Where the pointer is along the thumbnails, in their row's points: nil while it's elsewhere.
    /// Here, not in the model or the window: it changes as the pointer moves, and only the strip
    /// is to be drawn again for it (#386).
    @State private var pointerX: CGFloat?
    /// What the strip keeps in its middle.
    @State private var following = Following.openPhoto
    @State private var isScrolling = false
    /// How far each end of the strip is faded out, from 0 to 1: as the thumbnails go under it,
    /// and not at all at the first photo or the last, which are at the strip's ends whole.
    @State private var endFades: [CGFloat] = [0, 0]
    /// How wide the thumbnails' row is, which keeps those grown within its ends (``Magnified``).
    @State private var rowWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    /// The side of the square a thumbnail fits, in points, as high as the toolbar's buttons, and
    /// the space between two, whatever their shapes.
    static let thumbnailSize: CGFloat = 36
    private static let spacing: CGFloat = 4
    /// How far under the tops of the toolbar's buttons the thumbnails' tops are: level with the
    /// highlight inside Print | Film, which its glass is 4 pt around (macOS 27.2).
    private static let lowered: CGFloat = 4
    /// How many times its size the thumbnail under the pointer grows to.
    static let magnification: CGFloat = 2.5
    /// How far along the strip from the pointer the growing reaches, in points: the deviation of
    /// the bell curve the sizes follow, so a thumbnail this far away has grown 0.6 of the way.
    private static let reach: CGFloat = 60
    /// How far from each end the strip fades out, in points.
    nonisolated private static let fade: CGFloat = 24
    /// The narrowest strip worth showing: two thumbnails between its faded ends.
    static let narrowest: CGFloat = 2 * thumbnailSize + spacing + 2 * fade
    /// How the thumbnails grow and shrink as the pointer comes and goes, and how the strip glides
    /// to the photo chosen.
    private static let growing = Animation.snappy(duration: 0.2)
    private static let gliding = Animation.snappy(duration: 0.3)
    /// The thumbnails' row, by name: where the pointer and each thumbnail are along it.
    nonisolated fileprivate static let row = "PhotoStrip.row"

    /// How far under the row the thumbnail under the pointer reaches.
    private static var rise: CGFloat { thumbnailSize * (magnification - 1) }

    /// What the strip keeps in its middle.
    private enum Following: Equatable {
        /// The open photo.
        case openPhoto
        /// This photo, clicked and open, once the pointer has left the strip: till then it stays
        /// where it is, under the pointer. Gliding to it at the click, the strip took the
        /// thumbnail from under the pointer and shrank those grown while the photo opened, and
        /// both stopped partway for some 90 ms as it did, then jumped to their ends: a photo
        /// opening has the window evaluated again, and SwiftUI animates on the main thread
        /// (macOS 27.2).
        case photoClicked(URL)
        /// Nothing: scrolled by hand, the strip stays where it was put, till a photo is chosen.
        case nothing
    }

    var body: some View {
        let _ = Evaluations.areLogged ? Self._logChanges() : ()
        ScrollViewReader { scroll in
            ScrollView(.horizontal) {
                // On the row's head: they grow down from it, out of the toolbar.
                LazyHStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(model.photos, id: \.self) { url in
                        // A button, as the toolbar takes a click on anything else for a drag of the
                        // window. As large as it's drawn: grown, the nearest the pointer is over
                        // its neighbours, and the one clicked. The keyboard has the strip as one
                        // (below), not thousands of buttons to go through.
                        Button {
                            let open = model.selectedPhoto
                            model.choose(url)
                            if model.selectedPhoto != open {
                                following = .photoClicked(url)
                            }
                        } label: {
                            PhotoThumbnail(model: model, url: url, isSelected: url == model.selectedPhoto)
                        }
                        .buttonStyle(ThumbnailButtonStyle())
                        .focusable(false)
                        .modifier(Magnified(url: url, pointerX: pointerX, grows: !reducesMotion, rowWidth: rowWidth))
                    }
                }
                // In the strip's middle, where they're fewer than fill it. The row's own height,
                // grown or not: the toolbar isn't laid out again as the pointer comes and goes.
                .frame(minWidth: width)
                .frame(height: Self.thumbnailSize)
                // The thumbnails take their shapes as they're made, and those before the open
                // photo move it from the strip's middle: back to it then.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
                    rowWidth = measured
                    if !isScrolling { goToOpenPhoto(scroll) }
                }
                .contentShape(.rect)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        // Growing as the pointer arrives; then as it moves, at once.
                        withAnimation(pointerX == nil && !reducesMotion ? Self.growing : nil) { pointerX = location.x }
                    case .ended:
                        // To the photo clicked, once those grown have shrunk, if the pointer isn't
                        // back by then: told that it left, the strip had it back 75 ms later, and
                        // a glide begun at once was one under it (macOS 27.2).
                        withAnimation(reducesMotion ? nil : Self.growing) {
                            pointerX = nil
                        } completion: {
                            if pointerX == nil, case .photoClicked(let clicked) = following {
                                following = .openPhoto
                                withAnimation(reducesMotion ? nil : Self.gliding) { scroll.scrollTo(clicked, anchor: .center) }
                            }
                        }
                        model.hoveredPhoto = nil
                    }
                }
                // The window's title names the photo under the pointer. Between two thumbnails
                // that don't grow (Reduce Motion), the last one's name stays.
                .onPreferenceChange(UnderPointer.self) { under in
                    if let url = under?.url, url != model.hoveredPhoto {
                        model.hoveredPhoto = url
                    }
                }
                .coordinateSpace(.named(Self.row))
                // Accessibility finds the AppKit slider behind them instead, in the scroll view:
                // hidden with it, the scroll view was still AppKit's to report, and the audit
                // found an element its parent didn't list.
                .accessibilityHidden(true)
                .background {
                    if let selected = model.selectedPhoto, let index = model.photos.firstIndex(of: selected) {
                        let count = model.photos.count
                        SliderElement(title: "Photos", value: Double(index + 1), range: 1...Double(count),
                                      valueText: "\(selected.lastPathComponent), \(index + 1) of \(count)",
                                      set: { model.choose(model.photos[min(max(Int($0.rounded()), 1), count) - 1]) },
                                      move: { model.step(by: $0 ? 1 : -1) })
                    }
                }
            }
            .scrollIndicators(.hidden)
            // Faded out at the strip's ends as the thumbnails go under them, and open under the
            // row, where grown ones reach out of the toolbar.
            .scrollClipDisabled()
            .mask {
                LinearGradient(stops: [.init(color: .black.opacity(1 - endFades[0]), location: 0),
                                       .init(color: .black, location: Self.fade / width),
                                       .init(color: .black, location: 1 - Self.fade / width),
                                       .init(color: .black.opacity(1 - endFades[1]), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .padding(.bottom, -Self.rise)
            }
            .frame(width: width)
            // How much of the row is past each end, up to the fade's length.
            .onScrollGeometryChange(for: [CGFloat].self) { geometry in
                let before = geometry.contentOffset.x
                let after = geometry.contentSize.width - before - geometry.containerSize.width
                return [before, after].map { min(max($0 / Self.fade, 0), 1) }
            } action: { _, fades in
                endFades = fades
            }
            .onChange(of: model.selectedPhoto, initial: true) { old, selected in
                guard let selected else { return }
                // The one clicked stays where it is, under the pointer (``Following``).
                if old != selected, following == .photoClicked(selected) { return }
                following = .openPhoto
                // Gliding from another photo of the strip; at once to the one it opens on, which
                // may be far along it: a folder opens on the photo of it open last.
                withAnimation(reducesMotion || old == selected ? nil : Self.gliding) { scroll.scrollTo(selected, anchor: .center) }
            }
            // To the open photo again as the strip takes its place in the window, or another. The
            // strip of the first photos opened after a launch is made outside the window
            // (macOS 27.2), where it doesn't go to the photo it's told to, and stayed at its start.
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in
                if !isScrolling { goToOpenPhoto(scroll) }
            }
            .onScrollPhaseChange { _, phase in
                isScrolling = phase != .idle
                if phase == .interacting {
                    following = .nothing
                } else if phase == .idle {
                    // After a glide, which going to the photo again would have cut short. Gliding
                    // there, though the strip is nearly always at it: gone to at once, the next
                    // glide went back to where it began for a frame, three frames in (macOS 27.2).
                    withAnimation(reducesMotion ? nil : Self.gliding) { goToOpenPhoto(scroll) }
                }
            }
        }
        // A scroll view of their own for the photos of each opening. Told to go to a photo as its
        // photos are replaced, one stays where it was: past the open photo, at the end of fewer
        // photos than it had (macOS 27.2).
        .id(model.photosOpened)
        // Hidden under the pointer, by the View menu, they aren't told that it left.
        .onDisappear {
            pointerX = nil
            model.hoveredPhoto = nil
        }
        .offset(y: Self.lowered)
        .opacity(model.canChoosePhoto ? 1 : 0.5)
        .disabled(!model.canChoosePhoto)
        // With Full Keyboard Access, the arrow keys step through the photos here too.
        .focusable(interactions: .activate)
        .onMoveCommand { direction in
            switch direction {
            case .left: model.step(by: -1)
            case .right: model.step(by: 1)
            default: break
            }
        }
    }

    /// Puts the open photo in the strip's middle again, if the strip keeps it there
    /// (``Following``).
    private func goToOpenPhoto(_ scroll: ScrollViewProxy) {
        if following == .openPhoto, let selected = model.selectedPhoto {
            scroll.scrollTo(selected, anchor: .center)
        }
    }

    /// How many times its size a thumbnail is drawn whose middle is `distance` along the row from
    /// the pointer: more the nearer, on a bell curve ``reach`` wide, up to ``magnification``
    /// under it.
    fileprivate static func scale(at distance: CGFloat) -> CGFloat {
        // Past four reaches the curve adds less than a twentieth of a point: at its own size
        // exactly, a thumbnail isn't drawn again as the pointer moves.
        guard abs(distance) < 4 * reach else { return 1 }
        return 1 + (magnification - 1) * exp(-distance * distance / (2 * reach * reach))
    }
}

/// A thumbnail as a button: the thumbnail alone, dimmed while it's pressed. The strip dims them
/// all while no photo can be chosen, which a plain button would do again.
private struct ThumbnailButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// Draws one of the strip's thumbnails larger the nearer the pointer is along the row, from the
/// row's head, and over those less near. A modifier, so the thumbnail itself isn't drawn again as
/// the pointer moves.
private struct Magnified: ViewModifier {
    /// The thumbnail's photo, to say which the pointer is on (``UnderPointer``).
    let url: URL
    /// Where the pointer is along the row: nil while it's elsewhere.
    let pointerX: CGFloat?
    /// Whether the thumbnails grow under the pointer: not with Reduce Motion.
    let grows: Bool
    /// How wide the row is.
    let rowWidth: CGFloat
    /// Where the thumbnail is along the row: its own to say, as the thumbnails are as wide as
    /// their photos.
    @State private var span: ClosedRange<CGFloat> = 0...0

    func body(content: Content) -> some View {
        let scale = grows ? pointerX.map { PhotoStrip.scale(at: (span.lowerBound + span.upperBound) / 2 - $0) } ?? 1 : 1
        // Grown, it spreads this far past each of its sides. Within the row's ends: the first
        // photo and the last grow inwards, where the strip's end would cut them.
        let spread = (span.upperBound - span.lowerBound) * (scale - 1) / 2
        let inwards = scale > 1 ? max(0, spread - span.lowerBound) - max(0, span.upperBound + spread - rowWidth) : 0
        // Where it's drawn along the row, and whether that's under the pointer.
        let drawn = (span.lowerBound - spread + inwards)...(span.upperBound + spread + inwards)
        let isUnderPointer = pointerX.map(drawn.contains) == true
        content
            .preference(key: UnderPointer.self, value: isUnderPointer ? UnderPointer.Thumbnail(url: url, scale: scale) : nil)
            .scaleEffect(scale, anchor: .top)
            .offset(x: inwards)
            // Where it's laid out, so measured over the scale and the shift, not under them: there
            // its place is the one it's drawn at, grown and shifted, and at the row's end that
            // place gave another shift, and that one another place, without end. The app hung.
            .onGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
                let frame = geometry.frame(in: .named(PhotoStrip.row))
                return frame.minX...frame.maxX
            } action: { span = $0 }
            // The larger over the smaller.
            .zIndex(scale)
    }
}

/// The thumbnail drawn under the pointer, for the window's title: of those that reach it, the
/// largest, which is drawn over the others and takes the click.
nonisolated private struct UnderPointer: PreferenceKey {
    struct Thumbnail: Equatable {
        let url: URL
        let scale: CGFloat
    }

    static let defaultValue: Thumbnail? = nil

    static func reduce(value: inout Thumbnail?, nextValue: () -> Thumbnail?) {
        guard let next = nextValue(), next.scale > value?.scale ?? 0 else { return }
        value = next
    }
}

/// One of the strip's thumbnails: the photo whole and in its own shape, as large as fits a square
/// of the row's height and no wider than it's drawn, so the space between two is the same
/// whatever their shapes. A grey square until it's made; ringed while it's the one open.
private struct PhotoThumbnail: View {
    let model: PhotoModel
    let url: URL
    let isSelected: Bool
    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale

    /// With the thumbnail the model keeps, if it does: one scrolled back to shows at once.
    init(model: PhotoModel, url: URL, isSelected: Bool) {
        self.model = model
        self.url = url
        self.isSelected = isSelected
        _image = State(initialValue: model.keptThumbnail(of: url))
    }

    var body: some View {
        Group {
            if let image {
                let fitted = PhotoStrip.thumbnailSize / CGFloat(max(image.width, image.height))
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: CGFloat(image.width) * fitted, height: CGFloat(image.height) * fitted)
            } else {
                Rectangle()
                    .fill(.quaternary)
                    .frame(width: PhotoStrip.thumbnailSize, height: PhotoStrip.thumbnailSize)
            }
        }
        // Around the photo, not the square it's fitted to.
        .clipShape(.rect(cornerRadius: 5))
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 5).strokeBorder(.tint, lineWidth: 2)
            }
        }
        // On the row's head, where it grows from; a click under a wide photo is on it too.
        .frame(height: PhotoStrip.thumbnailSize, alignment: .top)
        .contentShape(.rect)
        .task {
            guard image == nil else { return }
            // Sharp at the size it grows to.
            image = await model.thumbnail(of: url, side: PhotoStrip.thumbnailSize * PhotoStrip.magnification,
                                          scale: displayScale)
        }
    }
}
