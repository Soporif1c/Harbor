import SwiftUI
import AppKit

// The two icons and their localized labels belong to Finder.
struct InstallerArt: View {
    let version: String

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color(0x0b1c34), Color(0x133758), Color(0x21767f)],
                               startPoint: .leading, endPoint: .trailing)
                HarborArt().frame(width: 350, height: 184).frame(maxWidth: .infinity, alignment: .trailing)
                VStack(alignment: .leading, spacing: 10) {
                    Text("SSH   /   SFTP   /   macOS").font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .tracking(1).foregroundStyle(Color.mintText)
                    HStack(alignment: .center, spacing: 16) {
                        Text("Harbor").font(.system(size: 46, weight: .bold, design: .rounded))
                        Text(version).font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.white.opacity(0.12), in: Capsule())
                    }
                    Text("Drag Harbor to Applications").font(.system(size: 16, weight: .medium))
                    Text("Перетащите Harbor в «Программы»").font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.78))
                }.foregroundStyle(.white).padding(.leading, 38)
            }.frame(height: 184)
            ZStack {
                LinearGradient(colors: [Color(0xf6fafc),Color(0xdce9f2)], startPoint: .top, endPoint: .bottom)
                ForEach([158,522], id: \.self) { x in
                    RoundedRectangle(cornerRadius: 30)
                        .fill(.white.opacity(0.86))
                        .frame(width: 170,height: 150)
                        .shadow(color: Color(0x102944).opacity(0.08),radius: 10,y: 5)
                        .position(x: CGFloat(x),y: 98)
                }
                Canvas { ctx,_ in
                    var line = Path()
                    line.move(to: CGPoint(x: 283,y: 98))
                    line.addLine(to: CGPoint(x: 395,y: 98))
                    line.move(to: CGPoint(x: 376,y: 79))
                    line.addLine(to: CGPoint(x: 395,y: 98))
                    line.addLine(to: CGPoint(x: 376,y: 117))
                    ctx.stroke(line,with: .linearGradient(Gradient(colors: [Color(0x43cbb7),Color(0x087985)]),
                                                          startPoint: CGPoint(x: 283,y: 98),endPoint: CGPoint(x: 395,y: 98)),
                               style: StrokeStyle(lineWidth: 6,lineCap: .round,lineJoin: .round))
                }
            }
        }.frame(width: 680, height: 420)
    }
}

@main struct Artwork {
    @MainActor static func main() throws {
        let renderer = ImageRenderer(content: InstallerArt(version: CommandLine.arguments[1]))
        for scale in [1,2] {
            renderer.scale = CGFloat(scale)
            guard let cg = renderer.cgImage,
                  let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { exit(1) }
            let name = scale == 1 ? "install.png" : "install@2x.png"
            try png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name))
        }
    }
}
