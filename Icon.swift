import AppKit
for factor in [2,3] {
    let n = factor*60
    let s = CGFloat(n)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:n,pixelsHigh:n,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
    NSColor(white:0.065,alpha:1).setFill()
    NSBezierPath(rect:NSRect(x:0,y:0,width:s,height:s)).fill()
    func stroke(_ x:CGFloat,_ y:CGFloat,_ u:CGFloat,_ v:CGFloat,_ color:NSColor){
        let p = NSBezierPath()
        p.move(to:NSPoint(x:x*s,y:y*s))
        p.line(to:NSPoint(x:u*s,y:v*s))
        p.lineWidth = 0.112*s
        p.lineCapStyle = .round
        color.setStroke()
        p.stroke()
    }
    stroke(0.25,0.78,0.75,0.22,.white)
    stroke(0.25,0.22,0.42,0.41,.white)
    stroke(0.58,0.59,0.75,0.78,NSColor(calibratedRed:0.23,green:0.86,blue:0.68,alpha:1))
    NSGraphicsContext.restoreGraphicsState()
    let url = URL(fileURLWithPath:CommandLine.arguments[1]).appendingPathComponent("AppIcon60x60@\(factor)x.png")
    try bitmap.representation(using:.png,properties:[:])!.write(to:url)
}
