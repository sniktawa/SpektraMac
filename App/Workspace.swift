import SpektraEngine
import SwiftUI
import UniformTypeIdentifiers

/// The window: Import › Edit › Export in the toolbar's middle, and the step's own view below.
struct WorkspaceView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        @Bindable var model = library.photos
        Group {
            switch library.step {
            case .importing: LibraryView()
            case .edit: ContentView()
            case .export: ExportView()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                StepPicker()
            }
        }
        .frame(minWidth: 820, minHeight: 560)
        // File › Open Without Importing…: photos, or a folder for the photos in it, opened together
        // on the toolbar's strip of thumbnails and left out of the project. Starting in the app's
        // folder, this panel alone: the panels below are outside it.
        .fileImporter(isPresented: $model.isImporting, allowedContentTypes: [.image, .folder],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                model.open(urls)
                library.showOpenedTogether()
            case .failure(let error): model.importFailed(error)
            }
        }
        .fileDialogDefaultDirectory(PhotoModel.homeFolder)
        .fileExporter(isPresented: $model.isExportingLUT, item: model.lutFile, contentTypes: [PhotoModel.cubeType],
                      defaultFilename: model.lutFile?.title) { model.lutExported($0) }
        // The LUT panel's note, while it's the one open: the photos' panel is inside this too, and
        // the LUT's file stays after its export. The panels below are outside it.
        .fileDialogMessage(model.isExportingLUT ? (model.lutFile?.message ?? "") : "")
        .fileExporter(isPresented: $model.isSavingPreset, item: model.presetFile, contentTypes: [.json],
                      defaultFilename: model.presetFile?.filename) { model.presetSaved($0) }
        .fileImporter(isPresented: $model.isImportingPreset, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): model.openPreset(url)
            case .failure(let error): model.importFailed(error)
            }
        }
        .sheet(item: Bindable(library).groupsSheet) { GroupsSheetView(purpose: $0) }
        .sheet(isPresented: Bindable(library).showsImportOptions, onDismiss: {
            if library.browseAfterDismiss {
                library.browseAfterDismiss = false
                library.browseForPhotos()
            }
        }) {
            ImportOptions().environment(library)
        }
        .sheet(isPresented: Bindable(library).showsAICull) {
            AICullSheet()
                // Its run goes on if it's closed, but not unseen: it can't be while it runs.
                .interactiveDismissDisabled(library.aiCull.isRunning)
        }
        // Here rather than in Edit, so pasting edits and presets in Import can be undone too.
        .onChange(of: undoManager, initial: true) { _, undoManager in
            library.photos.undoManager = undoManager
        }
        // Here rather than in Edit, so what fails in Import or Export says so too.
        .alert(library.photos.failure?.title ?? "",
               isPresented: Binding { library.photos.failure != nil } set: { if !$0 { library.photos.failure = nil } },
               presenting: library.photos.failure) { _ in
        } message: { failure in
            Text(failure.message)
        }
    }
}

private struct ImportOptions: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 16) {
            Label("Import Photos", systemImage: "photo.stack").font(.title2.bold())
            Text("Drag photos or folders here from Finder")
                .frame(maxWidth: .infinity, minHeight: 96)
                .background(.tint.opacity(targeted ? 0.18 : 0.05), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary, style: StrokeStyle(dash: [5])))
                .dropDestination(for: URL.self) { urls, _ in
                    guard !urls.isEmpty else { return false }
                    let edit = library.editAfterImport
                    dismiss()
                    Task { await library.importPhotos(urls, edit: edit) }
                    return true
                } isTargeted: { targeted = $0 }
            Text("A network drive is mounted. If it stops responding, Browse can freeze while macOS checks folders. Drag local files here to skip that check.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Browse…") {
                    library.browseAfterDismiss = true
                    dismiss()
                }
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

/// Import › Edit › Export, as the original Spektrafilm app has it.
private struct StepPicker: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        HStack(spacing: 4) {
            ForEach(WorkflowStep.allCases) { step in
                if step != .importing {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                Button {
                    library.go(to: step)
                } label: {
                    Label(step.rawValue, systemImage: step.systemImage)
                        .labelStyle(.titleAndIcon)
                        .frame(minWidth: 84)
                }
                .buttonStyle(.bordered)
                .tint(library.step == step ? .accentColor : nil)
                .disabled(step == .edit && library.items.isEmpty)
                .keyboardShortcut(KeyEquivalent(Character("\(WorkflowStep.allCases.firstIndex(of: step)! + 1)")),
                                  modifiers: [.command, .control])
                .help("\(step.rawValue) (⌃⌘\(WorkflowStep.allCases.firstIndex(of: step)! + 1))")
            }
        }
    }
}

// MARK: - Import: the project's photos

struct LibraryView: View {
    @Environment(LibraryModel.self) private var library
    @State private var isDropTargeted = false
    /// The photo a ⇧-click selects the run from: the last one clicked.
    @State private var selectionAnchor: LibraryItem.ID?
    /// The grid has the keyboard: for the culling keys, ⌘A, ⌘C, Return and Delete. It takes it as
    /// Import shows and at a click on a photo, as nothing in the grid takes it otherwise.
    @FocusState private var gridHasKeyboard: Bool
    @State private var previewing = false
    @State private var columns = 1
    @AppStorage("exportScope") private var exportScope = ExportView.Scope.edited.rawValue

    var body: some View {
        @Bindable var library = library
        VStack(spacing: 0) {
            projectBar
            Divider()
            Group {
                if library.items.isEmpty {
                    ContentUnavailableView {
                        Label("No photos in this project", systemImage: "photo.stack")
                    } description: {
                        Text("Import photos or whole folders of scans, or drop them here.")
                    } actions: {
                        Button("Import Photos…", systemImage: "plus") { library.presentImport() }
                    }
                } else {
                    grid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                        .padding(6)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                Task { await library.importPhotos(urls) }
                return true
            } isTargeted: { isDropTargeted = $0 }
            Divider()
            statusBar
        }
        .navigationTitle(library.projectName)
        .navigationSubtitle("\(library.items.count) photos")
    }

    private var projectBar: some View {
        @Bindable var library = library
        return HStack(spacing: 8) {
            Text(library.projectName)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .padding(.trailing, 6)
            Button("New", systemImage: "doc.badge.plus") { library.newProject() }
            Button("Open", systemImage: "folder") { library.openProject() }
            Button("Save", systemImage: "square.and.arrow.down") { library.saveProject() }
            Button("Import Photos", systemImage: "plus") { library.presentImport() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Spacer()
            Picker("Filter", selection: $library.filter) {
                ForEach(LibraryModel.Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            Button("AI Cull", systemImage: "sparkles") { library.showsAICull = true }
                .disabled(library.items.isEmpty)
                .help("Let this Mac pick the best frames: the sharpest, best-looking one of each burst")
            CullFilterMenu()
            Picker("Sort", selection: $library.sort) {
                ForEach(LibraryModel.Sort.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize()
            Slider(value: $library.thumbnailSize, in: 110...360)
                .frame(width: 110)
                .help("Thumbnail size")
        }
        .controlSize(.regular)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var grid: some View {
        let shown = library.shownItems
        let cellSize = library.thumbnailSize
        let active = shown.firstIndex { $0.id == library.primarySelection && library.selection.contains($0.id) }
            ?? shown.firstIndex { library.selection.contains($0.id) }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: library.thumbnailSize), spacing: 14)], spacing: 14) {
                    ForEach(shown) { item in
                        ThumbnailCell(item: item, size: library.thumbnailSize,
                                      isSelected: library.selection.contains(item.id))
                            // One gesture, not a double tap and a single one: the single one would wait out
                            // the double-click time, by which ⌘ or ⇧ may be let go.
                            .onTapGesture {
                                let event = NSApp.currentEvent
                                if event?.clickCount == 2 {
                                    library.edit(item)
                                } else {
                                    select(item, in: shown, modifiers: event?.modifierFlags ?? [])
                                }
                                gridHasKeyboard = true
                            }
                            .contextMenu { menu(for: item) }
                            .id(item.id)
                    }
                }
                .onGeometryChange(for: Int.self) { geometry in
                    max(1, Int((geometry.size.width + 14) / (cellSize + 14)))
                } action: { columns = $0 }
                .padding(14)
            }
            .scrollDisabled(previewing)
            .onChange(of: library.primarySelection) { _, id in
                guard let id, library.selection == [id] else { return }
                selectionAnchor = id
                proxy.scrollTo(id)
            }
            .onChange(of: shown.map(\.id)) { previous, visible in
                // A new mark can hide this frame. Continue at its old position.
                guard previewing, let id = library.primarySelection, !visible.contains(id) else { return }
                guard !visible.isEmpty, let index = previous.firstIndex(of: id) else {
                    previewing = false
                    return
                }
                select(shown[min(index, visible.count - 1)], in: shown, modifiers: [])
            }
            .overlay {
                if previewing, let active {
                    ImportPreview(item: shown[active], index: active, count: shown.count,
                                  neighbours: [active + 1, active - 1].filter(shown.indices.contains).map { shown[$0] }) { offset in
                        library.moveInGrid(by: offset, among: shown)
                        gridHasKeyboard = true
                    } close: {
                        previewing = false
                        gridHasKeyboard = true
                    }
                }
            }
            .onAppear {
                if let id = library.primarySelection, library.selection.contains(id) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
        }
        .background(.black.opacity(0.03))
        .focusable()
        .focusEffectDisabled()
        .focused($gridHasKeyboard)
        .onAppear { gridHasKeyboard = true }
        .onMoveCommand { direction in
            switch direction {
            case .left: library.moveInGrid(by: -1, among: shown)
            case .right: library.moveInGrid(by: 1, among: shown)
            case .up: library.moveInGrid(by: -columns, among: shown)
            case .down: library.moveInGrid(by: columns, among: shown)
            default: break
            }
        }
        .onKeyPress(.space, phases: .down) { press in
            guard press.modifiers.subtracting(.capsLock).isEmpty, let active else { return .ignored }
            if !previewing {
                // Preview marks always apply to just the displayed frame.
                select(shown[active], in: shown, modifiers: [])
            }
            previewing.toggle()
            return .handled
        }
        .onKeyPress(.escape) {
            guard previewing else { return .ignored }
            previewing = false
            return .handled
        }
        .onKeyPress(characters: ["a"]) { press in
            guard !previewing else { return .handled }
            guard press.modifiers == .command else { return .ignored }
            library.selection = Set(shown.map(\.id))
            return .handled
        }
        .cullingKeys()
        .onKeyPress(.return) {
            guard shown.contains(where: { library.selection.contains($0.id) }) else { return .ignored }
            library.go(to: .edit)
            return .handled
        }
        .onDeleteCommand { if !previewing { library.remove(library.selection) } }
    }

    /// Click selects one, ⌘-click adds or removes, ⇧-click selects the run from the last one clicked.
    private func select(_ item: LibraryItem, in shown: [LibraryItem], modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            if library.selection.contains(item.id) { library.selection.remove(item.id) } else { library.selection.insert(item.id) }
            selectionAnchor = item.id
        } else if modifiers.contains(.shift),
                  let anchor = shown.firstIndex(where: { $0.id == selectionAnchor })
                      ?? shown.firstIndex(where: { library.selection.contains($0.id) }),
                  let index = shown.firstIndex(of: item) {
            library.selection.formUnion(shown[min(anchor, index)...max(anchor, index)].map(\.id))
        } else {
            library.selection = [item.id]
            selectionAnchor = item.id
        }
        library.primarySelection = library.selection.contains(item.id) ? item.id : shown.first { library.selection.contains($0.id) }?.id
    }

    @ViewBuilder private func menu(for item: LibraryItem) -> some View {
        let ids = library.selection.contains(item.id) ? library.selection : [item.id]
        Button("Edit") { library.edit(item) }
        Button("Export \(ids.count == 1 ? "Photo" : "\(ids.count) Photos")…") {
            library.selection = ids
            exportScope = ExportView.Scope.selected.rawValue
            library.go(to: .export)
        }
        Button("Select All") { library.selection = Set(library.shownItems.map(\.id)) }
        Button("Show in Finder") { library.showInFinder(ids) }
        Divider()
        Menu("Rating") {
            Button("None") { library.selection = ids; library.setRating(0) }
            ForEach(1...5, id: \.self) { stars in
                Button(String(repeating: "★", count: stars)) { library.selection = ids; library.setRating(stars) }
            }
        }
        Menu("Flag") {
            Button("Pick") { library.selection = ids; library.setFlag(.pick) }
            Button("Reject") { library.selection = ids; library.setFlag(.reject) }
            Button("Unflag") { library.selection = ids; library.setFlag(nil) }
        }
        Menu("Color Label") {
            ForEach(LibraryItem.ColorLabel.allCases) { label in
                Button(label.title) { library.selection = ids; library.setLabel(label) }
            }
            Button("None") { library.selection = ids; library.setLabel(nil) }
        }
        Divider()
        Button("Copy Edits") { library.selection = ids; library.copyEdits() }
            .disabled(ids.count != 1)
        Button("Paste Edits") { library.selection = ids; library.pasteEdits() }
            .disabled(library.copiedEdits == nil)
        Menu("Apply Preset") {
            ForEach(library.presets.presets) { preset in
                Button(preset.name) { library.selection = ids; library.applyPreset(preset) }
            }
        }
        .disabled(library.presets.presets.isEmpty)
        Divider()
        Button("Reset Settings") { library.resetSettings(ids) }
            .disabled(!library.items.contains { ids.contains($0.id) && $0.isEdited })
        Button("Remove from Project", role: .destructive) { library.remove(ids) }
    }

    private var statusBar: some View {
        HStack(spacing: 14) {
            Text("\(library.shownItems.count) images").fontWeight(.medium)
            Text("\(library.selection.count) selected").foregroundStyle(.secondary)
            if !library.selection.isEmpty {
                Text(previewing ? "Space to close" : "Space to preview").foregroundStyle(.secondary)
            }
            Spacer()
            if library.isImporting { ProgressView().controlSize(.small) }
            Text(library.status).foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// A temporary view of the original, independent of the photo loaded in Edit.
private struct ImportPreview: View {
    @Environment(LibraryModel.self) private var library
    let item: LibraryItem
    let index: Int
    let count: Int
    let neighbours: [LibraryItem]
    @State private var cache = ImportPreviewCache()
    @State private var zoomed = false
    let move: (Int) -> Void
    let close: () -> Void

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(Color.black.opacity(0.32))
                .onTapGesture(perform: close)
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Button("Previous photo", systemImage: "chevron.left") { move(-1) }
                        .disabled(index == 0)
                    Text("\(index + 1) / \(count)").monospacedDigit().foregroundStyle(.secondary)
                    Button("Next photo", systemImage: "chevron.right") { move(1) }
                        .disabled(index + 1 == count)
                    Divider().frame(height: 16)
                    Text(item.name).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                    if item.isEdited { Text("Original").foregroundStyle(.secondary) }
                    Button(zoomed ? "Fit" : "100%") { zoomed.toggle() }
                        .keyboardShortcut("z", modifiers: [])
                        .help("Toggle actual pixels (Z). Double-click to inspect a detail, drag to pan.")
                    Button("Close preview", systemImage: "xmark", action: close)
                        .help("Close preview (Space or Esc)")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(.horizontal, 16)
                .frame(height: 38)
                .glassEffect(.regular, in: Capsule())

                PreviewPhoto(item: item, neighbours: neighbours, cache: cache, zoomed: $zoomed)
                    .id(item.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                CullBar(previewItem: item)
                    .frame(width: 494, height: 46)
                    .padding(.horizontal, 8)
                    .glassEffect(.regular, in: Capsule())
            }
            .padding(18)
        }
        .environment(\.colorScheme, .dark)
    }
}

private struct PreviewPhoto: View {
    @Environment(LibraryModel.self) private var library
    @Environment(\.displayScale) private var scale
    let item: LibraryItem
    let neighbours: [LibraryItem]
    let cache: ImportPreviewCache
    @Binding var zoomed: Bool
    @State private var image: CGImage?
    @State private var full: CGImage?
    @State private var finished = false
    @State private var failedZoom = false
    @State private var focus = CGPoint(x: 0.5, y: 0.5)
    @GestureState private var drag = CGSize.zero

    var body: some View {
        ZStack {
            if let picture = full ?? image ?? library.thumbnails[item.id] {
                GeometryReader { geometry in
                    let bounds = geometry.size
                    let pixels = CGSize(width: picture.width, height: picture.height)
                    let ratio = full == nil ? min(bounds.width / pixels.width, bounds.height / pixels.height) : 1 / scale
                    let size = CGSize(width: pixels.width * ratio, height: pixels.height * ratio)
                    let origin = offset(size, in: bounds, by: drag)
                    Image(decorative: picture, scale: scale)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: size.width, height: size.height)
                        .offset(x: origin.x, y: origin.y)
                        .accessibilityLabel(item.name)
                        .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { point in
                            if !zoomed {
                                focus = CGPoint(x: (point.x - origin.x) / max(1, size.width),
                                                y: (point.y - origin.y) / max(1, size.height))
                            }
                            zoomed.toggle()
                        }
                        .gesture(DragGesture().updating($drag) { value, state, _ in
                            state = value.translation
                        }.onEnded { value in
                            guard full != nil else { return }
                            let end = offset(size, in: bounds, by: value.translation)
                            focus = CGPoint(x: (bounds.width / 2 - end.x) / size.width,
                                            y: (bounds.height / 2 - end.y) / size.height)
                        })
                }
                .clipped()
            }
            if failedZoom || (finished && image == nil && full == nil && !zoomed) {
                Text(failedZoom ? "Full resolution unavailable" : "Preview unavailable")
                    .padding(10).background(.regularMaterial, in: Capsule())
            } else if zoomed ? full == nil : (image == nil && library.thumbnails[item.id] == nil) {
                ProgressView()
            }
        }
        .task {
            if let hit = await cache.cached(item.id) {
                image = hit
            } else {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                image = await cache.image(id: item.id, bookmark: item.bookmark)
            }
            finished = true
            do { try await Task.sleep(for: .milliseconds(60)) } catch { return }
            for next in neighbours {
                guard !Task.isCancelled, !zoomed else { break }
                _ = await cache.image(id: next.id, bookmark: next.bookmark)
            }
        }
        .task(id: zoomed) {
            failedZoom = false
            guard zoomed else {
                full = nil
                focus = CGPoint(x: 0.5, y: 0.5)
                return
            }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            let result = await cache.image(id: item.id, bookmark: item.bookmark, fullSize: true)
            guard !Task.isCancelled else { return }
            full = result
            failedZoom = result == nil
        }
    }

    private func offset(_ size: CGSize, in bounds: CGSize, by translation: CGSize) -> CGPoint {
        func axis(_ length: CGFloat, _ viewport: CGFloat, _ anchor: CGFloat, _ delta: CGFloat) -> CGFloat {
            let gap = viewport - length
            guard full != nil, gap < 0 else { return gap / 2 }
            return (max(gap, min(0, viewport / 2 - anchor * length + delta)) * scale).rounded() / scale
        }
        return CGPoint(x: axis(size.width, bounds.width, focus.x, translation.width),
                       y: axis(size.height, bounds.height, focus.y, translation.height))
    }
}

/// A photo in the grid or the filmstrip: its thumbnail (the edit's look once edited), its name, and
/// a mark if it has settings of its own.
struct ThumbnailCell: View {
    @Environment(LibraryModel.self) private var library
    let item: LibraryItem
    let size: Double
    let isSelected: Bool
    var showsName = true

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5))
                if let image = library.thumbnails[item.id] {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .aspectRatio(contentMode: .fit)
                        .padding(6)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: size, height: size * (showsName ? 0.8 : 0.72))
            // A reject is dimmed, as in Lightroom's grid.
            .opacity(item.flag == .reject ? 0.45 : 1)
            .overlay { CullBadges(item: item, isCompact: !showsName) }
            .overlay(alignment: .topTrailing) {
                if item.isEdited {
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption2.weight(.bold))
                        .padding(4)
                        .background(.thinMaterial, in: Circle())
                        .padding(8)
                        .help("Has its own settings")
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(isSelected ? Color.accentColor : .clear, lineWidth: 3)
            }
            if showsName {
                Text(item.name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .frame(width: size)
        .contentShape(Rectangle())
        .onAppear { library.showThumbnail(for: item) }
        .onDisappear { library.hideThumbnail(item.id) }
    }
}

// MARK: - Edit: the filmstrip under the photo

struct Filmstrip: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let shown = library.shownItems
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(shown) { item in
                        ThumbnailCell(item: item, size: 96, isSelected: item.id == library.currentID, showsName: false)
                            .id(item.id)
                            .onTapGesture { library.edit(item) }
                            .help(item.name)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
            .onChange(of: library.currentID, initial: true) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(height: 84)
        .background(.bar)
    }
}

// MARK: - Export: the edited photos, rendered

struct ExportView: View {
    @Environment(LibraryModel.self) private var library
    @Environment(PhotoModel.self) private var photos

    enum Scope: String, CaseIterable, Identifiable {
        case selected = "Selected Photos", edited = "Edited Photos", picks = "Picked Photos", all = "All Photos"
        var id: Self { self }
    }

    enum Format: String, CaseIterable, Identifiable {
        case jpeg = "JPEG", tiff = "TIFF (16-bit)", png = "PNG (16-bit)"
        var id: Self { self }
        var type: UTType {
            switch self {
            case .jpeg: .jpeg
            case .tiff: .tiff
            case .png: .png
            }
        }
    }

    @AppStorage("exportScope") private var scope = Scope.edited
    @AppStorage("exportFormat") private var format = Format.jpeg
    @AppStorage("exportAddsFilmName") private var addsFilmName = true
    /// The folder last exported to, kept between launches as a security-scoped bookmark.
    @AppStorage("exportFolder") private var folderBookmark: Data?
    @State private var folder: URL?
    @State private var result: String?
    @State private var exportedFolder: URL?

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 24) {
                settings
                    .frame(width: 320)
                Divider()
                preview
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .navigationTitle(library.projectName)
        .navigationSubtitle("Export")
        .onAppear {
            guard folder == nil, let folderBookmark else { return }
            var isStale = false
            if let url = try? URL(resolvingBookmarkData: folderBookmark, options: .withSecurityScope, bookmarkDataIsStale: &isStale),
               url.startAccessingSecurityScopedResource() {
                folder = url
            }
        }
    }

    private var jobs: [LibraryItem] {
        switch scope {
        case .selected: library.shownItems.filter { library.selection.contains($0.id) }
        case .edited: library.shownItems.filter(\.isEdited)
        case .picks: library.shownItems.filter { $0.flag == .pick }
        case .all: library.shownItems
        }
    }

    /// What to do about there being nothing to export, for the scope chosen.
    private var emptyNote: String {
        switch scope {
        case .selected: "Select photos in Import: ⌘-click to add one, ⇧-click for a run, ⌘A for all."
        case .picks: "Flag photos as picks first: P in Import or Edit."
        case .edited, .all: library.isFilteringByCull ? "The Cull filter hides every photo." : "Edit a photo first."
        }
    }

    private var settings: some View {
        Form {
            Picker("Photos", selection: $scope) {
                ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Format", selection: $format) {
                ForEach(Format.allCases) { Text($0.rawValue).tag($0) }
            }
            Toggle("Add the film's name to file names", isOn: $addsFilmName)
            LabeledContent("Folder") {
                HStack {
                    Text(folder?.lastPathComponent ?? "None chosen")
                        .foregroundStyle(folder == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…") { chooseFolder() }
                }
            }
            Section {
                if let phase = photos.savePhase {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(phase).lineLimit(2)
                    }
                    Button("Cancel") { photos.cancel() }
                } else {
                    Button {
                        export()
                    } label: {
                        Label("Export \(jobs.count) Photo\(jobs.count == 1 ? "" : "s")", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(jobs.isEmpty)
                }
                if let result {
                    Text(result).foregroundStyle(.secondary)
                    if let exportedFolder {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exportedFolder]) }
                    }
                }
            } footer: {
                Text("Each photo renders at full resolution with its own settings. Photos you haven't edited use the film's default settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var preview: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 10)], spacing: 10) {
                ForEach(jobs) { item in
                    ThumbnailCell(item: item, size: 130, isSelected: false)
                }
            }
        }
        .overlay {
            if jobs.isEmpty {
                ContentUnavailableView("Nothing to export", systemImage: "photo.on.rectangle",
                                       description: Text(emptyNote))
            }
        }
    }

    /// Asks for the folder to export to, then exports if `exportAfter`.
    private func chooseFolder(exportAfter: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        Task {
            let response = if let window = NSApp.keyWindow { await panel.beginSheetModal(for: window) } else { await panel.begin() }
            guard response == .OK, let url = panel.url else { return }
            folder = url
            folderBookmark = try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            if exportAfter { export() }
        }
    }

    private func export() {
        guard let folder else { chooseFolder(exportAfter: true); return }
        let fallback = photos.startingControls()
        let list: [PhotoModel.ExportJob] = jobs.compactMap { item in
            guard let url = library.url(of: item) else { return nil }
            let controls = item.controlsPreset.flatMap { try? Controls(preset: $0) } ?? fallback
            let base = (item.name as NSString).deletingPathExtension
            let name = addsFilmName ? "\(base) – \(photos.filmName(of: controls))" : base
            return PhotoModel.ExportJob(url: url, controls: controls, exposure: item.savedExposure, name: name)
        }
        result = nil
        Task {
            let written = await photos.exportPhotos(list, to: folder, as: format.type)
            result = written == list.count
                ? "Exported \(written) photo\(written == 1 ? "" : "s") to \(folder.lastPathComponent)."
                : "Exported \(written) of \(list.count) to \(folder.lastPathComponent). The Log says why the rest failed."
            exportedFolder = written > 0 ? folder : nil
        }
    }
}
