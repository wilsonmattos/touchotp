import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension IconImage {
    // A copied picture, a copied picture file, or any copied file or app (its icon).
    static func pasted(_ board: NSPasteboard) -> Data? {
        if let file = (board.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL])?.first {
            if let type = try? file.resourceValues(forKeys:[.contentTypeKey]).contentType, type.conforms(to:.image),
               let data = try? readLimited(file), let icon = normalized(data) { return icon }
            var area = NSRect(x:0,y:0,width:pixels,height:pixels)
            return NSWorkspace.shared.icon(forFile:file.path).cgImage(forProposedRect:&area,context:nil,hints:nil).flatMap(draw)
        }
        for type in [NSPasteboard.PasteboardType("com.apple.icns"),.png,.tiff] {
            if let data = board.data(forType:type), let icon = normalized(data) { return icon }
        }
        return nil
    }
}

// The saved icon, or a colored letter. Colors avoid red, which some people
// cannot read on a dark background.
@MainActor struct AccountIcon: View {
    let site: String, icon: Data?, size: CGFloat
    init(_ account: Account,size: CGFloat) { site = account.site; icon = account.icon; self.size = size }
    private var color: Color {
        let c = LetterIcon.color(site)
        return Color(red:c.red,green:c.green,blue:c.blue)
    }
    var body: some View {
        Group {
            if let data = icon, let image = NSImage(data:data) {
                // White behind it, so a dark logo still shows in dark mode.
                ZStack {
                    Color.white
                    Image(nsImage:image).resizable().interpolation(.high).scaledToFit().padding(size*0.08)
                }
            } else {
                ZStack {
                    color
                    Text(LetterIcon.letter(site)).font(.system(size:size*0.5,weight:.medium,design:.rounded)).foregroundColor(.white)
                }
            }
        }.frame(width:size,height:size).clipShape(RoundedRectangle(cornerRadius:size*0.22,style:.continuous)).accessibilityHidden(true)
    }
}
