import CoreGraphics
import Foundation

enum MarkdownRenderer {
    static func render(_ review: Review, created: Date, hits: [[ViewHit]]) -> String {
        let multi = review.frames.count > 1
        let sizes = review.frames.map(\.size)
        let board = BoardLayout.size(for: sizes)
        var lines = [
            "---",
            "format: uiboard-review/\(multi ? 2 : 1)",
            "created: \(timestamp(created))",
            "image: runtime.png",
            "size: \(integer(board.width))x\(integer(board.height))",
        ]
        if !multi { lines += factLines(review.facts, indent: "") }
        if !review.figmaURL.isEmpty { lines.append("figma: \(review.figmaURL)") }
        if !review.refs.isEmpty {
            let refs = review.refs.indices.map { "ref-\($0 + 1).png" }.joined(separator: ", ")
            lines.append("refs: [\(refs)]")
        }
        if multi {
            lines.append("frames:")
            for (index, (frame, offset)) in zip(review.frames, BoardLayout.offsets(for: sizes)).enumerated() {
                let label = Frame.label(at: index)
                lines += [
                    "  - frame: \(label)",
                    "    offset: \(integer(offset.x)),\(integer(offset.y))",
                    "    size: \(frame.image.width)x\(frame.image.height)",
                ]
                lines += factLines(frame.facts, indent: "    ")
                if frame.facts?.hierarchyXML != nil { lines.append("    hierarchy: hierarchy-\(label).xml") }
            }
        }
        lines += ["---", "", "# UI Review"]

        for (index, mark) in review.marks.enumerated() {
            let frame = review.frames[mark.frame]
            let crop = Crop.rect(for: mark, in: frame.size)
            lines += ["", "## #\(index + 1)", ""]
            if multi { lines.append("- frame: \(Frame.label(at: mark.frame))") }
            lines.append("- rect: \(integer(mark.rect.origin.x)),\(integer(mark.rect.origin.y)),\(integer(mark.rect.width)),\(integer(mark.rect.height))")
            if let density = frame.facts?.densityDpi {
                let scale = 160.0 / Double(density)
                lines.append("- dp: \(decimals(mark.rect) { $0 * scale })")
            }
            if let scale = frame.facts?.scale, scale > 0 {
                lines.append("- pt: \(decimals(mark.rect) { $0 / scale })")
            }
            lines.append("- crop: crops/\(index + 1).png @ \(integer(crop.origin.x)),\(integer(crop.origin.y))")
            if frame.facts != nil, index < hits.count, !hits[index].isEmpty {
                let value = hits[index].prefix(3).map(viewDescription).joined(separator: " · ")
                lines.append("- views: \(value)")
            }
            lines += ["", mark.note]
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func factLines(_ facts: DeviceFacts?, indent: String) -> [String] {
        guard let facts else { return [] }
        var lines = ["\(indent)source: \(facts.source.rawValue)"]
        if let device = device(facts) { lines.append("\(indent)device: \(device)") }
        if let density = facts.densityDpi { lines.append("\(indent)density: \(density)") }
        if let scale = facts.scale, scale > 0 { lines.append("\(indent)scale: \(trimmed(scale))") }
        if let activity = facts.activity, !activity.isEmpty { lines.append("\(indent)activity: \(activity)") }
        return lines
    }

    /// `model (serial)`, or whichever of the two exists. Android models come as `Pixel_7`; an iPhone's name is
    /// the user's own ("Carl’s iPhone") and stays as is. Importer splits at the last " (".
    private static func device(_ facts: DeviceFacts) -> String? {
        let raw = facts.source == .adb ? facts.model?.replacingOccurrences(of: "_", with: " ") : facts.model
        let parts = [raw, facts.serial]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        switch parts.count {
        case 2: return "\(parts[0]) (\(parts[1]))"
        case 1: return parts[0]
        default: return nil
        }
    }

    /// At most 2 decimals, no trailing zeros: 2, 2.88, 2.61.
    private static func trimmed(_ value: Double) -> String {
        var text = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXX"
        return formatter.string(from: date)
    }

    private static func integer(_ value: CGFloat) -> Int { Int(value.rounded()) }

    /// `x,y,w,h` converted to dp or pt, 1 decimal each.
    private static func decimals(_ rect: CGRect, _ convert: (Double) -> Double) -> String {
        [rect.origin.x, rect.origin.y, rect.width, rect.height]
            .map { String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), convert(Double($0))) }
            .joined(separator: ",")
    }

    private static func viewDescription(_ hit: ViewHit) -> String {
        let className = hit.className.split(separator: ".").last.map(String.init) ?? hit.className
        return "\(hit.resourceId) [\(className) \(integer(hit.bounds.origin.x)),\(integer(hit.bounds.origin.y)),\(integer(hit.bounds.width)),\(integer(hit.bounds.height))]"
    }
}

enum Exporter {
    static func export(_ review: Review, workspace: URL, now: Date) throws -> URL {
        let fileManager = FileManager.default
        let day = datePart(now, format: "yyyy-MM-dd")
        let time = datePart(now, format: "HH-mm-ss")
        let dayDirectory = workspace.appendingPathComponent(day, isDirectory: true)

        do {
            try fileManager.createDirectory(at: dayDirectory, withIntermediateDirectories: true)
        } catch {
            throw UIBoardError.exportFailed(error.localizedDescription)
        }

        var suffix = 1
        var finalDirectory: URL
        var temporaryDirectory: URL
        repeat {
            let name = suffix == 1 ? time : "\(time)-\(suffix)"
            finalDirectory = dayDirectory.appendingPathComponent(name, isDirectory: true)
            temporaryDirectory = dayDirectory.appendingPathComponent(".\(name).tmp", isDirectory: true)
            suffix += 1
        } while fileManager.fileExists(atPath: finalDirectory.path)
            || fileManager.fileExists(atPath: temporaryDirectory.path)

        return try publish(review, now: now, via: temporaryDirectory) { temporary in
            try fileManager.moveItem(at: temporary, to: finalDirectory)
            return finalDirectory
        }
    }

    /// Same path, so History keeps one entry and a path already handed out stays valid. Marks that went away take
    /// their crops with them: the whole folder is swapped, not written over.
    static func export(_ review: Review, replacing directory: URL, now: Date) throws -> URL {
        let fileManager = FileManager.default
        let temporaryDirectory = directory.deletingLastPathComponent()
            .appendingPathComponent(".\(directory.lastPathComponent).tmp", isDirectory: true)
        try? fileManager.removeItem(at: temporaryDirectory)   // left behind by a crash; exports never overlap
        return try publish(review, now: now, via: temporaryDirectory) { temporary in
            _ = try fileManager.replaceItemAt(directory, withItemAt: temporary)
            return directory
        }
    }

    /// Writes the whole review into `temporaryDirectory`, then `place` puts it where it belongs. Nothing half
    /// written is ever visible, and on any failure the temporary directory is gone.
    private static func publish(
        _ review: Review,
        now: Date,
        via temporaryDirectory: URL,
        place: (URL) throws -> URL
    ) throws -> URL {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: false)
        } catch {
            throw UIBoardError.exportFailed(error.localizedDescription)
        }

        var completed = false
        defer {
            if !completed {
                try? fileManager.removeItem(at: temporaryDirectory)
            }
        }

        do {
            let multi = review.frames.count > 1
            let frames = review.frames
            guard
                let runtime = BoardComposer.compose(frames.map(\.image)),
                let annotated = BoardComposer.annotated(review)
            else {
                throw UIBoardError.imageEncodeFailed
            }
            try ImageCodec.png(runtime).write(to: temporaryDirectory.appendingPathComponent("runtime.png"))
            try ImageCodec.png(annotated).write(to: temporaryDirectory.appendingPathComponent("annotated.png"))

            let cropsDirectory = temporaryDirectory.appendingPathComponent("crops", isDirectory: true)
            try fileManager.createDirectory(at: cropsDirectory, withIntermediateDirectories: false)
            for (index, mark) in review.marks.enumerated() {
                let frame = frames[mark.frame]
                let rect = Crop.rect(for: mark, in: frame.size)
                guard !rect.isNull, !rect.isEmpty, let crop = frame.image.cropping(to: rect) else {
                    throw UIBoardError.exportFailed("Could not crop mark #\(index + 1).")
                }
                try ImageCodec.png(crop).write(to: cropsDirectory.appendingPathComponent("\(index + 1).png"))
            }

            for (index, reference) in review.refs.enumerated() {
                try ImageCodec.png(reference).write(to: temporaryDirectory.appendingPathComponent("ref-\(index + 1).png"))
            }

            for (index, frame) in frames.enumerated() {
                guard let hierarchy = frame.facts?.hierarchyXML else { continue }
                let name = multi ? "hierarchy-\(Frame.label(at: index)).xml" : "hierarchy.xml"
                try hierarchy.write(to: temporaryDirectory.appendingPathComponent(name))
            }
            let hits: [[ViewHit]] = review.marks.map { mark in
                frames[mark.frame].facts?.hierarchyXML.map { HierarchyHitTester.views(for: mark.rect, hierarchyXML: $0) } ?? []
            }
            let markdown = MarkdownRenderer.render(review, created: now, hits: hits)
            try Data(markdown.utf8).write(to: temporaryDirectory.appendingPathComponent("review.md"))

            let placed = try place(temporaryDirectory)
            completed = true
            return placed
        } catch let error as UIBoardError {
            throw error
        } catch {
            throw UIBoardError.exportFailed(error.localizedDescription)
        }
    }

    private static func datePart(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter.string(from: date)
    }
}
