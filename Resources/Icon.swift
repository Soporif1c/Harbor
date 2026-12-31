import AppKit

func paint(_ n:Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!
    NSGraphicsContext.current = ctx
    ctx.cgContext.scaleBy(x:CGFloat(n)/1024,y:CGFloat(n)/1024)
    let shape = NSBezierPath(roundedRect:NSRect(x:92,y:92,width:840,height:840),xRadius:192,yRadius:192)
    let top = NSColor(srgbRed:0.11,green:0.27,blue:0.39,alpha:1)
    let bottom = NSColor(srgbRed:0.025,green:0.055,blue:0.15,alpha:1)
    NSGradient(starting:bottom,ending:top)!.draw(in:shape,angle:80)
    NSColor.white.withAlphaComponent(0.23).setStroke()
    shape.lineWidth = 6; shape.stroke()
    let mint = NSColor(srgbRed:0.33,green:0.96,blue:0.82,alpha:1)
    let p = NSBezierPath()
    p.move(to:NSPoint(x:313,y:708)); p.line(to:NSPoint(x:493,y:553)); p.line(to:NSPoint(x:313,y:398))
    p.lineWidth = 77; p.lineCapStyle = .round; p.lineJoinStyle = .round
    NSColor.white.setStroke(); p.stroke()
    mint.setStroke()
    let line = NSBezierPath()
    line.move(to:NSPoint(x:557,y:415)); line.line(to:NSPoint(x:719,y:415))
    line.lineWidth = 67; line.lineCapStyle = .round; line.stroke()
    let wave = NSBezierPath()
    wave.move(to:NSPoint(x:214,y:270))
    wave.curve(to:NSPoint(x:512,y:270),controlPoint1:NSPoint(x:350,y:365),controlPoint2:NSPoint(x:398,y:260))
    wave.curve(to:NSPoint(x:810,y:270),controlPoint1:NSPoint(x:635,y:280),controlPoint2:NSPoint(x:682,y:367))
    wave.lineWidth = 40; wave.lineCapStyle = .round; wave.stroke()
    NSGraphicsContext.current = nil
    return bitmap.representation(using:.png,properties:[:])!
}
for n in [16,32,128,256,512] {
    for s in 1...2 {
        let path = ".build/Harbor.iconset/icon_\(n)x\(n)" + (s == 2 ? "@2x" : "") + ".png"
        try paint(n*s).write(to:URL(fileURLWithPath:path))
    }
}
