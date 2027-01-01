import AppKit
import Foundation
import ImageIO
import Observation
import SpektraEngine
import UniformTypeIdentifiers
import os

/// The window's three steps, as the toolbar shows them: Import (the project's photos), Edit (one
/// photo on film) and Export (the edited photos, rendered).
enum WorkflowStep: String, CaseIterable, Identifiable {
    case importing = "Import"
    case edit = "Edit"
    case export = "Export"

    var id: Self { self }

    var systemImage: String {
        switch self {
        case .importing: "square.and.arrow.down.on.square"
        case .edit: "slider.horizontal.3"
        case .export: "square.and.arrow.up"
        }
    }
}

/// A photo in a project: where it is (a security-scoped bookmark, so the sandboxed app can open it
/// again after a relaunch) and its own settings once it has been edited.
struct LibraryItem: Codable, Identifiable, Hashable {
    var id = UUID()
    var bookmark: Data
    var name: String
    /// Where it was when imported or last found, shown when the bookmark no longer resolves.
    var path: String
    var importDate: Date
    /// The photo's settings (``Controls/preset()``), once changed in Edit; nil carries over the last.
    var controlsPreset: Data?
    var exposure: ProjectExposure?
    /// Its stars, 1–5, a Pick or Reject flag and a colour label, for culling (Culling.swift): each
    /// nil until it's set, and in projects saved before there were any.
    var rating: Int?
    var flag: Flag?
    var label: ColorLabel?
    /// How AI Cull scored it, 0 to 1 (AICull.swift): nil until it has.
    var aiScore: Double?

    var savedExposure: ProjectExposure {
        if let exposure { return exposure }
        return controlsPreset.flatMap(ProjectExposure.legacy) ?? .asShot
    }

    var isEdited: Bool { controlsPreset != nil }
}

/// Older projects saved a metering mark plus an offset. Resolve it on the source pixels,
/// including when an older photo goes straight to batch export.
private struct LegacyExposure: Decodable {
    let exposureMark: Int
    let exposureOffsetEV: Double
}

struct ProjectExposure: Codable, Hashable {
    var offset: Double
    var mark: Int?
    static let asShot = ProjectExposure(offset: 0)

    static func legacy(_ data: Data) -> ProjectExposure? {
        guard let old = try? JSONDecoder().decode(LegacyExposure.self, from: data) else { return nil }
        return ProjectExposure(offset: old.exposureOffsetEV, mark: old.exposureMark)
    }

    func stops(in readings: MeteringReadings) -> Double {
        guard let mark, MeteringMark(rawValue: mark) != nil else { return offset }
        return offset + (readings.ev.prefix(mark + 1).compactMap { $0 }.last ?? 0)
    }
}

/// A project as it's saved: a JSON file of its photos.
private struct ProjectFile: Codable {
    var version = 1
    var name: String
    var items: [LibraryItem]
}

/// The project's photos, their thumbnails and the window's step. Each photo keeps its own settings:
/// opening one in Edit applies them, and every change there is stored back (``PhotoModel/onControlsChanged``).
@MainActor
@Observable
final class LibraryModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", edited = "Edited", unedited = "Not Edited"
        var id: Self { self }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case importDate = "Import Date", name = "File Name", aiScore = "AI Score"
        var id: Self { self }
    }

    nonisolated static let projectExtension = "spektramac"
    /// macOS declares no type for project files, so the panels get a dynamic one.
    static let projectType = UTType(filenameExtension: projectExtension, conformingTo: .json) ?? .json
    /// What the Open Project panel takes: a project file as macOS itself types one, by its extension
    /// alone, which isn't the type above (that one says it's JSON, and the panel greyed projects
    /// out for not matching it), with the type above and plain JSON files.
    static let openableProjectTypes: [UTType] = [UTType(filenameExtension: projectExtension), projectType, UTType.json].compactMap { $0 }

    var step: WorkflowStep = .importing
    private(set) var projectName = "Default Project"
    /// Set only here, and by pasting edits and applying presets (Presets.swift).
    var items: [LibraryItem] = []
    var selection: Set<LibraryItem.ID> = []
    /// The most recently chosen thumbnail within a multiple selection.
    var primarySelection: LibraryItem.ID?
    /// Navigate the visible grid without opening the editor or loading a full-size photo.
    func moveInGrid(by offset: Int, among shown: [LibraryItem]) {
        guard !shown.isEmpty else { return }
        let index = shown.firstIndex { $0.id == primarySelection && selection.contains($0.id) }
            ?? shown.firstIndex { selection.contains($0.id) }
        let destination = index.map { $0 + offset } ?? 0
        guard shown.indices.contains(destination) else { return }
        let id = shown[destination].id
        primarySelection = id
        selection = [id]
    }

    /// The photo open in Edit.
    private(set) var currentID: LibraryItem.ID?
    var filter: Filter = .all
    var sort: Sort = .importDate
    /// The culling filters (Culling.swift): the least stars shown, 0 for any, the flags shown, and
    /// the labels shown, none for any.
    var minimumRating = 0
    var flagFilter = FlagFilter.any
    var labelFilter: Set<LibraryItem.ColorLabel> = []
    /// Whether a rating, a flag or a label moves on to the next photo, as Lightroom's Auto Advance.
    var autoAdvances = UserDefaults.standard.bool(forKey: "cullAutoAdvances") {
        didSet { UserDefaults.standard.set(autoAdvances, forKey: "cullAutoAdvances") }
    }
    /// The thumbnails' size in the grid, in points.
    var thumbnailSize: Double = 180
    private(set) var thumbnails: [LibraryItem.ID: CGImage] = [:]
    /// What the library is doing, for the status bar.
    var status = ""
    private(set) var isImporting = false
    private var presentingImport = false

    let photos: PhotoModel
    let presets = PresetLibrary()
    /// AI Cull's run over the photos (AICull.swift), and whether its sheet is up.
    let aiCull = AICull()
    var showsAICull = false
    /// The edits Copy Edits took, for Paste.
    var copiedEdits: (controls: Controls, exposure: ProjectExposure, groups: Set<PhotoModel.Adjustment>)?
    /// The Copy Edits or Save Preset sheet, while it's up.
    var groupsSheet: GroupsSheet?
    /// Where the project is saved: the default project in the app's own folder until one is chosen.
    private var projectURL: URL
    @ObservationIgnored private var resolvedURLs: [LibraryItem.ID: URL] = [:]
    @ObservationIgnored private var saveScheduled = false
    @ObservationIgnored private var loadingThumbnails: Set<LibraryItem.ID> = []
    private let logger = Logger(subsystem: "nainajnahO.SpektraMac", category: "library")

    private static let lastProjectKey = "lastProjectBookmark"
    nonisolated static let thumbnailPixels = 480

    /// `project` is for the tests: a project file of their own, in place of the one open last.
    init(photos: PhotoModel, project: URL? = nil) {
        self.photos = photos
        projectURL = project ?? (AppDelegate.isUITesting
            ? URL.temporaryDirectory.appending(path: "UITest-\(UUID()).spektraproject")
            : Self.defaultProjectURL)
        if project == nil, !AppDelegate.isUITesting, let data = UserDefaults.standard.data(forKey: Self.lastProjectKey),
           let url = Self.resolve(data) {
            projectURL = url
        }
        load(from: projectURL)
        photos.onControlsChanged = { [weak self] url, controls, exposure in self?.store(controls, exposure: exposure, for: url) }
        photos.onFinishedRender = { [weak self] url, image in self?.storeRenderedThumbnail(image, for: url) }
        // A photo opened without importing it isn't the project's: none of them is the open one.
        photos.onPhotoOpened = { [weak self] url in
            guard let self, itemIndex(for: url) == nil else { return }
            currentID = nil
        }
    }

    // MARK: Showing

    /// The photos the grid and the filmstrip show, filtered and sorted.
    var shownItems: [LibraryItem] {
        let byEdit = switch filter {
        case .all: items
        case .edited: items.filter(\.isEdited)
        case .unedited: items.filter { !$0.isEdited }
        }
        let filtered = isFilteringByCull ? byEdit.filter { cullFiltersShow($0) } : byEdit
        return switch sort {
        case .importDate: filtered.sorted { ($0.importDate, $0.name) < ($1.importDate, $1.name) }
        case .name: filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        // The best first, and those AI Cull hasn't scored last, by name.
        case .aiScore: filtered.sorted {
            let (one, other) = ($0.aiScore ?? -1, $1.aiScore ?? -1)
            return one != other ? one > other : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        }
    }

    var currentItem: LibraryItem? { items.first { $0.id == currentID } }

    /// Opens `item` in Edit with its own settings.
    func edit(_ item: LibraryItem) {
        guard let url = url(of: item) else {
            photos.failure = PhotoModel.Failure(title: "Couldn't find “\(item.name)”.",
                                               message: "It was at \(item.path). Reconnect the drive it's on, or import it again.")
            return
        }
        currentID = item.id
        primarySelection = item.id
        // Keeps a selection the photo is in, so it's still there to export.
        if !selection.contains(item.id) {
            selection = [item.id]
        }
        let controls = item.controlsPreset.flatMap { try? Controls(preset: $0) } ?? photos.startingControls()
        // The next photo first, as photos are mostly stepped through forwards.
        let shown = shownItems
        let neighbours = shown.firstIndex(where: { $0.id == item.id }).map { index in
            [index + 1, index - 1].filter(shown.indices.contains).compactMap { self.url(of: shown[$0]) }
        } ?? []
        photos.open(url, controls: controls, exposure: item.savedExposure, placeholder: thumbnail(for: item.id), preloading: neighbours) { [weak self] in
            guard let self, currentID == item.id else { return }
            currentID = photos.photo.flatMap { photo in itemIndex(for: photo.url).map { items[$0].id } }
            guard step == .edit else { return }
            if let currentID {
                primarySelection = currentID
                if !selection.contains(currentID) { selection = [currentID] }
            } else {
                step = .importing
            }
        }
        step = .edit
    }

    /// Shows Edit for photos opened together without importing them (File › Open Without
    /// Importing…): they're on the toolbar's strip.
    func showOpenedTogether() {
        step = .edit
    }

    /// Edit's next or previous photo in the shown order.
    func editNeighbour(_ offset: Int) {
        let shown = shownItems
        guard let index = shown.firstIndex(where: { $0.id == currentID }) else { return }
        let next = index + offset
        guard shown.indices.contains(next) else { return }
        edit(shown[next])
    }

    /// Keep the active thumbnail across the grid, filmstrip and step buttons.
    func go(to step: WorkflowStep) {
        guard step != self.step else { return }
        if step == .edit {
            let shown = shownItems
            let selected = shown.first { $0.id == primarySelection && selection.contains($0.id) }
                ?? shown.first { selection.contains($0.id) }
            if let target = selected ?? currentItem ?? shown.first {
                if target.id != currentID || (!photos.isLoading && photos.photo?.url != url(of: target)) {
                    edit(target)
                    return
                }
                if !selection.contains(target.id) { selection = [target.id] }
                primarySelection = target.id
            }
        } else if step == .importing, self.step == .edit, let currentItem {
            if !selection.contains(currentItem.id) { selection = [currentItem.id] }
            primarySelection = currentItem.id
            if !shownItems.contains(where: { $0.id == currentItem.id }) {
                filter = .all
                clearCullFilters()
            }
        }
        self.step = step
    }

    // MARK: Importing

    /// Asks for photos or folders of them with the standard Open panel, which previews them
    /// (Quick Look with the space bar, thumbnails in its gallery view).
    var showsImportOptions = false
    private(set) var editAfterImport = false
    var browseAfterDismiss = false

    // Finder can block the system panel while inspecting a hard-mounted NFS folder.
    // Consult the cached mount table only. Never probe a possibly stalled share here.
    static var hasNFSMount: Bool {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard count > 0, let mounts else { return false }
        defer { free(mounts) }
        return UnsafeBufferPointer(start: mounts, count: Int(count)).contains { entry in
            withUnsafeBytes(of: entry.f_fstypename) { $0.starts(with: [110, 102, 115, 0]) }
        }
    }

    func presentImport(edit: Bool = false) {
        guard !presentingImport, !isImporting, !showsImportOptions else { return }
        editAfterImport = edit
        if Self.hasNFSMount {
            showsImportOptions = true
        } else {
            browseForPhotos()
        }
    }

    func browseForPhotos() {
        let edit = editAfterImport
        guard !presentingImport, !isImporting else { return }
        presentingImport = true
        let panel = NSOpenPanel()
        // Avoid restoring a disconnected network folder in the system picker.
        panel.directoryURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
        panel.title = "Import Photos"
        panel.prompt = "Import"
        panel.message = "Choose photos, or folders of them. Press the space bar to preview a photo."
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .rawImage, .folder]
        Task {
            defer { presentingImport = false }
            let response = if let window = NSApp.keyWindow {
                await panel.beginSheetModal(for: window)
            } else {
                await panel.begin()
            }
            guard response == .OK else { return }
            await importPhotos(panel.urls, edit: edit)
        }
    }

    /// Adds the photos at `urls` (and in folders among them) not already in the project, then opens
    /// the first in Edit if `edit`.
    func importPhotos(_ urls: [URL], edit openInEdit: Bool = false) async {
        isImporting = true
        status = "Importing…"
        defer { isImporting = false }
        let found = await Task.detached(priority: .userInitiated) { Self.photoFiles(in: urls) }.value
        var known = Set(items.map(\.path))
        var added: [LibraryItem] = []
        let now = Date()
        let roots = Set(found.map(\.1))
        // Held until the thumbnails are made: a folder's .thm files are only readable through it.
        let scopedRoots = roots.filter { $0.startAccessingSecurityScopedResource() }
        for (file, _) in found where known.insert(file.path(percentEncoded: false)).inserted {
            guard let bookmark = Self.bookmark(for: file) else {
                logger.error("Could not keep \(file.path(percentEncoded: false), privacy: .public)")
                continue
            }
            let item = LibraryItem(bookmark: bookmark, name: file.lastPathComponent,
                                   path: file.path(percentEncoded: false), importDate: now)
            added.append(item)
            resolvedURLs[item.id] = file
        }
        items.append(contentsOf: added)
        status = added.isEmpty ? "No new photos" : "Imported \(added.count) photo\(added.count == 1 ? "" : "s")"
        selection = Set(added.map(\.id))
        scheduleSave()
        let jobs = added.map { ($0.id, resolvedURLs[$0.id]!) }
        Task {
            await makeThumbnails(jobs)
            for root in scopedRoots { root.stopAccessingSecurityScopedResource() }
        }
        if openInEdit, let first = added.first ?? items.first(where: { found.first?.0.path(percentEncoded: false) == $0.path }) {
            edit(first)
        }
    }

    /// Photos dropped on the window or sent by Finder: imported, and the first opened in Edit.
    func importAndEdit(_ urls: [URL]) {
        Task { await importPhotos(urls, edit: true) }
    }

    func remove(_ ids: Set<LibraryItem.ID>) {
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        for id in ids {
            thumbnails[id] = nil
            thumbnailCache.removeObject(forKey: id as NSUUID)
            resolvedURLs[id] = nil
            try? FileManager.default.removeItem(at: Self.thumbnailURL(for: id))
        }
        if let currentID, ids.contains(currentID) {
            self.currentID = nil
        }
        scheduleSave()
    }

    func showInFinder(_ ids: Set<LibraryItem.ID>) {
        let urls = items.filter { ids.contains($0.id) }.compactMap { url(of: $0) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Forgets the photos' own settings: they take the last ones again when opened.
    func resetSettings(_ ids: Set<LibraryItem.ID>) {
        for index in items.indices where ids.contains(items[index].id) {
            items[index].exposure = nil
            items[index].controlsPreset = nil
        }
        scheduleSave()
    }

    /// Each image file in `urls`, looking inside folders (not packages or hidden files), with the
    /// URL the user chose that gives access to it.
    nonisolated private static func photoFiles(in urls: [URL]) -> [(URL, URL)] {
        var files: [(URL, URL)] = []
        for root in urls {
            let scoped = root.startAccessingSecurityScopedResource()
            defer { if scoped { root.stopAccessingSecurityScopedResource() } }
            if (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentTypeKey],
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let file = walker?.nextObject() as? URL {
                    if isPhoto(file) { files.append((file, root)) }
                }
            } else if isPhoto(root) {
                files.append((root, root))
            }
        }
        return files.sorted { $0.0.path(percentEncoded: false).localizedStandardCompare($1.0.path(percentEncoded: false)) == .orderedAscending }
    }

    nonisolated private static func isPhoto(_ url: URL) -> Bool {
        guard let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        else { return false }
        return type.conforms(to: .image) || type.conforms(to: .rawImage)
    }

    // MARK: Files

    /// The photo's file, resolved from its bookmark once and kept open to the app.
    func url(of item: LibraryItem) -> URL? {
        if let url = resolvedURLs[item.id] { return url }
        guard let url = Self.resolve(item.bookmark) else { return nil }
        resolvedURLs[item.id] = url
        return url
    }

    /// A bookmark the sandboxed app can open again after a relaunch; a plain one if the file can't
    /// have a security-scoped one (it's already reachable without).
    nonisolated private static func bookmark(for url: URL) -> Data? {
        (try? url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? url.bookmarkData())
    }

    /// The file a bookmark points to, with access started for the rest of the session.
    nonisolated private static func resolve(_ bookmark: Data) -> URL? {
        var stale = false
        if let url = try? URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope, .withoutUI, .withoutMounting], bookmarkDataIsStale: &stale) {
            _ = url.startAccessingSecurityScopedResource()
            return url
        }
        return try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale)
    }

    /// The item the open photo's file belongs to.
    private func itemIndex(for url: URL) -> Int? {
        // Slider updates usually refer to the open photo.
        if let currentID, resolvedURLs[currentID] == url {
            return items.firstIndex { $0.id == currentID }
        }
        let path = url.standardizedFileURL.path(percentEncoded: false)
        if let id = resolvedURLs.first(where: { $0.value.standardizedFileURL.path(percentEncoded: false) == path })?.key {
            return items.firstIndex { $0.id == id }
        }
        return items.firstIndex { $0.path == path }
    }

    private func store(_ controls: Controls, exposure: Double, for url: URL) {
        guard let index = itemIndex(for: url), let preset = try? controls.preset() else { return }
        var updated = items[index]
        updated.exposure = ProjectExposure(offset: exposure)
        updated.controlsPreset = preset
        items[index] = updated
        scheduleSave()
    }

    // MARK: Thumbnails

    // Keep visible cells pinned. Offscreen images are disposable, including after a large import.
    @ObservationIgnored private let thumbnailCache: NSCache<NSUUID, CGImage> = {
        let cache = NSCache<NSUUID, CGImage>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()
    @ObservationIgnored private var visibleCells: [UUID: Int] = [:]

    func thumbnail(for id: UUID) -> CGImage? {
        thumbnails[id] ?? thumbnailCache.object(forKey: id as NSUUID)
    }

    private func cacheThumbnail(_ image: CGImage, for id: UUID) {
        thumbnailCache.setObject(image, forKey: id as NSUUID, cost: image.bytesPerRow * image.height)
        if visibleCells[id] != nil { thumbnails[id] = image }
    }

    func showThumbnail(for item: LibraryItem) {
        visibleCells[item.id, default: 0] += 1
        if let image = thumbnail(for: item.id) {
            thumbnails[item.id] = image
        } else {
            loadThumbnail(for: item)
        }
    }

    func hideThumbnail(_ id: UUID) {
        if let count = visibleCells[id], count > 1 {
            visibleCells[id] = count - 1
        } else {
            visibleCells[id] = nil
            thumbnails[id] = nil
        }
    }

    /// Loads the thumbnails of `item` if it has none yet: the last render of its edit, else the photo.
    func loadThumbnail(for item: LibraryItem) {
        guard thumbnails[item.id] == nil, !loadingThumbnails.contains(item.id) else { return }
        loadingThumbnails.insert(item.id)
        let id = item.id
        let bookmark = item.bookmark
        Task {
            defer { loadingThumbnails.remove(id) }
            // Browsing cached photos shouldn't open their drives or decode each JPEG twice.
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                if let cached = Self.readThumbnail(for: id) { return cached }
                guard let url = Self.resolve(bookmark) else { return nil }
                defer { url.stopAccessingSecurityScopedResource() }
                guard let image = Self.makeThumbnail(of: url) else { return nil }
                Self.writeThumbnail(image, for: id)
                return image
            }.value
            guard let image, thumbnail(for: id) == nil, items.contains(where: { $0.id == id }) else { return }
            cacheThumbnail(image, for: id)
        }
    }

    /// Thumbnails for newly imported photos: a scanner's small .thm at once where there is one, then
    /// the photo's own, two at a time (each reads the whole file, seconds for a TIFF on a NAS),
    /// pausing while a photo opens in Edit so it doesn't wait on them.
    private func makeThumbnails(_ jobs: [(LibraryItem.ID, URL)]) async {
        loadingThumbnails.formUnion(jobs.map(\.0))
        for (id, url) in jobs {
            if let quick = await Task.detached(priority: .userInitiated, operation: { Self.scannerThumbnail(of: url) }).value {
                cacheThumbnail(quick, for: id)
            }
        }
        var pending = jobs[...]
        var running = 0
        await withTaskGroup(of: (LibraryItem.ID, CGImage?).self) { group in
            while !pending.isEmpty || running > 0 {
                while running < 2, !pending.isEmpty {
                    while photos.isLoading { try? await Task.sleep(for: .milliseconds(250)) }
                    let (id, url) = pending.removeFirst()
                    group.addTask(priority: .utility) { (id, Self.makeThumbnail(of: url)) }
                    running += 1
                }
                guard let (id, image) = await group.next() else { break }
                running -= 1
                loadingThumbnails.remove(id)
                if let image, items.contains(where: { $0.id == id }) {
                    cacheThumbnail(image, for: id)
                    Task.detached(priority: .background) { Self.writeThumbnail(image, for: id) }
                }
            }
        }
        status = "Thumbnails ready"
    }

    /// The edit's screen-size render, reduced, as the photo's thumbnail.
    private func storeRenderedThumbnail(_ image: CGImage, for url: URL) {
        guard let index = itemIndex(for: url) else { return }
        let id = items[index].id
        Task {
            guard let small = await Task.detached(priority: .utility, operation: { Self.reduced(image) }).value else { return }
            cacheThumbnail(small, for: id)
            Task.detached(priority: .background) { Self.writeThumbnail(small, for: id) }
        }
    }

    /// The small thumbnail a Noritsu scanner writes beside each scan (.thm), if it's there.
    nonisolated private static func scannerThumbnail(of url: URL) -> CGImage? {
        let thm = url.deletingPathExtension().appendingPathExtension("thm")
        guard let source = CGImageSourceCreateWithURL(thm as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Resolve the sandbox bookmark and decode away from the main actor. Never mount a drive
    /// for a preview. Prefer an embedded camera preview when it has enough detail.
    nonisolated static func importPreview(_ bookmark: Data, fullSize: Bool = false) -> CGImage? {
        guard !Task.isCancelled, let url = resolve(bookmark) else { return nil }
        defer { url.stopAccessingSecurityScopedResource() }
        if fullSize { return try? PhotoModel.decodeOriginal(contentsOf: url) }
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        func decode(_ mode: CFString) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                mode: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 3200,
            ] as CFDictionary)
        }
        let embedded = decode(kCGImageSourceCreateThumbnailFromImageIfAbsent)
        if let embedded, max(embedded.width, embedded.height) >= 1600 { return embedded }
        guard !Task.isCancelled else { return nil }
        return decode(kCGImageSourceCreateThumbnailFromImageAlways) ?? embedded
    }

    /// A thumbnail of the photo from ImageIO: one embedded in the file, else from the image itself.
    nonisolated private static func makeThumbnail(of url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailPixels,
        ] as CFDictionary)
    }

    nonisolated private static func reduced(_ image: CGImage) -> CGImage? {
        let scale = min(1, Double(thumbnailPixels) / Double(max(image.width, image.height)))
        let (width, height) = (max(1, Int(Double(image.width) * scale)), max(1, Int(Double(image.height) * scale)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    nonisolated private static var thumbnailFolder: URL {
        URL.cachesDirectory.appending(path: "Thumbnails", directoryHint: .isDirectory)
    }

    nonisolated private static func thumbnailURL(for id: UUID) -> URL {
        thumbnailFolder.appending(path: "\(id.uuidString).jpg")
    }

    nonisolated private static func readThumbnail(for id: UUID) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(thumbnailURL(for: id) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    nonisolated private static func writeThumbnail(_ image: CGImage, for id: UUID) {
        try? FileManager.default.createDirectory(at: thumbnailFolder, withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(thumbnailURL(for: id) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    // MARK: Projects

    nonisolated private static var defaultProjectURL: URL {
        URL.applicationSupportDirectory.appending(path: "Default Project.\(projectExtension)")
    }

    var isDefaultProject: Bool { projectURL == Self.defaultProjectURL }

    /// Starts an empty project in a file chosen with the Save panel, saving this one first.
    func newProject() {
        saveNow()
        let panel = NSSavePanel()
        panel.title = "New Project"
        panel.allowedContentTypes = [Self.projectType]
        panel.nameFieldStringValue = "Untitled Project.\(Self.projectExtension)"
        panel.canCreateDirectories = true
        present(panel) { url in
            self.switchProject(to: url, items: [], name: url.deletingPathExtension().lastPathComponent)
            self.saveNow()
        }
    }

    func openProject() {
        saveNow()
        let panel = NSOpenPanel()
        panel.title = "Open Project"
        panel.allowedContentTypes = Self.openableProjectTypes
        present(panel) { url in
            self.load(from: url)
            self.rememberProject(url)
        }
    }

    /// Saves the project, asking where the first time for the default project.
    func saveProject() {
        guard isDefaultProject else { saveNow(); status = "Saved"; return }
        let panel = NSSavePanel()
        panel.title = "Save Project"
        panel.allowedContentTypes = [Self.projectType]
        panel.nameFieldStringValue = "\(projectName).\(Self.projectExtension)"
        panel.canCreateDirectories = true
        present(panel) { url in
            self.switchProject(to: url, items: self.items, name: url.deletingPathExtension().lastPathComponent)
            self.saveNow()
            self.status = "Saved"
        }
    }

    private func present(_ panel: NSSavePanel, then action: @escaping (URL) -> Void) {
        Task {
            let response = if let window = NSApp.keyWindow {
                await panel.beginSheetModal(for: window)
            } else {
                await panel.begin()
            }
            if response == .OK, let url = panel.url { action(url) }
        }
    }

    private func switchProject(to url: URL, items: [LibraryItem], name: String) {
        projectURL = url
        projectName = name
        self.items = items
        currentID = nil
        primarySelection = nil
        selection = []
        step = .importing
        rememberProject(url)
    }

    private func rememberProject(_ url: URL) {
        if url == Self.defaultProjectURL {
            UserDefaults.standard.removeObject(forKey: Self.lastProjectKey)
        } else if let bookmark = Self.bookmark(for: url) {
            UserDefaults.standard.set(bookmark, forKey: Self.lastProjectKey)
        }
    }

    private func load(from url: URL) {
        projectURL = url
        currentID = nil
        primarySelection = nil
        selection = []
        thumbnails = [:]
        thumbnailCache.removeAllObjects()
        resolvedURLs = [:]
        step = .importing
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let file = try decoder.decode(ProjectFile.self, from: Data(contentsOf: url))
            projectName = file.name
            items = file.items
            status = "\(file.name) opened"
        } catch CocoaError.fileReadNoSuchFile {
            projectName = url.deletingPathExtension().lastPathComponent
            items = []
            status = "\(projectName) ready"
        } catch {
            projectName = url.deletingPathExtension().lastPathComponent
            items = []
            status = "Couldn't read the project: \(error.localizedDescription)"
            logger.error("Could not read \(url.path(percentEncoded: false), privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Saves a moment after the last change, so a slider's drag writes once.
    func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        Task {
            try? await Task.sleep(for: .seconds(1))
            saveScheduled = false
            saveNow()
        }
    }

    func saveNow() {
        let file = ProjectFile(name: projectName, items: items)
        do {
            try FileManager.default.createDirectory(at: projectURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(file).write(to: projectURL, options: .atomic)
        } catch {
            status = "Couldn't save the project: \(error.localizedDescription)"
            logger.error("Could not save the project: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// One decoder per culling session limits peak memory even when a key repeats.
actor ImportPreviewCache {
    private let images = NSCache<NSUUID, CGImage>()

    init() {
        images.countLimit = 5
        images.totalCostLimit = 128 << 20
    }

    func cached(_ id: UUID) -> CGImage? {
        images.object(forKey: id as NSUUID)
    }

    func image(id: UUID, bookmark: Data, fullSize: Bool = false) -> CGImage? {
        guard !Task.isCancelled else { return nil }
        if fullSize { return LibraryModel.importPreview(bookmark, fullSize: true) }
        if let image = cached(id) { return image }
        guard let image = LibraryModel.importPreview(bookmark) else { return nil }
        images.setObject(image, forKey: id as NSUUID, cost: image.bytesPerRow * image.height)
        return image
    }
}
