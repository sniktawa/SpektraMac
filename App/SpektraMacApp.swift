import OSLog
import SpektraEngine
import SwiftUI

@main
struct SpektraMacApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: PhotoModel { delegate.model }
    private var library: LibraryModel { delegate.library }

    // Nothing in `body` reads the controls, as nothing in the window's does (``ContentView``): a
    // change to them would evaluate the menus and both windows again at every step of a slider
    // (#386).
    var body: some Scene {
        Window("SpektraMac", id: "main") {
            WorkspaceView()
                .environment(model)
                .environment(library)
        }
        .defaultSize(width: 1100, height: 760)
        // Launched by the UI tests, at its default size and place, which it doesn't keep: a saved
        // window size changes what the accessibility audit finds (#337).
        .restorationBehavior(AppDelegate.isUITesting ? .disabled : .automatic)
        .commands { AppCommands(model: model, library: library) }

        // A window of its own: the settings have the main window's inspector.
        Window("Log", id: "log") {
            LogView()
                .environment(model)
        }
        .defaultSize(width: 420, height: 480)
        .restorationBehavior(AppDelegate.isUITesting ? .disabled : .automatic)
        // Window › Log: the Log has no button in the main window.
        .keyboardShortcut("l", modifiers: [.command, .option])
    }
}

/// The menus' commands, but for the View menu's (``ViewCommands``). Of their own rather than in the
/// scene's body, so a change to what they read evaluates them alone, not the windows too, and the
/// tests can check what they read (#403). Nothing here reads the controls (#386).
struct AppCommands: Commands {
    let model: PhotoModel
    let library: LibraryModel

    /// Photo › Previous and Next Photo: through the photos opened together, if there are any, and
    /// else through the project's, as ← and → on the photo.
    private func step(by offset: Int) {
        if model.photos.count > 1 {
            model.step(by: offset)
        } else {
            library.editNeighbour(offset)
        }
    }

    /// Text is being typed: a field has the keyboard, in the window or a panel. Cut, Copy, Paste and
    /// Select All are the field's then.
    private var isTyping: Bool { NSApp.keyWindow?.firstResponder is NSText }

    /// Sends one of the Edit menu's own actions to whatever has the keyboard, as the menu did.
    private func send(_ action: Selector) {
        NSApp.sendAction(action, to: nil, from: nil)
    }

    var body: some Commands {
        // Nothing here prints.
        CommandGroup(replacing: .printItem) {}
        // Edit › Copy and Paste, for a photo's edits wherever the keyboard is: on the photo, a
        // slider just moved, the filmstrip or the grid. While text is typed they're the field's, as
        // Cut and Select All are. Copy still puts the finished photo on the clipboard from the
        // photo in Edit (``ContentView``'s `onCopyCommand`).
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { send(#selector(NSText.cut(_:))) }
                .keyboardShortcut("x", modifiers: .command)
            Button("Copy") {
                if isTyping {
                    send(#selector(NSText.copy(_:)))
                } else {
                    library.copyEdits()
                    send(#selector(NSText.copy(_:)))
                }
            }
            .keyboardShortcut("c", modifiers: .command)
            Button("Paste") {
                if isTyping {
                    send(#selector(NSText.paste(_:)))
                } else {
                    library.pasteEdits()
                }
            }
            .keyboardShortcut("v", modifiers: .command)
            Button("Select All") {
                if isTyping {
                    send(#selector(NSText.selectAll(_:)))
                } else if library.step == .importing {
                    library.selection = Set(library.shownItems.map(\.id))
                }
            }
            .keyboardShortcut("a", modifiers: .command)
        }
        CommandGroup(after: .newItem) {
            Button("Import Photos…", systemImage: "plus") { library.presentImport() }
                .keyboardShortcut("o", modifiers: .command)
            // The original app's Open: photos or a folder opened together on the toolbar's strip of
            // thumbnails, each kept as it's left by its file, and none of them in the project.
            Button("Open Without Importing…", systemImage: "folder") { model.isImporting = true }
                .keyboardShortcut("o", modifiers: [.command, .option])
            Menu("Open Recent", systemImage: "clock") {
                ForEach(model.recentPhotos, id: \.self) { url in
                    Button(url.lastPathComponent) { library.importAndEdit([url]) }
                }
                Divider()
                Button("Clear Menu") { model.clearRecentPhotos() }
                    .disabled(model.recentPhotos.isEmpty)
            }
            Divider()
            Button("New Project…") { library.newProject() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open Project…") { library.openProject() }
            Button("Save Project") { library.saveProject() }
            Divider()
            Button("Save…", systemImage: "square.and.arrow.down") { model.save() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!model.canSave)
            Button("Export LUT…", systemImage: "cube") { model.exportLUT() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!model.canExportLUT)
            Button("Cancel", systemImage: "xmark.circle") { model.cancel() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!model.canCancel)
        }
        InspectorCommands()
        ViewCommands(model: model)
        CommandMenu("Photo") {
            Button("Previous Photo") { step(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
                .disabled(library.step != .edit)
            Button("Next Photo") { step(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
                .disabled(library.step != .edit)
            Divider()
            CullCommands(library: library)
            Button("AI Cull…", systemImage: "sparkles") {
                library.go(to: .importing)
                library.showsAICull = true
            }
            .disabled(library.items.isEmpty)
            Divider()
            Button("Copy Edits") { library.copyEdits() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!library.canCopyEdits)
            Button("Copy Some Edits…") { library.groupsSheet = .copy }
                .keyboardShortcut("c", modifiers: [.command, .shift, .option])
                .disabled(!library.canCopyEdits)
            // ⌘P: nothing here prints. Edit › Paste (⌘V) pastes them too, and Edit › Copy (⌘C) copies.
            Button("Paste Edits") { library.pasteEdits() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(!library.canPasteEdits)
            Divider()
            Button("Rotate Left") { model.turn(left: 1) }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(library.step != .edit || model.photo == nil || model.showsOriginal)
            Button("Rotate Right") { model.turn(left: -1) }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(library.step != .edit || model.photo == nil || model.showsOriginal)
            Menu("Crop Aspect") {
                ForEach([CGSize(width: 5, height: 7), CGSize(width: 3, height: 4), CGSize(width: 9, height: 16)], id: \.self) { ratio in
                    Button("\(Int(ratio.width)) : \(Int(ratio.height))") {
                        if !model.isCropping { model.beginCropping() }
                        model.typeCropRatio(ratio)
                    }
                }
            }
            .disabled(library.step != .edit || !model.canCrop)
            Button("Reset Crop & Rotation") { model.restoreWholeFrame() }
                .disabled(library.step != .edit || model.photo == nil || model.photo?.framing == .whole)
        }
        // The user guide on GitHub: there's no help book.
        CommandGroup(replacing: .help) {
            Link("SpektraMac Help", destination: URL(string: "https://github.com/nainajnahO/SpektraMac/blob/main/docs/guide.md")!)
                .keyboardShortcut("?", modifiers: .command)
        }
        // The toolbar's Crop: ⌘K, as in Preview. Off keeps the crop. The turns as Preview's: in
        // crop mode the part marked turns, otherwise the photo at once.
        CommandMenu("Image") {
            Toggle("Crop", isOn: Binding { model.isCropping } set: { crops in
                if crops { model.beginCropping() } else { model.endCropping() }
            })
            .keyboardShortcut("k")
            .disabled(!model.canCrop)
            Divider()
            Button("Rotate Left") { model.turn(left: 1) }
                .keyboardShortcut("l")
                .disabled(!model.canTurn)
            Button("Rotate Right") { model.turn(left: -1) }
                .keyboardShortcut("r")
                .disabled(!model.canTurn)
        }
        CommandMenu("Preset") {
            Group {
                Button("New Preset…") { library.groupsSheet = .savePreset }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Menu("Apply Preset") {
                    ForEach(library.presets.presets) { preset in
                        Button(preset.name) { library.applyPreset(preset) }
                    }
                }
                .disabled(library.presets.presets.isEmpty || !library.canApplyPreset)
                Divider()
                Button("Import Presets…") { library.presets.importPresets() }
                Button("Show Presets Folder") { library.presets.showInFinder() }
                Divider()
                Button("Open Preset File…") { model.isImportingPreset = true }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Button("Export Preset File…") { model.savePreset() }
                Divider()
                MakeDefaultButton(model: model)
                Button("Restore Factory Defaults") { model.restoreFactoryDefaults() }
            }
            .disabled(!model.canUsePresets)
        }
    }
}

/// Whether the window's views log each evaluation of their body, with what changed it (SwiftUI's
/// `_logChanges()`): only while the evaluation tests count them (#403), as each costs a log entry.
enum Evaluations {
    static var areLogged = false
}

/// Preset › Make Default for the film, in a view of its own: its title reads the film from the
/// controls, and read in the scene's body, every step of a slider evaluated the menus and the
/// windows again (#386), as Print | Film once did the toolbar (``ShowPicker``). Read in
/// ``AppCommands``' body, it would evaluate all the menus again (`EvaluationTests`).
private struct MakeDefaultButton: View {
    let model: PhotoModel

    var body: some View {
        Button("Make Default for \(model.filmName)") { model.makeDefaultForFilm() }
    }
}

/// The View menu's commands for what the toolbar and the canvas do: Print or Film, the settings'
/// tabs, zooming and the original. (Hiding the settings is ``InspectorCommands``'.)
struct ViewCommands: Commands {
    let model: PhotoModel
    @FocusedValue(\.settingsCategory) private var category
    @FocusedValue(\.showsSettings) private var showsSettings
    @FocusedValue(\.canvasZoom) private var canvasZoom
    @FocusedValue(\.showsThumbnails) private var showsThumbnails

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            // Choosing the one showing changes nothing.
            Toggle("Print", isOn: Binding { !model.showsFilm } set: { _ in
                if model.showsFilm { model.controls.scanFilm = false }
            })
                .keyboardShortcut("1")
                .disabled(model.isSlideFilm || model.showsOriginal || model.isCropping)
            Toggle("Film", isOn: Binding { model.showsFilm } set: { _ in
                if !model.showsFilm { model.controls.scanFilm = true }
            })
                .keyboardShortcut("2")
                .disabled(model.showsOriginal || model.isCropping)
            Divider()
            ForEach(Array(SettingsCategory.allCases.enumerated()), id: \.element) { index, tab in
                // Choosing a tab shows the settings, if they're hidden.
                Toggle(tab == .presets ? tab.rawValue : "\(tab.rawValue) Settings", isOn: Binding { showsSettings?.wrappedValue == true && category?.wrappedValue == tab } set: { _ in
                    category?.wrappedValue = tab
                    showsSettings?.wrappedValue = true
                })
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                .disabled(category == nil)
            }
            Divider()
            Button("Zoom In") { canvasZoom?.zoomIn?() }
                .keyboardShortcut("+")
                .disabled(canvasZoom?.zoomIn == nil)
            Button("Zoom Out") { canvasZoom?.zoomOut?() }
                .keyboardShortcut("-")
                .disabled(canvasZoom?.zoomOut == nil)
            Button("Zoom to Fit") { canvasZoom?.fit?() }
                .keyboardShortcut("0")
                .disabled(canvasZoom?.fit == nil)
            Divider()
            // As a click on the photo. Photos shows the original while M is held; a menu command
            // switches.
            Toggle("Show Original", isOn: Binding { model.showsOriginal } set: { model.showsOriginal = $0 })
                .keyboardShortcut("m", modifiers: [])
                .disabled(model.original == nil || model.isCropping)
            Divider()
            // Previous and Next Photo are in the Photo menu (⌘← and ⌘→), for the photos opened
            // together and the project's alike: ⌘[ and ⌘] turn the photo there.
            // The toolbar's strip of them, while there are photos for it: the one way to hide it.
            Toggle("Show Thumbnails", isOn: Binding { showsThumbnails?.wrappedValue == true } set: {
                showsThumbnails?.wrappedValue = $0
            })
                .disabled(showsThumbnails == nil)
            // The order of the photos opened together, under Finder's names for its own: which of
            // them a folder has there, an app isn't told.
            Picker("Sort By", selection: Binding { model.photoOrder } set: { model.sortPhotos(by: $0) }) {
                ForEach(PhotoOrder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
                .disabled(!model.canSortPhotos)
            Divider()
        }
    }
}

/// Owns the model, so the app can ask before quitting during a save, and keep the settings for the
/// next launch.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Launched by the UI tests (`-UITesting YES`), the app starts from the film's defaults, in
    /// settings of its own emptied at each launch, with its windows at their default size, and
    /// leaves its photos out of Open Recent and their edits unkept: a test build from Xcode shares
    /// the installed app's container (`tools/test.sh`'s has a bundle id of its own), and a run
    /// leaves its settings as they were (#337).
    static let isUITesting = UserDefaults.standard.bool(forKey: "UITesting")

    let model: PhotoModel = {
        guard AppDelegate.isUITesting else { return PhotoModel(editsFile: PhotoModel.editsFile) }
        // Nil only for the app's own domain or the global one.
        let defaults = UserDefaults(suiteName: "UITesting")!
        defaults.removePersistentDomain(forName: "UITesting")
        return PhotoModel(defaults: defaults, addsToRecentPhotos: false)
    }()

    /// The UI tests' audit checks the app in each appearance, whatever the Mac's
    /// (`-UITestAppearance light` or `dark`): passed as `-AppleInterfaceStyle`, it has no effect.
    func applicationWillFinishLaunching(_ notification: Notification) {
        switch UserDefaults.standard.string(forKey: "UITestAppearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        model.makeHomeFolder()
        // In place of AppKit's handler, which hands the photos to SwiftUI: before passing them on
        // to `application(_:open:)`, SwiftUI closed the main window and opened it again for each
        // of them, about 0.1 s apiece on the main thread, half a minute for 300 (#429).
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openDocuments(_:withReplyEvent:)),
                                                     forEventClass: AEEventClass(kCoreEventClass),
                                                     andEventID: AEEventID(kAEOpenDocuments))
    }

    /// Photos sent by Finder's Open With and the Dock icon (the app's document types), in an Open
    /// Documents event. The main window comes to the front to show them, as it did through SwiftUI,
    /// and opens if it was closed or the photos launched the app.
    @objc private func openDocuments(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        // A list of files, or one file alone.
        guard let files = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?
            .coerce(toDescriptorType: DescType(typeAEList)) else { return }
        let urls = (0..<files.numberOfItems).compactMap { files.atIndex($0 + 1)?.fileURLValue }
        // Into the project, and the first opened in Edit.
        library.importAndEdit(urls)
        // SwiftUI keeps the window when it's closed, named by the scene's id.
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        // None when the photos launched the app: SwiftUI opens its window at launch only for an
        // Open Application event, which a launch by photos doesn't send. It opens it when asked to
        // reopen, as by a click on the Dock icon: once the launch is done, the app asks itself.
        // Tried first: `.defaultLaunchBehavior(.presented)` on the scene, and calling
        // `applicationShouldHandleReopen` on SwiftUI's delegate, opened nothing (macOS 27.2).
        let reopen = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass),
                                            eventID: AEEventID(kAEReopenApplication),
                                            targetDescriptor: .currentProcess(),
                                            returnID: AEReturnID(kAutoGenerateReturnID),
                                            transactionID: AETransactionID(kAnyTransactionID))
        DispatchQueue.main.async {
            do {
                _ = try reopen.sendEvent(options: .noReply, timeout: TimeInterval(kAEDefaultTimeout))
            } catch {
                Logger(subsystem: "nainajnahO.SpektraMac", category: "app")
                    .error("Couldn't open the window for the photos: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
    lazy var library = LibraryModel(photos: model)

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let phase = model.savePhase else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit while saving?"
        alert.informativeText = "\(phase) If you quit now, the photo isn't saved."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow
    }

    /// Photos sent by Finder's Open With and the Dock icon (the app's document types), all at once:
    /// imported, and the first opened in Edit.
    func application(_ application: NSApplication, open urls: [URL]) {
        library.importAndEdit(urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.storeSettings()
        library.saveNow()
        model.keepEdit()
    }
}
