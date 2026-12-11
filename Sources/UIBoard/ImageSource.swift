import AppKit
import UniformTypeIdentifiers

enum ImageSource {
    static let dropTypes: [UTType] = [.fileURL, .image]

    /// Finder's ⌘C puts the file's icon on the pasteboard as TIFF next to the file URL: the file is what was copied.
    static func pasteboardImage() -> Data? {
        let pasteboard = NSPasteboard.general
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if let data = urls.lazy.compactMap(imageFile).first { return data }
        return pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
    }

    /// Files a service was handed: Finder sends file URLs; a path selected in a terminal arrives as text,
    /// which the system usually converts to a file URL too, so the text is only a fallback.
    static func fileURLs(on pasteboard: NSPasteboard) -> [URL] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls }
        let lines = pasteboard.string(forType: .string)?.split(whereSeparator: \.isNewline) ?? []
        return lines.map { URL(fileURLWithPath: ($0.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath) }
    }

    static var pasteboardHasText: Bool {
        NSPasteboard.general.string(forType: .string) != nil
    }

    static func load(_ providers: [NSItemProvider]) async -> (images: [Data], folders: [URL]) {
        var files: [URL] = []
        var images: [Data] = []
        var folders: [URL] = []
        for provider in providers {
            if let url = await fileURL(provider) {
                if isDirectory(url) { folders.append(url) } else { files.append(url) }
            } else if let data = await imageData(provider) {
                images.append(data)
            }
        }
        return (read(imageFiles(files)) + images, folders)
    }

    /// Images or folders of images; nil when the panel is cancelled.
    static func open(multiple: Bool) -> [Data]? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = multiple
        guard panel.runModal() == .OK else { return nil }
        return read(imageFiles(panel.urls))
    }

    /// Image files in Finder name order ("9" before "10"), so frames A, B, C follow the file numbering.
    /// A folder contributes the images directly inside it; its subfolders are not searched.
    static func imageFiles(_ urls: [URL]) -> [URL] {
        urls.flatMap { isDirectory($0) ? contents(of: $0) : [$0] }
            .filter(isImage)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func read(_ files: [URL]) -> [Data] {
        files.compactMap { try? Data(contentsOf: $0) }
    }

    private static func imageFile(_ url: URL) -> Data? {
        isImage(url) ? try? Data(contentsOf: url) : nil
    }

    private static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func contents(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
    }

    private static func fileURL(_ provider: NSItemProvider) async -> URL? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func imageData(_ provider: NSItemProvider) async -> Data? {
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
