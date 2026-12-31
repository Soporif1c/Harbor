import SwiftUI

extension Color {
    init(_ rgb:Int) { self.init(red:Double(rgb>>16)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255) }
    static let accent = Color(0x20c7af)
    static let surface = Color(0x121a28)
    static let base = Color(0x0d131e)
    static let mintText = Color(0x65efda)
}
struct IconButton: View {
    var icon:String
    var hint:String
    var action:()->Void
    @State private var hover = false
    var body: some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium))
                .frame(width:28,height:28).contentShape(Rectangle())
                .background(.primary.opacity(hover ? 0.1 : 0),in:RoundedRectangle(cornerRadius:7))
        }.buttonStyle(.plain).help(hint).accessibilityLabel(hint).onHover { hover = $0 }
    }
}
struct Primary: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration:Configuration) -> some View {
        configuration.label.font(.system(size:13,weight:.semibold)).padding(.horizontal,15).frame(height:34)
            .foregroundStyle(Color(0x052a2c)).background(Color(0x50e2c9),in:RoundedRectangle(cornerRadius:10))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.48)
    }
}
extension View {
    func card(_ radius:CGFloat = 14) -> some View {
        modifier(Card(radius:radius))
    }
}
struct Card:ViewModifier {
    @Environment(\.colorScheme) var scheme
    var radius:CGFloat
    func body(content:Content) -> some View {
        content.background(scheme == .dark ? Color.surface : .white,in:RoundedRectangle(cornerRadius:radius))
            .overlay(RoundedRectangle(cornerRadius:radius).stroke(.primary.opacity(0.08)))
    }
}
struct BadgeIcon: View {
    var icon:String
    var color:Color = .accent
    var size:CGFloat = 38
    var body: some View {
        Image(systemName:icon).font(.system(size:size*0.46,weight:.medium)).foregroundStyle(color)
            .frame(width:size,height:size).background(color.opacity(0.13),in:RoundedRectangle(cornerRadius:size*0.29))
    }
}
struct HarborArt: View {
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x:size.width/400,y:size.height/210)
            func poly(_ points:[(Double,Double)],_ color:Color) {
                var p = Path()
                for (i,v) in points.enumerated() {
                    let pt = CGPoint(x:v.0,y:v.1)
                    if i == 0 { p.move(to:pt) } else { p.addLine(to:pt) }
                }
                p.closeSubpath()
                c.fill(p,with:.color(color))
            }
            func box(_ x:Double,_ y:Double,_ w:Double,_ h:Double,_ color:Color) {
                c.fill(Path(CGRect(x:x,y:y,width:w,height:h)),with:.color(color))
            }
            let mint = Color(0x91fbed), ink = Color(0x0c243b)
            for i in 1...40 {
                let x = Double(i*93%399), y = Double(i*i*23%120)
                box(x,y,1.5,1.5,.white.opacity(0.45))
            }
            c.fill(Path(ellipseIn:CGRect(x:287,y:22,width:116,height:116)),with:.linearGradient(Gradient(colors:[Color(0x87f6de),Color(0x3e9baf)]),startPoint:CGPoint(x:330,y:20),endPoint:CGPoint(x:330,y:135)))
            poly([(12,147),(93,107),(128,115),(168,98),(216,120),(287,86),(320,104),(400,77),(400,154)],Color(0x26607b))
            poly([(60,155),(155,111),(206,140),(239,119),(285,129),(340,105),(363,117),(400,101),(400,153)],Color(0x164460))
            box(0,144,400,66,Color(0x17516b))
            for i in 0..<38 {
                box(Double(i*47%400),Double(146+i*13%65),Double(5+i*13%28),1.4,mint.opacity(0.29))
            }
            poly([(400,121),(358,138),(326,131),(297,148),(269,146),(238,165),(207,169),(193,179),(400,179)],Color(0x102e45))
            poly([(400,149),(379,161),(325,153),(274,165),(254,185),(195,192),(184,199),(400,201)],ink)
            poly([(300,64),(34,5),(12,101),(300,70)],mint.opacity(0.22))
            poly([(287,66),(401,44),(401,80),(287,71)],mint.opacity(0.23))
            poly([(283,80),(306,80),(318,155),(272,155)],Color(0xd0ece8))
            poly([(299,80),(306,80),(318,155),(305,155)],Color(0x6091a3))
            poly([(280,99),(309,99),(312,117),(278,117)],Color(0x16888e))
            box(279,76,32,6,ink)
            box(284,59,22,17,ink)
            box(287,61,16,12,Color(0xffedac))
            box(294,60,2,14,ink)
            poly([(279,59),(295,46),(311,59)],ink)
            box(294,40,2,9,ink)
            box(290,137,9,18,ink)
            box(292,88,5,7,ink)
            box(292,123,5,7,ink)
            poly([(124,163),(161,163),(155,169),(130,169)],ink)
            poly([(142,125),(142,160),(126,160)],Color(0xb9e8e1))
            poly([(145,132),(145,160),(158,160)],Color(0x6bb2be))
            for (x,y) in [(185.0,66.0),(163,75),(213,81)] {
                poly([(x-9,y-4),(x,y),(x+8,y-5),(x,y+3)],ink)
            }
        }.mask(LinearGradient(colors:[.clear,.white,.white],startPoint:.leading,endPoint:.trailing))
    }
}
struct Tile: View {
    var title:String
    var icon:String
    var color:Color
    var shortcut:String
    var action:()->Void
    @State private var over = false
    var body: some View {
        Button(action:action) {
            VStack(alignment:.leading,spacing:15) {
                HStack { BadgeIcon(icon:icon,color:color); Spacer(); Text(shortcut).foregroundStyle(.secondary).font(.callout) }
                Text(title).font(.system(size:14,weight:.semibold))
            }.padding(16).card().overlay(RoundedRectangle(cornerRadius:14).stroke(color.opacity(over ? 0.7 : 0)))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { over = $0 }
    }
}
