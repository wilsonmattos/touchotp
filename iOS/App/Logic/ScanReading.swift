import CoreImage
import Foundation
import ImageIO

// Decides what the camera, a photo and the clipboard have to say. Every QR code
// goes through QRCodec.validatedLink, so all three follow the same rules.
struct ScanReading: Equatable {
    enum Hint: String {
        case point = "Point at one setup QR code"
        case several = "Several QR codes are in view. Point at one setup QR code"
        case other = "That is not a setup QR code. Point at one setup QR code"
        case pointCard = "Point at the code on their screen"
        case otherCard = "That is not a TouchOTP person code. Point at the code on their screen"
    }
    // People (Sharing.swift): the camera looks for a person's card instead of a setup code.
    var cards = false
    var rest: Hint { cards ? .pointCard : .point }
    // Beside another app iPadOS gives nobody the camera.
    static var crowded: (title: String,text: String) { ("The camera needs the whole screen",
        "\(Device.system) turns it off beside another app. Make TouchOTP fill the screen, or use one of the buttons below.") }
    // Long enough to notice a second code at the edge of the picture.
    static let steady: TimeInterval = 0.25
    static let memory: TimeInterval = 2
    private(set) var hint = Hint.point
    private var link: String?
    init(cards: Bool = false) { self.cards = cards; hint = cards ? .pointCard : .point }
    private var first = Date.distantPast, last = Date.distantPast

    // All codes in one camera picture. Gives the link once the same code has been
    // the only one for a moment. A shaking hand may lose it in between.
    mutating func see(_ codes: [String?],at now: Date) -> String? {
        guard !codes.isEmpty else { quiet(now); return nil }
        let forgotten = now.timeIntervalSince(last) > Self.memory
        last = now
        guard let found = cards ? Card.found(codes)?.text : try? QRCodec.validatedLink(codes) else {
            link = nil
            hint = codes.count > 1 ? .several : cards ? .otherCard : .other
            return nil
        }
        hint = rest
        guard found == link, !forgotten else {
            link = found
            first = now
            return nil
        }
        return now.timeIntervalSince(first) >= Self.steady ? found : nil
    }
    // Nothing in view: the hint goes back by itself.
    mutating func quiet(_ now: Date) {
        if hint != rest, now.timeIntervalSince(last) > Self.memory { hint = rest }
    }

    // Finds the one setup code in a photo. Takes a moment, so never on the main thread.
    static func photo(_ data: Data) throws -> String {
        let bad = Problem("TouchOTP cannot read this picture. Try another one, or use the setup key.")
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Double, let height = facts[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0 else { throw bad }
        guard width*height <= 250_000_000 else { throw Problem("This picture is too large. Crop it around the QR code.") }
        // The camera of a Pro iPhone makes larger pictures than QRCodec takes.
        let scale = min(1,9_500/max(width,height),(36_000_000/(width*height)).squareRoot())
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                                       kCGImageSourceThumbnailMaxPixelSize:Int(max(width,height)*scale)]
        guard let drawn = scale < 1 ? CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
                                    : CGImageSourceCreateImageAtIndex(source,0,nil) else { throw bad }
        // A black code without a background is invisible until it lies on white.
        let image = CIImage(cgImage:drawn)
        return try QRCodec.detect(image.composited(over:CIImage(color:CIColor(red:1,green:1,blue:1)).cropped(to:image.extent)))
    }

    // Copied text: a setup link, or the key alone.
    static func text(_ copied: String) throws -> AccountDraft {
        let text = tidy(copied).trimmed
        if text.lowercased().hasPrefix("otpauth:") { return try AccountDraft(link:text) }
        guard isKey(text) else { throw Problem(whatToCopy) }
        return AccountDraft(key:text)
    }
    static let whatToCopy = "There is no setup information in what you copied. On the website, copy the setup key, the setup link or a picture of the QR code. Then tap Paste."

    // An ordinary sentence can be valid Base32 by accident. Keys come as one
    // piece or in groups of one length, where only the last may be shorter.
    private static func isKey(_ text: String) -> Bool {
        guard (try? Token.enroll(text,algorithm:.SHA1,digits:6,period:30)) != nil else { return false }
        let groups = text.split { $0 == "-" || $0.isWhitespace }.map(\.count)
        guard let size = groups.first, let end = groups.last else { return false }
        return groups.dropLast().allSatisfy { $0 == size } && end <= size
    }
    // Websites put unusual spaces and invisible characters between the groups.
    static func tidy(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for c in text.unicodeScalars where c.properties.generalCategory != .format { result.append(c.properties.isWhitespace ? " " : c) }
        return String(result)
    }
}
