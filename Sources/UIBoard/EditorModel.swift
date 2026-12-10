import AppKit
import Observation
import UIBoardCore

enum Prefs {
    static let workspacePath = "workspacePath"
    static let adbPath = "adbPath"
    static let lastDeviceSerial = "lastDeviceSerial"
    static let lastUpdateCheck = "lastUpdateCheck"
    static let updateRepo = "loopq/UIBoard"
    static let defaultWorkspace = "~/UIReview"

    static var workspaceURL: URL {
        let path = UserDefaults.standard.string(forKey: workspacePath) ?? defaultWorkspace
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    static var adbOverride: String? {
        let path = UserDefaults.standard.string(forKey: adbPath) ?? ""
        return path.isEmpty ? nil : path
    }
}

struct BoardFrame: Identifiable {
    let id = UUID()
    var image: CGImage
    var facts: DeviceFacts?
    var fetchingFacts = false

    var size: CGSize { CGSize(width: image.width, height: image.height) }
}

/// A Figma-style ruler guide, in board pixels. Preview only: never exported, never counted as an edit.
struct Guide: Identifiable {
    enum Axis { case x, y }   // .x: vertical line at x; .y: horizontal line at y

    var id = UUID()
    var axis: Axis
    var value: CGFloat
}

/// Preview-only zoom: `scale` in view points per board pixel, `center` the board pixel shown at the canvas focus.
/// nil = fit the whole board, the default and where zooming out lands. Never exported, never counted as an edit.
struct Viewport {
    var scale: CGFloat
    var center: CGPoint
}

struct Board: Identifiable {
    let id = UUID()
    let number: Int
    var frames: [BoardFrame] { didSet { revision += 1 } }
    // Text fields can write an unchanged value back (e.g. on focus): that is not an edit and must keep the exported ✓.
    var marks: [Mark] = [] { didSet { if marks != oldValue { revision += 1 } } }
    var refs: [CGImage] = [] { didSet { revision += 1 } }
    var figmaURL = "" { didSet { if figmaURL != oldValue { revision += 1 } } }
    var selected: Int?
    /// Preview-only state, deliberately outside `revision`: nudging frames or guides must not clear the exported ✓.
    var shifts: [UUID: CGFloat] = [:]   // frame id → vertical offset in board pixels
    var guides: [Guide] = []
    var viewport: Viewport?
    private(set) var revision = 0
    var exportedRevision: Int?

    var isExported: Bool { exportedRevision == revision }

    var title: String {
        guard let activity = frames.first?.facts?.activity else { return "Screen \(number)" }
        return String(activity.split(separator: "/").last?.split(separator: ".").last ?? Substring(activity))
    }

    var isDirty: Bool { !marks.isEmpty && !isExported }
}

enum Destination {
    case newBoard
    case board(UUID)
}

enum PendingRemoval {
    case boards([UUID])
    case frame(board: UUID, index: Int)
}

@MainActor
@Observable
final class EditorModel {
    var boards: [Board] = []
    var currentID: UUID?
    var focusRequest: Int?
    var draft: Mark?
    var showsRulers = false

    var devices: [AdbDevice] = []
    var selectedSerial = UserDefaults.standard.string(forKey: Prefs.lastDeviceSerial)
    var isCapturing = false
    var isExporting = false

    var pendingRemoval: PendingRemoval?
    var updatePrompt: UpdatePrompt?
    var isUpdating = false
    var exportedURL: URL?
    var lastExport: URL?
    var errorMessage: String?
    var adbMissing = false
    var toast: String?

    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var canvasSize: CGSize = .zero   // reported by BoardView; menu zoom needs it for geometry
    @ObservationIgnored private var factsTasks: [UUID: Task<DeviceFacts, Never>] = [:]
    @ObservationIgnored private var renderCache: [UUID: (key: RenderKey, image: CGImage?)] = [:]
    @ObservationIgnored private var boardCounter = 0

    /// Exactly what one frame's rendering depends on, so a click on frame C never re-renders the other frames.
    private struct RenderKey: Equatable {
        let image: ObjectIdentifier
        let marks: [Int]   // indices into the board's marks: badge numbers and colours
        let rects: [CGRect]
        let highlight: Int?   // only when the highlighted mark is on this frame
    }

    var currentIndex: Int? { boards.firstIndex { $0.id == currentID } }
    var current: Board? { currentIndex.map { boards[$0] } }
    var isFetchingFacts: Bool { current?.frames.contains(where: \.fetchingFacts) == true }
    var canExport: Bool { current.map { !$0.marks.isEmpty } == true && !isExporting }
    var dirtyCount: Int { boards.filter(\.isDirty).count }
    var selectedDevice: AdbDevice? { devices.first { $0.id == selectedSerial } }
    /// Resolve "this board" when an action starts, so async work can't land on a tab switched to later.
    var here: Destination { currentID.map(Destination.board) ?? .newBoard }

    func updateCurrent(_ body: (inout Board) -> Void) {
        guard let index = currentIndex else { return }
        body(&boards[index])
    }

    /// Ceiling: any change to a frame's marks re-rasterizes that whole frame, and Core Animation then color-matches
    /// the new bitmap on the main thread (~10 ms for 1080×2340). Upgrade path: draw marks as a vector overlay on the
    /// static screenshot, at the cost of a second drawing path next to the exported one.
    func rendered(frame index: Int) -> CGImage? {
        guard let board = current, board.frames.indices.contains(index) else { return nil }
        let frame = board.frames[index]
        let shown = draft.map { board.marks + [$0] } ?? board.marks
        let mine = shown.indices.filter { shown[$0].frame == index }
        let key = RenderKey(image: ObjectIdentifier(frame.image), marks: mine, rects: mine.map { shown[$0].rect },
                            highlight: board.selected.flatMap { mine.contains($0) ? $0 : nil })
        if let cached = renderCache[frame.id], cached.key == key { return cached.image }
        let image = AnnotationRenderer.render(runtime: frame.image, marks: shown, frame: index, highlight: board.selected)
        renderCache[frame.id] = (key, image)
        return image
    }

    // MARK: Boards & frames

    func add(_ images: [(CGImage, Task<DeviceFacts, Never>?)], to destination: Destination) {
        guard !images.isEmpty else { return }
        if case let .board(id) = destination, let index = boards.firstIndex(where: { $0.id == id }) {
            let start = boards[index].frames.count
            boards[index].frames += images.map(makeFrame)
            boards[index].viewport = nil   // the layout changed: show the whole board, new frame included
            let labels = (start..<boards[index].frames.count).map(Frame.label(at:)).joined(separator: ", ")
            show("Added frame \(labels)")
        } else {
            boardCounter += 1
            let board = Board(number: boardCounter, frames: images.map(makeFrame))
            boards.append(board)
            currentID = board.id
        }
        draft = nil
    }

    private func makeFrame(_ item: (CGImage, Task<DeviceFacts, Never>?)) -> BoardFrame {
        var frame = BoardFrame(image: item.0)
        guard let task = item.1 else { return frame }
        frame.fetchingFacts = true
        let id = frame.id
        factsTasks[id] = task
        Task {
            let facts = await task.value
            setFacts(facts, frame: id)
        }
        return frame
    }

    private func setFacts(_ facts: DeviceFacts, frame id: UUID) {
        factsTasks[id] = nil
        for b in boards.indices {
            if let f = boards[b].frames.firstIndex(where: { $0.id == id }) {
                boards[b].frames[f].facts = facts
                boards[b].frames[f].fetchingFacts = false
            }
        }
    }

    func open(_ items: [Data], to destination: Destination) {
        do { add(try items.map { (try ImageIngest.decode($0), nil) }, to: destination) } catch { report(error) }
    }

    func addRefs(_ items: [Data], to destination: Destination) {
        guard case let .board(id) = destination, let index = boards.firstIndex(where: { $0.id == id }) else {
            return open(items, to: .newBoard)
        }
        do {
            boards[index].refs += try items.map(ImageIngest.decode)
        } catch {
            report(error)
        }
    }

    func paste(_ data: Data) {
        if current == nil {
            open([data], to: .newBoard)
        } else {
            addRefs([data], to: here)
            show("Added as reference \(current?.refs.count ?? 0)")
        }
    }

    func importImages(to destination: Destination) {
        guard let images = ImageSource.open(multiple: true) else { return }
        guard !images.isEmpty else { return show("No images in the selection") }
        open(images, to: destination)
    }

    // MARK: Reviews

    func importReviews() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.message = "Choose exported review folders, or a folder that contains them."
        guard panel.runModal() == .OK else { return }
        Task { await openReviews(panel.urls) }
    }

    /// Each URL may be a review folder or a folder of review folders; every review opens as its own tab.
    /// Loading decodes runtime.png in full (~0.5 s for 20 frames), so it runs off the main thread.
    func openReviews(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        let directories = urls.flatMap(ReviewImporter.directories(in:))
        guard !directories.isEmpty else {
            errorMessage = "No UIBoard review found in \(urls.map { "“\($0.lastPathComponent)”" }.joined(separator: ", "))."
            return
        }
        var failures: [String] = []
        for directory in directories {
            do {
                add(review: try await Task.detached { try ReviewImporter.load(directory) }.value)
            } catch {
                failures.append(error.localizedDescription)
            }
        }
        if !failures.isEmpty { errorMessage = failures.joined(separator: "\n") }
        let opened = directories.count - failures.count
        if opened > 0 { show(opened == 1 ? "Opened 1 review" : "Opened \(opened) reviews") }
    }

    /// A folder of plain images counts as those images and keeps the drop's destination.
    /// Every other folder opens as reviews, which also reports a folder holding neither.
    func drop(_ items: (images: [Data], folders: [URL]), to destination: Destination) async {
        let imageFolders = items.folders.filter {
            ReviewImporter.directories(in: $0).isEmpty && !ImageSource.imageFiles([$0]).isEmpty
        }
        await openReviews(items.folders.filter { !imageFolders.contains($0) })
        open(items.images + ImageSource.read(ImageSource.imageFiles(imageFolders)), to: destination)
    }

    private func add(review: Review) {
        boardCounter += 1
        var board = Board(number: boardCounter, frames: review.frames.map { BoardFrame(image: $0.image, facts: $0.facts) })
        board.marks = review.marks
        board.refs = review.refs
        board.figmaURL = review.figmaURL
        board.exportedRevision = board.revision   // identical to what is on disk: clean until edited
        boards.append(board)
        currentID = board.id
        draft = nil
    }

    // MARK: Handoff from other apps

    /// Image files from Finder (Open With, Services) or a path selected in a terminal: one new tab, in name order.
    func receive(_ urls: [URL]) {
        bringToFront()
        let files = ImageSource.imageFiles(urls)
        guard !files.isEmpty else { return show("No images in the selection") }
        open(ImageSource.read(files), to: .newBoard)
    }

    /// The clipboard service (⇧⌘Y): whatever image was just copied in any app, as a new tab.
    func receiveClipboard() {
        bringToFront()
        guard let data = ImageSource.pasteboardImage() else { return show("No image on the clipboard") }
        open([data], to: .newBoard)
    }

    /// A launch to run a service skips SwiftUI's initial window, and the main window may also be closed while
    /// History stays open. With no window, reopen the app through Launch Services, like a Dock click: SwiftUI
    /// opens its window only for a real reopen event, not for a direct delegate call.
    private func bringToFront() {
        NSApp.activate()
        guard let window else {
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        window.makeKeyAndOrderFront(nil)
    }

    func pasteFrame() {
        guard let data = ImageSource.pasteboardImage() else { return show("No image on the clipboard") }
        open([data], to: here)
    }

    func select(board id: UUID) {
        currentID = id
        draft = nil
    }

    func selectAdjacent(_ step: Int) {
        guard let index = currentIndex, !boards.isEmpty else { return }
        select(board: boards[(index + step + boards.count) % boards.count].id)
    }

    func requestClose(_ ids: [UUID]) {
        if boards.contains(where: { ids.contains($0.id) && $0.isDirty }) {
            pendingRemoval = .boards(ids)
        } else {
            ids.forEach(close)
        }
    }

    func requestCloseCurrent() {
        if let keyWindow = NSApp.keyWindow, keyWindow !== window {
            keyWindow.performClose(nil)
        } else if let id = currentID {
            requestClose([id])
        }
    }

    func requestRemoveFrame(_ index: Int) {
        guard let board = current else { return }
        if board.marks.contains(where: { $0.frame == index }) {
            pendingRemoval = .frame(board: board.id, index: index)
        } else {
            removeFrame(index, board: board.id)
        }
    }

    func confirm(_ removal: PendingRemoval) {
        pendingRemoval = nil
        switch removal {
        case let .boards(ids): ids.forEach(close)
        case let .frame(board, index): removeFrame(index, board: board)
        }
    }

    private func close(_ id: UUID) {
        guard let index = boards.firstIndex(where: { $0.id == id }) else { return }
        for frame in boards[index].frames {
            renderCache[frame.id] = nil
            factsTasks[frame.id] = nil
        }
        boards.remove(at: index)
        if currentID == id {
            currentID = boards.isEmpty ? nil : boards[min(index, boards.count - 1)].id
        }
        draft = nil
    }

    private func removeFrame(_ index: Int, board id: UUID) {
        guard let b = boards.firstIndex(where: { $0.id == id }), boards[b].frames.indices.contains(index) else { return }
        renderCache[boards[b].frames[index].id] = nil
        boards[b].shifts[boards[b].frames[index].id] = nil
        boards[b].viewport = nil
        boards[b].frames.remove(at: index)
        boards[b].marks = boards[b].marks.compactMap { mark in
            guard mark.frame != index else { return nil }
            var mark = mark
            if mark.frame > index { mark.frame -= 1 }
            return mark
        }
        boards[b].selected = nil
    }

    /// Reorder frames; marks follow their frame, so their numbers stay and only the frame letters change.
    func moveFrame(_ from: Int, to: Int) {
        updateCurrent { board in
            guard from != to, board.frames.indices.contains(from), board.frames.indices.contains(to) else { return }
            var order = Array(board.frames.indices)
            order.insert(order.remove(at: from), at: to)
            var position = order
            for (new, old) in order.enumerated() { position[old] = new }
            board.frames = order.map { board.frames[$0] }
            board.marks = board.marks.map { mark in
                var mark = mark
                mark.frame = position[mark.frame]
                return mark
            }
        }
        draft = nil
    }

    func shiftFrame(_ id: UUID, by dy: CGFloat) {
        updateCurrent { $0.shifts[id] = ($0.shifts[id] ?? 0) + dy.rounded() }
    }

    func resetShift(_ id: UUID) {
        updateCurrent { $0.shifts[id] = nil }
    }

    // MARK: Rulers

    /// One switch: turning rulers off also clears every board's guides.
    func toggleRulers() {
        showsRulers.toggle()
        guard !showsRulers else { return }
        for index in boards.indices { boards[index].guides = [] }
    }

    func place(_ guide: Guide) {
        updateCurrent { board in
            if let index = board.guides.firstIndex(where: { $0.id == guide.id }) {
                board.guides[index] = guide
            } else {
                board.guides.append(guide)
            }
        }
    }

    func removeGuide(_ id: UUID) {
        updateCurrent { $0.guides.removeAll { $0.id == id } }
    }

    // MARK: Zoom

    /// "Zoomed in?" is always asked of the geometry: a stored viewport at or below fit is no zoom.
    private var geometry: BoardGeometry? {
        current.map { BoardGeometry(board: $0, size: canvasSize, rulers: showsRulers) }
    }

    /// Pinch and ⌘= / ⌘-: keeps the board pixel under `point` (canvas coordinates) in place.
    func zoom(by factor: CGFloat, at point: CGPoint? = nil) {
        guard let geometry else { return }
        updateCurrent { $0.viewport = geometry.zoomed(by: factor, at: point ?? geometry.focus) }
    }

    /// Ending near single-frame fill snaps to it and centers the frame nearest to `point`.
    func settleZoom(at point: CGPoint? = nil) {
        guard let geometry, geometry.isNearFill else { return }
        zoom(toFrame: geometry.nearestFrame(to: point ?? geometry.focus))
    }

    func zoom(toFrame index: Int) {
        guard let geometry, geometry.frames.indices.contains(index) else { return }
        updateCurrent { $0.viewport = geometry.focusing(index) }
    }

    /// Smart zoom (two-finger double tap): back to fit when zoomed in, else the frame under the pointer;
    /// a board fit-all already fills (one big frame) doubles at the pointer instead.
    func toggleZoom(at point: CGPoint) {
        guard let geometry else { return }
        if geometry.isZoomed { return zoomToFit() }
        if geometry.isZoomable { return zoom(toFrame: geometry.nearestFrame(to: point)) }
        zoom(by: 2, at: point)
    }

    func zoomToFit() {
        updateCurrent { $0.viewport = nil }
    }

    /// Pans only while zoomed in; false lets the scroll event pass through.
    func pan(by delta: CGSize) -> Bool {
        guard let geometry, geometry.isZoomed else { return false }
        updateCurrent { $0.viewport = geometry.panned(by: delta) }
        return true
    }

    // MARK: Marks

    func commit(_ mark: Mark) {
        draft = nil
        updateCurrent {
            $0.marks.append(mark)
            $0.selected = $0.marks.count - 1
        }
        focusRequest = (current?.marks.count ?? 1) - 1
    }

    func deleteMark(at index: Int) {
        updateCurrent {
            guard $0.marks.indices.contains(index) else { return }
            $0.marks.remove(at: index)
            $0.selected = nil
        }
    }

    // MARK: Devices

    func adb(prompt: Bool) -> Adb? {
        guard let url = Adb.locate(override: Prefs.adbOverride) else {
            if prompt { adbMissing = true }
            return nil
        }
        return Adb(executable: url)
    }

    func refreshDevices(prompt: Bool) async {
        guard let adb = adb(prompt: prompt) else { return }
        do {
            devices = try await adb.devices()
        } catch {
            devices = []
            if prompt { report(error) }
        }
        let online = devices.filter(\.isOnline)
        if selectedSerial == nil, online.count == 1 { select(online[0].id) }
    }

    func select(_ serial: String) {
        selectedSerial = serial
        UserDefaults.standard.set(serial, forKey: Prefs.lastDeviceSerial)
    }

    func capture(to destination: Destination) async {
        guard !isCapturing, let adb = adb(prompt: true) else { return }
        if selectedDevice?.isOnline != true { await refreshDevices(prompt: true) }
        guard let device = selectedDevice, device.isOnline else {
            errorMessage = "No online device selected. Connect a device and pick it from the device menu."
            return
        }
        isCapturing = true
        defer { isCapturing = false }
        do {
            let image = try ImageIngest.decode(try await adb.screencap(serial: device.id))
            add([(image, Task { await adb.facts(serial: device.id, model: device.model) })], to: destination)
        } catch {
            report(error)
        }
    }

    // MARK: Export

    /// Every mark needs a note before the board leaves the app; the first empty one gets focus.
    private func describes(_ board: Board, before action: String) -> Bool {
        guard let empty = board.marks.firstIndex(where: { $0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            return true
        }
        updateCurrent { $0.selected = empty }
        focusRequest = empty
        show("Describe #\(empty + 1) before \(action)")
        return false
    }

    /// The board and its notes as one image on the clipboard, for pasting into any chat or AI. Writes no files.
    /// Counts as delivered (✓, no warning on close): the quick path ends here.
    func copyImage() async {
        guard canExport, let board = current, describes(board, before: "copying") else { return }
        isExporting = true
        defer { isExporting = false }
        let review = Review(frames: board.frames.map { Frame(image: $0.image) }, marks: board.marks)
        do {
            let (png, tiff) = try await Task.detached { () throws -> (Data, Data?) in
                guard let sheet = AnnotationRenderer.sheet(review) else { throw UIBoardError.imageEncodeFailed }
                // PNG for browsers and Electron apps, TIFF for older Cocoa apps that only read the native type.
                return (try ImageIngest.png(sheet), NSBitmapImageRep(cgImage: sheet).tiffRepresentation(using: .lzw, factor: 0))
            }.value
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setData(png, forType: .png)
            if let tiff { pasteboard.setData(tiff, forType: .tiff) }
            if let i = boards.firstIndex(where: { $0.id == board.id }) { boards[i].exportedRevision = board.revision }
            show("Copied — paste it into any chat")
        } catch {
            report(error)
        }
    }

    func export() async {
        guard canExport, let board = current, describes(board, before: "exporting") else { return }
        isExporting = true
        defer { isExporting = false }
        for frame in board.frames {
            if let task = factsTasks[frame.id] { setFacts(await task.value, frame: frame.id) }
        }
        guard let index = boards.firstIndex(where: { $0.id == board.id }) else { return }
        let snapshot = boards[index]
        let review = Review(frames: snapshot.frames.map { Frame(image: $0.image, facts: $0.facts) },
                            marks: snapshot.marks, refs: snapshot.refs,
                            figmaURL: snapshot.figmaURL.trimmingCharacters(in: .whitespacesAndNewlines))
        let workspace = Prefs.workspaceURL
        do {
            let url = try await Task.detached { try ReviewExporter.export(review, workspace: workspace, now: Date()) }.value
            if let i = boards.firstIndex(where: { $0.id == board.id }) { boards[i].exportedRevision = snapshot.revision }
            exportedURL = url
            lastExport = url
        } catch {
            report(error)
        }
    }

    func openWorkspace() {
        let url = Prefs.workspaceURL
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            NSWorkspace.shared.open(url)
        } catch {
            report(error)
        }
    }

    // MARK: Keyboard

    func consumes(_ event: NSEvent) -> Bool {
        guard let window, event.window === window else { return false }
        let editing = window.firstResponder is NSText
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command, event.charactersIgnoringModifiers == "v" {
            if editing && ImageSource.pasteboardHasText { return false }
            guard let data = ImageSource.pasteboardImage() else { return false }
            paste(data)
            return true
        }
        if flags.isDisjoint(with: [.command, .option, .control, .shift]), !editing,
           event.keyCode == 51 || event.keyCode == 117, let selected = current?.selected {
            deleteMark(at: selected)
            return true
        }
        return false
    }

    // MARK: Feedback

    func show(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(for: .seconds(2))
            if toast == message { toast = nil }
        }
    }

    func report(_ error: Error) {
        errorMessage = error.localizedDescription
    }
}

extension AdbDevice {
    var name: String { (model ?? id).replacingOccurrences(of: "_", with: " ") }
    var menuTitle: String { isOnline ? "\(name) · \(id)" : "\(name) · \(id) — \(state)" }
}
