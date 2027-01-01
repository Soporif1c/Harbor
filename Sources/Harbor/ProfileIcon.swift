import SwiftUI
import ImageIO
import UniformTypeIdentifiers

enum ProfileIcon: Codable, Equatable {
    case symbol(String, ServerColor?)
    case glyph(String)
    case bitmap(Data)

    static let symbols = [
        "server.rack", "folder.fill", "externaldrive.fill", "internaldrive.fill", "cylinder.fill", "archivebox.fill", "shippingbox.fill", "tray.full.fill",
        "cloud.fill", "globe", "network", "wifi", "antenna.radiowaves.left.and.right", "point.3.connected.trianglepath.dotted", "house.fill", "building.2.fill",
        "lock.shield.fill", "key.fill", "shield.fill", "eye.fill", "bolt.fill", "flame.fill", "heart.fill", "star.fill",
        "terminal.fill", "chevron.left.forwardslash.chevron.right", "cpu.fill", "memorychip.fill", "desktopcomputer", "laptopcomputer", "gearshape.fill", "wrench.and.screwdriver.fill"
    ]
    static let glyphs = ["🚀","🌍","🛰️","☁️","🔐","🛡️","💻","🐧",
                         "📦","🐳","🗄️","🧪","🛠️","🧩","⚙️","⚡️",
                         "🇺🇸","🇨🇦","🇧🇷","🇬🇧","🇮🇪","🇫🇷","🇩🇪","🇳🇱",
                         "🇷🇺","🇰🇿","🇫🇮","🇸🇪","🇵🇱","🇹🇷","🇯🇵","🇸🇬"]
    static let types: [UTType] = [.png, .jpeg, .heic]
    static let side = 48
    private static let bytes = side * side * 4
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let alpha = CGImageAlphaInfo.premultipliedLast.rawValue

    var valid: Bool {
        switch self {
        case .symbol(let name, _): return Self.symbols.contains(name)
        case .glyph(let text):
            guard text.utf8.count <= 64, text.count == 1, let first = text.unicodeScalars.first,
                  !first.properties.isWhitespace, !first.properties.isDefaultIgnorableCodePoint,
                  !CharacterSet.nonBaseCharacters.contains(first) else { return false }
            return text.unicodeScalars.allSatisfy {
                $0.value == 0x200D || !CharacterSet.controlCharacters.contains($0)
            }
        case .bitmap(let data): return data.count == Self.bytes
        }
    }

    // Only the small RGBA buffer is portable. No paths, EXIF, or encoded image
    // formats from profile imports are handed to an image decoder.
    static func load(_ url: URL) throws -> Self {
        let invalid = L("Choose a PNG, JPEG or HEIC image up to 10 MB and 24 megapixels.",
                        "Выберите PNG, JPEG или HEIC до 10 МБ и 24 мегапикселей.")
        let data = try Keys.readRegularFile(url.path, maxBytes: 10 * 1024 * 1024, missingMessage: invalid, tooLargeMessage: invalid)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: side]
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              let type = CGImageSourceGetType(source), types.contains(where: { $0.identifier == type as String }),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 24_000_000 / h,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: space, bitmapInfo: alpha),
              let pixels = context.data else { throw Problem(invalid) }
        let edge = CGFloat(side)
        let scale = edge / CGFloat(max(thumbnail.width, thumbnail.height))
        let width = CGFloat(thumbnail.width) * scale, height = CGFloat(thumbnail.height) * scale
        context.clear(CGRect(x: 0, y: 0, width: edge, height: edge))
        context.interpolationQuality = .high
        context.draw(thumbnail, in: CGRect(x: (edge-width)/2, y: (edge-height)/2, width: width, height: height))
        return .bitmap(Data(bytes: pixels, count: bytes))
    }

    static func image(_ data: Data) -> CGImage? {
        guard data.count == bytes, let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: alpha), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    static func validate(_ hosts: [Host], folders: [String], icons: [String: ProfileIcon]?) throws {
        guard folders.allSatisfy({ $0.utf8.count <= Library.pathLimit }),
              hosts.allSatisfy({ $0.group.utf8.count <= Library.pathLimit }) else { throw Library.pathTooLong }
        let invalid = Problem(L("Invalid profile icon.", "Некорректная иконка профиля."))
        guard hosts.allSatisfy({ $0.icon?.valid != false }) else { throw invalid }
        guard let icons, !icons.isEmpty else { return }
        var pending = Set(icons.keys)
        guard !pending.contains(""), icons.values.allSatisfy(\.valid) else { throw invalid }
        for path in folders + hosts.map(\.group) where !pending.isEmpty {
            pending.subtract(path.ancestors)
        }
        guard pending.isEmpty else { throw invalid }
    }
}

struct ProfileMark: View {
    let icon: ProfileIcon?
    let fallback: String
    var tint: Color = .accent
    var size: CGFloat = 17
    var badge = false

    private var color: Color {
        if case .symbol(_, let tag) = icon { return tag?.color ?? .accent }
        return tint
    }

    @ViewBuilder private var mark: some View {
        let edge = badge ? size * 0.64 : size
        switch icon {
        case .glyph(let text):
            Text(verbatim: text).font(.system(size: edge * 0.91, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
        case .bitmap(let data):
            if let image = ProfileIcon.image(data) {
                Image(decorative: image, scale: 2).resizable().frame(width: edge, height: edge)
                    .clipShape(RoundedRectangle(cornerRadius: edge * 0.18))
            }
        default:
            let symbol: String = {
                if case .symbol(let name, _) = icon { return name }
                return fallback
            }()
            Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(color)
                .frame(width: edge * 0.91, height: edge * 0.86)
        }
    }

    var body: some View {
        mark.frame(width: size, height: size)
            .background(color.opacity(badge ? 0.13 : 0), in: RoundedRectangle(cornerRadius: size * 0.29))
            .accessibilityHidden(true)
    }
}

struct EditIconButton: View {
    @Binding var icon: ProfileIcon?
    let fallback: String
    @State private var choosing = false
    var body: some View {
        Button { choosing = true } label: {
            ProfileMark(icon: icon, fallback: fallback, size: 38, badge: true)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "pencil.circle.fill").symbolRenderingMode(.palette)
                        .foregroundStyle(Color.base, Color.mintText).font(.system(size: 16)).offset(x: 3, y: 3)
                }
        }
        .buttonStyle(.plain).help(IconChooser.title).accessibilityLabel(IconChooser.title)
        .sheet(isPresented: $choosing) {
            IconChooser(initial: icon, fallback: fallback) { icon = $0 }
        }
    }
}

struct IconChooser: View {
    static var title: String { L("Change Icon…", "Изменить иконку…") }
    private enum Section { case symbols, emoji, image }
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var ws: Workspace
    @State private var section: Section
    @State private var selection: ProfileIcon?
    @State private var color: ServerColor?
    @State private var glyph = ""
    @FocusState private var enteringGlyph: Bool
    @State private var issue = ""
    let fallback: String
    let apply: (ProfileIcon?) -> Void

    init(initial: ProfileIcon?, fallback: String, apply: @escaping (ProfileIcon?) -> Void) {
        self.fallback = fallback
        self.apply = apply
        _selection = State(initialValue: initial)
        switch initial {
        case .symbol(_, let tag):
            _color = State(initialValue: tag)
            _section = State(initialValue: .symbols)
        case .glyph(let text):
            _glyph = State(initialValue: text)
            _section = State(initialValue: .emoji)
        case .bitmap: _section = State(initialValue: .image)
        case nil: _section = State(initialValue: .symbols)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                ProfileMark(icon: selection, fallback: fallback, size: 48, badge: true)
                Text(fallback == "server.rack" ? L("Server Icon", "Иконка сервера") : L("Folder Icon", "Иконка папки"))
                    .font(.title2.bold())
                Spacer()
                Button(L("Use Default", "По умолчанию")) {
                    selection = nil
                    color = nil
                    glyph = ""
                    issue = ""
                }.buttonStyle(.link)
            }
            Picker("", selection: $section) {
                Text(L("Symbols", "Символы")).tag(Section.symbols)
                Text(L("Emoji", "Эмодзи")).tag(Section.emoji)
                Text(L("Image", "Картинка")).tag(Section.image)
            }.labelsHidden().pickerStyle(.segmented)
            VStack(spacing: 14) {
                switch section {
                case .symbols:
                    grid(ProfileIcon.symbols) { .symbol($0, color) }
                    HStack(spacing: 12) {
                        Text(L("Color", "Цвет")).foregroundStyle(.secondary)
                        ForEach([nil] + ServerColor.allCases.map(Optional.some), id: \.self) { tag in
                            Button {
                                color = tag
                                if case .symbol(let name, _) = selection { selection = .symbol(name, tag) }
                                else { selection = .symbol(fallback, tag) }
                                issue = ""
                            } label: {
                                Circle().fill(tag?.color ?? .accent).frame(width: 20, height: 20)
                                    .overlay { if color == tag { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                            }.buttonStyle(.plain).accessibilityLabel(tag?.title ?? L("Teal", "Бирюзовый"))
                        }
                    }.frame(height: 28)
                case .emoji:
                    grid(ProfileIcon.glyphs) { .glyph($0) }
                    HStack {
                        TextField(L("One emoji or letter", "Один эмодзи или буква"), text: $glyph)
                            .textFieldStyle(.roundedBorder).focused($enteringGlyph)
                            .onChange(of: glyph) { _, value in
                                guard section == .emoji else { return }
                                issue = ""
                                if value.isEmpty {
                                    if case .glyph = selection { selection = nil }
                                } else if ProfileIcon.glyph(value).valid {
                                    selection = .glyph(value)
                                } else {
                                    issue = L("Enter one emoji or letter.", "Введите один эмодзи или букву.")
                                }
                            }
                        Button(L("Emoji Keyboard", "Панель эмодзи")) {
                            enteringGlyph = true
                            DispatchQueue.main.async {
                                guard enteringGlyph, !ws.locked else { return }
                                (NSApp.keyWindow?.firstResponder as? NSTextView)?.selectAll(nil)
                                NSApp.orderFrontCharacterPalette(nil)
                            }
                        }
                    }.frame(height: 28)
                case .image:
                    Spacer()
                    ProfileMark(icon: selection, fallback: fallback, size: 70, badge: true)
                    Button(L("Choose Image…", "Выбрать картинку…"), systemImage: "photo") { chooseImage() }
                    Text(L("PNG, JPEG or HEIC · Up to 10 MB and 24 MP\nOnly the thumbnail is saved.",
                           "PNG, JPEG или HEIC · До 10 МБ и 24 Мп\nСохранится только миниатюра."))
                        .font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Spacer()
                }
            }.frame(maxWidth: .infinity).frame(height: 208)
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button(L("Cancel", "Отмена")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L("Done", "Готово")) {
                    guard !ws.locked, !ws.readOnly else { return }
                    apply(selection)
                    dismiss()
                }.buttonStyle(Primary()).keyboardShortcut(.defaultAction).disabled(!issue.isEmpty || ws.readOnly)
            }
        }.padding(22).frame(width: 404)
        .onChange(of: section) { _, mode in
            issue = ""
            if mode == .emoji {
                if case .glyph(let text) = selection { glyph = text }
                else { glyph = "" }
            }
        }
    }

    private func grid(_ items: [String], icon: @escaping (String) -> ProfileIcon) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 8), count: 8), spacing: 4) {
            ForEach(items, id: \.self) { value in
                let choice = icon(value)
                let selected = choice == selection
                Button {
                    selection = choice
                    if section == .emoji { glyph = value }
                    issue = ""
                } label: {
                    ProfileMark(icon: choice, fallback: fallback, size: 21)
                        .frame(width: 38, height: 38).contentShape(Rectangle())
                        .background(Color.accent.opacity(selected ? 0.17 : 0), in: RoundedRectangle(cornerRadius: 9))
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.accent.opacity(selected ? 1 : 0)))
                }.buttonStyle(.plain).accessibilityLabel(value)
            }
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ProfileIcon.types
        guard panel.runModal() == .OK, !ws.locked, let url = panel.url else { return }
        do { selection = try ProfileIcon.load(url); issue = "" }
        catch { issue = error.localizedDescription }
    }
}
