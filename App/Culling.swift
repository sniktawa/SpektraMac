import SwiftUI

// Culling a shoot, as Lightroom has it: 1–5 stars, a Pick or Reject flag and a colour label on each
// photo of the project, set from the keyboard in Import and Edit, and filtered by.

extension LibraryItem {
    /// Picked to keep, or rejected: Lightroom's flags. No flag is nil.
    enum Flag: String, Codable, Hashable {
        case pick, reject
    }

    /// A colour label, in Lightroom's order and on its keys (6–9; purple has none there either).
    enum ColorLabel: String, Codable, Hashable, CaseIterable, Identifiable {
        case red, yellow, green, blue, purple

        var id: Self { self }
        var title: String { rawValue.capitalized }

        var color: Color {
            switch self {
            case .red: .red
            case .yellow: .yellow
            case .green: .green
            case .blue: .blue
            case .purple: .purple
            }
        }

        /// The key that sets it, if it has one.
        var key: Character? {
            switch self {
            case .red: "6"
            case .yellow: "7"
            case .green: "8"
            case .blue: "9"
            case .purple: nil
            }
        }
    }

    /// The stars, 0 for none.
    var stars: Int { rating ?? 0 }
}

/// Which flags the grid and the filmstrip show.
enum FlagFilter: String, CaseIterable, Identifiable {
    case any = "Any Flag"
    case picks = "Picks"
    case unflagged = "Unflagged"
    case rejects = "Rejects"
    case notRejected = "Hide Rejects"

    var id: Self { self }

    func shows(_ flag: LibraryItem.Flag?) -> Bool {
        switch self {
        case .any: true
        case .picks: flag == .pick
        case .unflagged: flag == nil
        case .rejects: flag == .reject
        case .notRejected: flag != .reject
        }
    }
}

extension LibraryModel {
    /// The photos a rating, a flag or a label is set on: the one in Edit, else those selected.
    var cullTargets: Set<LibraryItem.ID> {
        if step == .edit { return currentID.map { [$0] } ?? [] }
        return selection
    }

    var canCull: Bool { step != .export && !cullTargets.isEmpty }

    /// Whether the culling filters hide anything.
    var isFilteringByCull: Bool { minimumRating > 0 || flagFilter != .any || !labelFilter.isEmpty }

    /// Whether the culling filters show `item`.
    func cullFiltersShow(_ item: LibraryItem) -> Bool {
        item.stars >= minimumRating && flagFilter.shows(item.flag)
            && (labelFilter.isEmpty || item.label.map { labelFilter.contains($0) } == true)
    }

    func clearCullFilters() {
        minimumRating = 0
        flagFilter = .any
        labelFilter = []
    }

    /// Sets the stars of the photos culled, 1–5, or none for 0.
    func setRating(_ stars: Int) {
        let stars = min(5, max(0, stars))
        cull(named: stars == 0 ? "Remove Rating" : "Rate \(stars) Star\(stars == 1 ? "" : "s")") { $0.rating = stars == 0 ? nil : stars }
    }

    /// Flags the photos culled as picked or rejected, or unflags them for nil.
    func setFlag(_ flag: LibraryItem.Flag?) {
        let name = switch flag {
        case .pick: "Flag as Pick"
        case .reject: "Flag as Reject"
        case nil: "Unflag"
        }
        cull(named: name) { $0.flag = flag }
    }

    /// Labels the photos culled, or takes the label off if they all have it already, as pressing its
    /// key again does in Lightroom. Nil takes any label off.
    func setLabel(_ label: LibraryItem.ColorLabel?) {
        let targets = cullTargets
        let allHaveIt = label != nil && items.filter { targets.contains($0.id) }.allSatisfy { $0.label == label }
        let new = allHaveIt ? nil : label
        cull(named: new.map { "Label \($0.title)" } ?? "Remove Label") { $0.label = new }
    }

    /// A key pressed on the grid or the photo, if it's one of the culling keys: 0–5 for the stars, P,
    /// X and U for the flags, 6–9 for the labels. With no modifier but Shift, which rates and moves
    /// on to the next photo whatever Auto Advance says, as Lightroom's does.
    func cull(key: Character, shift: Bool) -> Bool {
        guard canCull else { return false }
        let advances = shift || autoAdvances
        switch key {
        case "0", "1", "2", "3", "4", "5", ")", "!", "@", "#", "$", "%":
            // Shift on a US keyboard types the symbols above the digits.
            let digits: [Character: Int] = [")": 0, "!": 1, "@": 2, "#": 3, "$": 4, "%": 5]
            setRating(digits[key] ?? key.wholeNumberValue ?? 0)
        case "p", "P": setFlag(.pick)
        case "x", "X": setFlag(.reject)
        case "u", "U": setFlag(nil)
        case "6", "^": setLabel(.red)
        case "7", "&": setLabel(.yellow)
        case "8", "*": setLabel(.green)
        case "9", "(": setLabel(.blue)
        default: return false
        }
        if advances { advanceAfterCulling() }
        return true
    }

    /// Changes the photos culled with `change`, as one undo step. In Edit, a photo the filters hide
    /// once it's changed (a reject, with Hide Rejects) gives way to the next one still shown.
    private func cull(named name: String, _ change: (inout LibraryItem) -> Void) {
        let targets = cullTargets
        guard !targets.isEmpty else { return }
        let shownBefore = shownItems
        var before: [LibraryItem.ID: CullMarks] = [:]
        for index in items.indices where targets.contains(items[index].id) {
            let was = CullMarks(items[index])
            change(&items[index])
            if CullMarks(items[index]) != was {
                before[items[index].id] = was
            }
        }
        guard !before.isEmpty else { return }
        scheduleSave()
        status = before.count == 1 ? name : "\(name): \(before.count) photos"
        photos.undoManager?.registerUndo(withTarget: self) { library in
            library.restoreCullMarks(before, named: name)
        }
        photos.undoManager?.setActionName(name)
        leaveHiddenPhoto(shownBefore: shownBefore)
    }

    /// Flags the photos AI Cull picked and rejected, as one undo step, and keeps each photo's score.
    func applyAICull(_ choice: CullChooser.Choice) {
        var before: [LibraryItem.ID: CullMarks] = [:]
        for index in items.indices {
            let id = items[index].id
            if let score = choice.scores[id] {
                items[index].aiScore = score
            }
            let flag: LibraryItem.Flag? = choice.picks.contains(id) ? .pick : choice.rejects.contains(id) ? .reject : nil
            guard let flag, items[index].flag != flag else { continue }
            before[id] = CullMarks(items[index])
            items[index].flag = flag
        }
        scheduleSave()
        status = "AI Cull picked \(choice.picks.count) photo\(choice.picks.count == 1 ? "" : "s")"
        guard !before.isEmpty else { return }
        photos.undoManager?.registerUndo(withTarget: self) { library in
            library.restoreCullMarks(before, named: "AI Cull")
        }
        photos.undoManager?.setActionName("AI Cull")
    }

    /// Puts photos' ratings, flags and labels back as they were, registering Redo.
    private func restoreCullMarks(_ marks: [LibraryItem.ID: CullMarks], named name: String) {
        var current: [LibraryItem.ID: CullMarks] = [:]
        for index in items.indices {
            guard let mark = marks[items[index].id] else { continue }
            current[items[index].id] = CullMarks(items[index])
            mark.apply(to: &items[index])
        }
        scheduleSave()
        photos.undoManager?.registerUndo(withTarget: self) { library in library.restoreCullMarks(current, named: name) }
        photos.undoManager?.setActionName(name)
    }

    /// In Edit, opens the photo after the open one, in the order shown before the change, if the
    /// filters now hide the open one: else the one before it. Edit stays on it if none is left.
    private func leaveHiddenPhoto(shownBefore: [LibraryItem]) {
        guard step == .edit, let currentID, let index = shownBefore.firstIndex(where: { $0.id == currentID }) else { return }
        let shown = Set(shownItems.map(\.id))
        guard !shown.contains(currentID) else { return }
        let next = shownBefore[(index + 1)...].first { shown.contains($0.id) }
            ?? shownBefore[..<index].last { shown.contains($0.id) }
        if let next, let item = items.first(where: { $0.id == next.id }) {
            edit(item)
        }
    }

    /// Moves on after a rating: to the next photo in Edit, and in Import to the one after the only
    /// photo selected. Several selected stay selected.
    func advanceAfterCulling() {
        if step == .edit {
            editNeighbour(1)
        } else if selection.count == 1, let id = selection.first {
            let shown = shownItems
            guard let index = shown.firstIndex(where: { $0.id == id }), shown.indices.contains(index + 1) else { return }
            selection = [shown[index + 1].id]
            primarySelection = shown[index + 1].id
        }
    }
}

/// A photo's rating, flag and label together, for undo.
private struct CullMarks: Equatable {
    var rating: Int?
    var flag: LibraryItem.Flag?
    var label: LibraryItem.ColorLabel?

    init(_ item: LibraryItem) {
        rating = item.rating
        flag = item.flag
        label = item.label
    }

    func apply(to item: inout LibraryItem) {
        item.rating = rating
        item.flag = flag
        item.label = label
    }
}

// MARK: - Views

/// The culling keys on a view that has the keyboard: the grid in Import and the photo in Edit. Not
/// menu shortcuts, which would take the digits from a field being typed in.
struct CullingKeys: ViewModifier {
    @Environment(LibraryModel.self) private var library

    func body(content: Content) -> some View {
        content.onKeyPress(phases: .down) { press in
            // ⌘, ⌥ and ⌃ are the menus' and the system's.
            guard press.modifiers.subtracting([.shift, .capsLock, .numericPad]).isEmpty else { return .ignored }
            // The key itself, whatever Shift makes of it.
            return library.cull(key: press.key.character, shift: press.modifiers.contains(.shift)) ? .handled : .ignored
        }
    }
}

extension View {
    /// 0–5, P, X, U and 6–9 rate, flag and label the photos culled, while this view has the keyboard.
    func cullingKeys() -> some View { modifier(CullingKeys()) }
}

/// A photo's marks on its thumbnail: its flag and label at the top, its stars at the bottom.
struct CullBadges: View {
    let item: LibraryItem
    /// Smaller on the filmstrip's thumbnails.
    var isCompact = false

    var body: some View {
        VStack(alignment: .leading) {
            HStack(spacing: 4) {
                switch item.flag {
                case .pick:
                    badge("flag.fill", tint: .white).help("Pick")
                case .reject:
                    badge("xmark", tint: .red).help("Reject")
                case nil:
                    EmptyView()
                }
                if let label = item.label {
                    Circle()
                        .fill(label.color)
                        .frame(width: isCompact ? 8 : 10, height: isCompact ? 8 : 10)
                        .overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 0.5) }
                        .padding(3)
                        .help("\(label.title) label")
                }
            }
            Spacer(minLength: 0)
            if item.stars > 0 {
                Text(String(repeating: "★", count: item.stars))
                    .font(.system(size: isCompact ? 8 : 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.55), in: Capsule())
                    .accessibilityLabel("\(item.stars) star\(item.stars == 1 ? "" : "s")")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(isCompact ? 5 : 8)
        .allowsHitTesting(false)
    }

    private func badge(_ systemImage: String, tint: Color) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: isCompact ? 7 : 9, weight: .bold))
            .foregroundStyle(tint)
            .padding(isCompact ? 3 : 4)
            .background(.black.opacity(0.55), in: Circle())
    }
}

/// The open photo's stars, flag and label under the canvas in Edit, to click: the keys set the same.
struct CullBar: View {
    var previewItem: LibraryItem? = nil
    @Environment(LibraryModel.self) private var library

    var body: some View {
        @Bindable var library = library
        if let item = previewItem ?? library.currentItem {
            HStack(spacing: 14) {
                HStack(spacing: 2) {
                    ForEach(1...5, id: \.self) { star in
                        Button {
                            // A click on the rating it has takes it off, as in Lightroom.
                            library.setRating(item.stars == star ? 0 : star)
                            if previewItem != nil && library.autoAdvances { library.advanceAfterCulling() }
                        } label: {
                            Image(systemName: star <= item.stars ? "star.fill" : "star")
                                .foregroundStyle(star <= item.stars ? Color.yellow : Color.secondary)
                        }
                        .help("\(star) star\(star == 1 ? "" : "s") (\(star))")
                        .accessibilityLabel("\(star) star\(star == 1 ? "" : "s")")
                    }
                }
                Divider().frame(height: 14)
                HStack(spacing: 6) {
                    Button {
                        library.setFlag(item.flag == .pick ? nil : .pick)
                        if previewItem != nil && library.autoAdvances { library.advanceAfterCulling() }
                    } label: {
                        Image(systemName: item.flag == .pick ? "flag.fill" : "flag")
                            .foregroundStyle(item.flag == .pick ? Color.primary : Color.secondary)
                    }
                    .help("Pick (P)")
                    .accessibilityLabel("Pick")
                    Button {
                        library.setFlag(item.flag == .reject ? nil : .reject)
                        if previewItem != nil && library.autoAdvances { library.advanceAfterCulling() }
                    } label: {
                        Image(systemName: item.flag == .reject ? "xmark.circle.fill" : "xmark.circle")
                            .foregroundStyle(item.flag == .reject ? Color.red : Color.secondary)
                    }
                    .help("Reject (X)")
                    .accessibilityLabel("Reject")
                }
                Divider().frame(height: 14)
                HStack(spacing: 6) {
                    ForEach(LibraryItem.ColorLabel.allCases) { label in
                        Button {
                            library.setLabel(label)
                            if previewItem != nil && library.autoAdvances { library.advanceAfterCulling() }
                        } label: {
                            Circle()
                                .fill(label.color.opacity(item.label == label ? 1 : 0.35))
                                .frame(width: 11, height: 11)
                                .overlay {
                                    Circle().strokeBorder(item.label == label ? Color.primary : .clear, lineWidth: 1.5)
                                }
                        }
                        .help(label.key.map { "\(label.title) (\($0))" } ?? label.title)
                        .accessibilityLabel("\(label.title) label")
                    }
                }
                Spacer()
                Toggle("Auto Advance", isOn: $library.autoAdvances)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .help("Move on to the next photo after each rating, flag or label. Shift with the key does it once.")
            }
            .buttonStyle(.plain)
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background {
                if previewItem == nil { Rectangle().fill(.bar) }
            }
        }
    }
}

/// The culling filters, in a menu on the project bar: the least stars, the flag and the labels shown.
struct CullFilterMenu: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        @Bindable var library = library
        Menu {
            Picker("Rating", selection: $library.minimumRating) {
                Text("Any Rating").tag(0)
                ForEach(1...5, id: \.self) { stars in
                    Text(String(repeating: "★", count: stars) + (stars < 5 ? " and up" : "")).tag(stars)
                }
            }
            .pickerStyle(.inline)
            Picker("Flag", selection: $library.flagFilter) {
                ForEach(FlagFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Section("Label") {
                ForEach(LibraryItem.ColorLabel.allCases) { label in
                    Toggle(label.title, isOn: Binding { library.labelFilter.contains(label) } set: { shows in
                        if shows { library.labelFilter.insert(label) } else { library.labelFilter.remove(label) }
                    })
                }
            }
            Divider()
            Button("Show All") { library.clearCullFilters() }
                .disabled(!library.isFilteringByCull)
        } label: {
            Label("Cull", systemImage: library.isFilteringByCull ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .fixedSize()
        .help("Show photos by their stars, flag and label")
    }
}

/// Photo › Rating, Flag and Label: the keys' commands, for the menu bar. Their keys are in the
/// titles, not shortcuts of the menu's: those would take the digits from a field being typed in.
struct CullCommands: View {
    let library: LibraryModel

    var body: some View {
        Menu("Rating") {
            Button("None  (0)") { library.setRating(0) }
            ForEach(1...5, id: \.self) { stars in
                Button("\(String(repeating: "★", count: stars))  (\(stars))") { library.setRating(stars) }
            }
        }
        .disabled(!library.canCull)
        Menu("Flag") {
            Button("Pick  (P)") { library.setFlag(.pick) }
            Button("Reject  (X)") { library.setFlag(.reject) }
            Button("Unflag  (U)") { library.setFlag(nil) }
        }
        .disabled(!library.canCull)
        Menu("Color Label") {
            ForEach(LibraryItem.ColorLabel.allCases) { label in
                Button(label.key.map { "\(label.title)  (\($0))" } ?? label.title) { library.setLabel(label) }
            }
            Divider()
            Button("None") { library.setLabel(nil) }
        }
        .disabled(!library.canCull)
        Toggle("Auto Advance", isOn: Binding { library.autoAdvances } set: { library.autoAdvances = $0 })
    }
}
