import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Account icons are small PNGs kept inside the encrypted vault, so neither the
// pictures nor the list of sites they reveal is ever on disk in the clear.
enum IconImage {
    static let pixels = 128
    // Decode anything ImageIO reads and redraw it small. Only the redrawn copy is kept.
    static func normalized(_ data: Data) -> Data? {
        if data.count <= 300_000, String(decoding:data.prefix(2000),as:UTF8.self).lowercased().contains("<svg") {
            var area = NSRect(x:0,y:0,width:pixels,height:pixels)
            guard let image = NSImage(data:data), image.size.width > 0, image.size.height > 0 else { return nil }
            let scale = CGFloat(pixels)/max(image.size.width,image.size.height)
            image.size = NSSize(width:image.size.width*scale,height:image.size.height*scale)
            area.size = image.size
            return image.cgImage(forProposedRect:&area,context:nil,hints:nil).flatMap(draw)
        }
        guard data.count <= 20_000_000, let source = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
        var best: (index: Int,width: Int)?
        for i in 0..<min(CGImageSourceGetCount(source),32) {
            guard let info = CGImageSourceCopyPropertiesAtIndex(source,i,nil) as? [CFString:Any],
                  let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
                  (16...8192).contains(w), (16...8192).contains(h) else { continue }
            if w > best?.width ?? 0 { best = (i,w) }
        }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:pixels]
        guard let best = best, let small = CGImageSourceCreateThumbnailAtIndex(source,best.index,options as CFDictionary) else { return nil }
        return draw(small)
    }
    private static func draw(_ image: CGImage) -> Data? {
        guard let ctx = CGContext(data:nil,width:pixels,height:pixels,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        let side = CGFloat(pixels), scale = min(side/CGFloat(image.width),side/CGFloat(image.height))
        let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
        ctx.draw(image,in:CGRect(x:(side-w)/2,y:(side-h)/2,width:w,height:h))
        guard let result = ctx.makeImage() else { return nil }
        let png = NSBitmapImageRep(cgImage:result).representation(using:.png,properties:[:])
        return png.flatMap { $0.count <= Account.iconLimit ? $0 : nil }
    }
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

// On by default, with a switch in Settings. Asks the account's own website,
// never an icon service that would learn which sites have codes here.
enum SiteIcon {
    private static let key = "websiteIcons"
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey:key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue,forKey:key) }
    }
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 5
        c.timeoutIntervalForResource = 8
        c.httpAdditionalHeaders = ["User-Agent":"Mozilla/5.0"]
        return URLSession(configuration:c)
    }()
    private static func load(_ url: URL,limit: Int,type: String) async -> (Data,URL)? {
        guard url.scheme == "https", let (bytes,response) = try? await session.bytes(from:url),
              let http = response as? HTTPURLResponse, http.statusCode == 200, http.url?.scheme == "https",
              http.mimeType?.lowercased().hasPrefix(type) ?? false, http.expectedContentLength <= Int64(limit) else { return nil }
        var data = Data()
        do { for try await byte in bytes { data.append(byte); if data.count > limit { return nil } } } catch { return nil }
        return (data,http.url ?? url)
    }
    // The full host first, then up one name at a time to the main domain:
    // a.login.example.com, login.example.com, example.com.
    static func candidates(_ host: String) -> [String] {
        let parts = host.split(separator:".").map(String.init)
        guard parts.count > 2, Int(parts.last!) == nil, !host.contains(":") else { return [host] }
        // example.co.uk is a main domain; co.uk belongs to everyone.
        let shared = parts.last!.count == 2 && ["co","com","org","net","gov","ac","edu","or","ne","go"].contains(parts[parts.count-2])
        return (0...(parts.count-(shared ? 3 : 2))).map { parts[$0...].joined(separator:".") }
    }
    // Icon links in the page head, largest first.
    static func links(_ html: String,base: URL) -> [URL] {
        func attribute(_ name: String,_ tag: String) -> String? {
            guard let r = tag.range(of:"\\b\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)",options:[.regularExpression,.caseInsensitive]),
                  let eq = tag[r].firstIndex(of:"=") else { return nil }
            return tag[tag.index(after:eq)..<r.upperBound].trimmingCharacters(in:CharacterSet(charactersIn:"\"' \n\t"))
        }
        var found: [(Int,URL)] = [], from = html.startIndex
        while let r = html.range(of:"<link\\b[^>]*>",options:[.regularExpression,.caseInsensitive],range:from..<html.endIndex), found.count < 20 {
            from = r.upperBound
            let tag = String(html[r])
            let rel = attribute("rel",tag)?.lowercased().split(separator:" ") ?? []
            guard rel.contains("icon") || rel.contains("apple-touch-icon"), let href = attribute("href",tag)?.replacingOccurrences(of:"&amp;",with:"&"),
                  let url = URL(string:href,relativeTo:base)?.absoluteURL, url.scheme == "https" else { continue }
            // Drawings last: a bitmap made for the purpose is the safer choice.
            let drawing = href.lowercased().contains(".svg") || attribute("type",tag)?.lowercased().contains("svg") == true
            let size = drawing ? 1 : attribute("sizes",tag).flatMap { Int($0.lowercased().prefix { $0.isNumber }) } ?? (rel.contains("icon") ? 16 : 180)
            found.append((size,url))
        }
        return found.sorted { $0.0 > $1.0 }.map(\.1)
    }
    static func fetch(_ host: String) async -> Data? {
        for site in candidates(host) {
            guard let root = URL(string:"https://\(site)/") else { continue }
            var tries: [URL] = []
            if let (page,base) = await load(root,limit:2_000_000,type:"text/html") { tries = Array(links(String(decoding:page,as:UTF8.self),base:base).prefix(3)) }
            for name in ["apple-touch-icon.png","favicon.ico"] { tries.append(root.appendingPathComponent(name)) }
            for url in tries {
                if let (data,_) = await load(url,limit:1_000_000,type:"image/"), let icon = IconImage.normalized(data) { return icon }
            }
        }
        return nil
    }
    // Start while Touch ID is on screen, then wait briefly. Saving never depends on it.
    final class Pending: @unchecked Sendable {
        private let done = DispatchSemaphore(value:0)
        private var icon: Data?
        init(_ host: String) { Task.detached { self.icon = await SiteIcon.fetch(host); self.done.signal() } }
        func wait() -> Data? { done.wait(timeout:.now()+6) == .success ? icon : nil }
    }
    static func begin(for entry: Account) -> Pending? {
        guard enabled, entry.icon == nil, let host = entry.host else { return nil }
        return Pending(host)
    }
}

// The saved icon, or a colored letter. Colors avoid red, which some people
// cannot read on a dark background.
@MainActor struct AccountIcon: View {
    let site: String, icon: Data?, size: CGFloat
    init(_ account: Account,size: CGFloat) { site = account.site; icon = account.icon; self.size = size }
    private static let colors: [UInt32] = [0x1F8A7D,0x2F6FB7,0x5B5BC2,0x7F4FB0,0x9A5A1E,0x4F7A2C,0x4D6475,0x1C7C9C]
    private var color: Color {
        let hash = site.folded.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let c = Self.colors[Int(hash % UInt32(Self.colors.count))]
        return Color(red:Double(c >> 16 & 255)/255,green:Double(c >> 8 & 255)/255,blue:Double(c & 255)/255)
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
                    Text(String(site.trimmed.prefix(1)).uppercased()).font(.system(size:size*0.5,weight:.medium,design:.rounded)).foregroundColor(.white)
                }
            }
        }.frame(width:size,height:size).clipShape(RoundedRectangle(cornerRadius:size*0.22,style:.continuous)).accessibilityHidden(true)
    }
}
