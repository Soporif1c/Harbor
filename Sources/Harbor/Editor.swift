import SwiftUI
import ImageIO

struct FilePreview: Identifiable {
    let id = UUID()
    let name: String
    let image: CGImage?
    let text: String?

    init(name: String, data: Data) throws {
        self.name = name
        if data.count <= 1_048_576, !data.contains(0), let value = String(data: data, encoding: .utf8) {
            text = value
            image = nil
            return
        }
        let unsupported = Problem(L("Preview supports UTF-8 up to 1 MB and common images up to 8 MB.",
                                    "Просмотр доступен для UTF-8 до 1 МБ и изображений до 8 МБ."))
        guard data.count <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              ["public.jpeg","public.png","com.compuserve.gif","public.heic","org.webmproject.webp","public.tiff"].contains(type),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 40_000_000 / h else { throw unsupported }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 1600,
                                       kCGImageSourceCreateThumbnailWithTransform: true]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw unsupported }
        image = thumbnail
        text = nil
    }
}

struct PreviewSheet: View {
    @Environment(\.dismiss) var dismiss
    let preview: FilePreview
    var body: some View {
        VStack {
            HStack {
                Label(preview.name, systemImage: "eye").lineLimit(1).font(.headline)
                Spacer()
                Button(L("Close", "Закрыть")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if let image = preview.image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if let text = preview.text {
                ScrollView([.vertical, .horizontal]) {
                    Text(verbatim: text).font(.body.monospaced()).textSelection(.enabled).fixedSize()
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Spacer(minLength: 0)
        }.padding(18).frame(width: 660, height: 465)
    }
}

enum EditorBackup {
    static func folder() throws -> URL {
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let dir = root.appendingPathComponent("Harbor Editor Backups", isDirectory: true)
        guard mkdir(dir.path, 0o700) == 0 || errno == EEXIST else { throw POSIXError(.EACCES) }
        var info = stat()
        guard lstat(dir.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw POSIXError(.EACCES) }
        return dir
    }

    @discardableResult static func save(_ file: EditingFile, into folder: URL) throws -> URL {
        let parent = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW)
        guard parent >= 0 else { throw POSIXError(.EACCES) }
        defer { Darwin.close(parent) }
        var st = stat()
        guard fstat(parent, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o077 == 0 else { throw POSIXError(.EACCES) }
        let filtered = String(file.name.filter { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }.prefix(72))
        let suffix = filtered.isEmpty ? "file" : filtered
        let name = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))-\(suffix).bak"
        let fd = openat(parent, name, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: Data(file.original.utf8))
            try handle.synchronize()
            try handle.close()
        } catch {
            unlinkat(parent, name, 0)
            throw error
        }
        return folder.appendingPathComponent(name)
    }
}

extension SFTP {
    func saveEdit(_ file: EditingFile, backup: Bool, folder: URL? = nil) throws {
        let current = try readText(file.path)
        guard current.utf8.elementsEqual(file.original.utf8) else {
            throw Problem(L("The server file changed. Copy your edits and reopen it.", "Файл на сервере изменился. Скопируйте свои правки и откройте файл заново."))
        }
        if backup { try EditorBackup.save(file, into: folder ?? EditorBackup.folder()) }
        try writeText(file.content, to: file.path)
    }
}

private final class LineRuler: NSRulerView {
    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let view = clientView as? NSTextView, let layout = view.layoutManager, let box = view.textContainer else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                                   .foregroundColor: NSColor.secondaryLabelColor]
        let text = view.string as NSString
        let visible = layout.glyphRange(forBoundingRect: view.visibleRect, in: box)
        let start = layout.characterRange(forGlyphRange: visible, actualGlyphRange: nil).location
        var number = 1
        var location = 0
        while location < start && location < text.length {
            location = NSMaxRange(text.lineRange(for: NSRange(location: location, length: 0)))
            if location <= start { number += 1 }
        }
        func draw(_ y: CGFloat) {
            let label = String(number) as NSString
            label.draw(at: NSPoint(x: ruleThickness - label.size(withAttributes: attrs).width - 7,
                                   y: convert(NSPoint(x: 0, y: y + view.textContainerOrigin.y), from: view).y + 1), withAttributes: attrs)
        }
        layout.enumerateLineFragments(forGlyphRange: visible) { frame, _, _, glyphs, _ in
            let i = layout.characterIndexForGlyph(at: glyphs.location)
            if text.lineRange(for: NSRange(location: i, length: 0)).location == i { draw(frame.minY); number += 1 }
        }
        if layout.extraLineFragmentTextContainer != nil { draw(layout.extraLineFragmentRect.minY) }
    }
}

struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    let findRequest: Int
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        var work: DispatchWorkItem?
        var observer: NSObjectProtocol?
        init(_ parent: CodeEditor) { self.parent = parent }
        deinit {
            work?.cancel()
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            view.enclosingScrollView?.verticalRulerView?.needsDisplay = true
            work?.cancel()
            let pending = DispatchWorkItem { [weak view] in if let view { Self.highlight(view) } }
            work = pending
            DispatchQueue.main.asyncAfter(deadline: .now()+0.22, execute: pending)
        }
        static func highlight(_ view: NSTextView) {
            guard let layout = view.layoutManager else { return }
            let value = view.string
            let range = NSRange(value.startIndex..., in: value)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            let rules: [(String, NSColor)] = [
                (#"\b(true|false|null|yes|no|on|off|server|location|listen|include|return|if|then|fi|else|export|[0-9]+)\b"#, .systemPurple),
                (#"(?m)^[ \t]*[A-Za-z0-9_.-]+[ \t]*[:=]"#, .systemTeal),
                (#""[^"\r\n]*"|'[^'\r\n]*'"#, .systemOrange),
                (#"(?m)^[ \t]*(#|//|;)[^\r\n]*"#, .systemGray)
            ]
            for (pattern, color) in rules {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                var count = 0
                regex.enumerateMatches(in: value, range: range) { result, _, stop in
                    guard let result else { return }
                    layout.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: result.range)
                    count += 1
                    if count >= 12_000 { stop.pointee = true }
                }
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false
        view.importsGraphics = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.usesFindBar = true
        view.allowsUndo = true
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.string = text
        view.delegate = context.coordinator
        let ruler = LineRuler(scrollView: scroll, orientation: .verticalRuler)
        ruler.clientView = view
        ruler.ruleThickness = 52
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        scroll.contentView.postsBoundsChangedNotifications = true
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: scroll.contentView,
            queue: .main
        ) { [weak ruler] _ in
            ruler?.needsDisplay = true
        }
        Coordinator.highlight(view)
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let requested = findRequest != context.coordinator.parent.findRequest
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text {
            view.string = text
            scroll.verticalRulerView?.needsDisplay = true
            Coordinator.highlight(view)
        }
        guard requested else { return }
        view.window?.makeFirstResponder(view)
        let item = NSMenuItem()
        item.tag = Int(NSFindPanelAction.showFindPanel.rawValue)
        view.performFindPanelAction(item)
    }
    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        coordinator.work?.cancel()
        coordinator.work = nil
        if let observer = coordinator.observer {
            NotificationCenter.default.removeObserver(observer)
            coordinator.observer = nil
        }
    }
}
