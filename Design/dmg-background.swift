// Background for the disk image window: 600 x 400 points at 1x and 2x.
import AppKit
let w = 600.0, h = 400.0
func page(_ k: Double) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(w*k),pixelsHigh:Int(h*k),bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    r.size = NSSize(width:w,height:h)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:r)
    NSGradient(starting:NSColor(srgbRed:0.97,green:0.99,blue:0.985,alpha:1),ending:NSColor(srgbRed:0.86,green:0.94,blue:0.925,alpha:1))!.draw(in:NSRect(x:0,y:0,width:w,height:h),angle:-90)
    let arrow = NSBezierPath()
    arrow.move(to:NSPoint(x:258,y:210)); arrow.line(to:NSPoint(x:340,y:210))
    arrow.move(to:NSPoint(x:318,y:232)); arrow.line(to:NSPoint(x:340,y:210)); arrow.line(to:NSPoint(x:318,y:188))
    arrow.lineWidth = 7; arrow.lineCapStyle = .round; arrow.lineJoinStyle = .round
    NSColor(srgbRed:0.05,green:0.42,blue:0.38,alpha:1).setStroke(); arrow.stroke()
    let text = "Drag TouchOTP onto Applications" as NSString
    let style: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:19,weight:.semibold),.foregroundColor:NSColor(srgbRed:0.07,green:0.2,blue:0.18,alpha:1)]
    text.draw(at:NSPoint(x:(w-text.size(withAttributes:style).width)/2,y:340),withAttributes:style)
    NSGraphicsContext.restoreGraphicsState()
    return r
}
try NSBitmapImageRep.representationOfImageReps(in:[page(1),page(2)],using:.tiff,properties:[:])!.write(to:URL(fileURLWithPath:CommandLine.arguments[1]))
