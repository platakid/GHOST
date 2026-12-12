import AppKit
for factor in [2,3] {
    let n = factor*60
    let s = CGFloat(n)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
    NSGradient(starting:NSColor(calibratedRed:0.22,green:0.73,blue:1,alpha:1),ending:NSColor(calibratedRed:0.02,green:0.31,blue:0.95,alpha:1))!.draw(in:NSRect(x:0,y:0,width:s,height:s),angle:-65)
    NSColor.white.setFill()
    let body = NSBezierPath()
    body.move(to:NSPoint(x:s*0.21,y:s*0.2))
    body.line(to:NSPoint(x:s*0.21,y:s*0.54))
    body.appendArc(withCenter:NSPoint(x:s*0.50,y:s*0.54),radius:s*0.29,startAngle:180,endAngle:0,clockwise:true)
    for (x,y) in [(0.79,0.2),(0.65,0.29),(0.50,0.19),(0.35,0.29)] {body.line(to:NSPoint(x:s*CGFloat(x),y:s*CGFloat(y)))}
    body.close()
    body.fill()
    NSColor.systemBlue.setFill()
    for x in [0.37,0.55] { NSBezierPath(roundedRect:NSRect(x:s*CGFloat(x),y:s*0.48,width:s*0.08,height:s*0.14),xRadius:s*0.04,yRadius:s*0.04).fill() }
    NSGraphicsContext.restoreGraphicsState()
    let url = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("AppIcon60x60@\(factor)x.png")
    try bitmap.representation(using:.png,properties:[:])!.write(to:url)
}
