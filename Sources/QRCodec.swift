import Foundation
#if canImport(Vision)
import CoreImage
import Vision
#endif

// Only for in-memory provisioning. Never pass the result to a URL handler,
// logger, general pasteboard, external QR service, or temporary file.
enum QRCodec {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)
    static func base32(_ bytes: Data) -> String {
        var pending = 0, bits = 0
        var result: [UInt8] = []
        for b in bytes {
            pending = (pending << 8) | Int(b)
            bits += 8
            while bits >= 5 {
                bits -= 5
                result.append(alphabet[pending >> bits])
                pending &= (1 << bits) - 1
            }
        }
        if bits > 0 { result.append(alphabet[pending << (5-bits)]) }
        return String(decoding:result,as:UTF8.self)
    }

    private static func label(_ value: String) throws -> String {
        // A colon is reserved between issuer and login even when percent-encoded.
        let allowed = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let normalized = value.trimmed.replacingOccurrences(of:":",with:"-")
        guard let escaped = normalized.addingPercentEncoding(withAllowedCharacters:allowed) else {
            throw Problem("Could not encode the account name.")
        }
        return escaped
    }

    static func provisioningURI(_ record: Account) throws -> String {
        try record.validateStored()
        let issuer = try label(record.site)
        let user = try label(record.username.trimmed.isEmpty ? "Account" : record.username)
        let t = record.token
        let text = "otpauth://totp/\(issuer):\(user)?secret=\(base32(t.key))&issuer=\(issuer)" +
                   "&algorithm=\(t.algorithm.rawValue)&digits=\(t.digits)&period=\(t.period)"
        guard text.utf8.count <= 1800 else { throw Problem("Shorten the site name or username to fit the QR code.") }
        guard try Token.enroll(text,algorithm:.SHA1,digits:6,period:30).0 == t else {
            throw Problem("Could not verify the setup information.")
        }
        return text
    }

    static func validatedLink(_ hits: [String?]) throws -> String {
        guard hits.count == 1, let link = hits[0], link.lowercased().hasPrefix("otpauth://totp/") else {
            throw Problem("Select exactly one authenticator setup QR, including its white border. Sign-in, passkey and regular website QRs cannot be used.")
        }
        let (_,name,user) = try Token.enroll(link,algorithm:.SHA1,digits:6,period:30)
        guard name.safeLabel, user.safeLabel else { throw Problem("Invalid QR label. Use the provider’s manual setup key.") }
        return link
    }

    #if canImport(Vision)
    static func detect(_ image: CIImage) throws -> String { try validatedLink(payloads(image)) }
    // What every QR code in the picture says, such as a person's card (Sharing.swift, Card.found).
    static func payloads(_ image: CIImage) throws -> [String?] {
        guard !image.extent.isEmpty, image.extent.width <= 10000, image.extent.height <= 10000,
              image.extent.width * image.extent.height <= 40_000_000 else {
            throw Problem("Choose a smaller area around the QR code.")
        }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        do { try VNImageRequestHandler(ciImage:image,options:[:]).perform([request]) }
        catch { throw Problem("Could not read the image. Try the manual setup key.") }
        return (request.results ?? []).map { $0.payloadStringValue }
    }

    static func render(_ record: Account) throws -> CGImage { try image(provisioningURI(record),failure:"Could not generate a setup QR.") }
    // Any text, such as a person's card (Sharing.swift). Black on white with a quiet border, so every camera reads it.
    static func image(_ text: String,failure words: String = "Could not draw the QR code.") throws -> CGImage {
        let failure = Problem(words)
        guard let generator = CIFilter(name:"CIQRCodeGenerator") else { throw failure }
        generator.setValue(Data(text.utf8),forKey:"inputMessage")
        generator.setValue("M",forKey:"inputCorrectionLevel")
        guard let qr = generator.outputImage else { throw failure }
        let bounds = qr.extent.insetBy(dx:-4,dy:-4)
        let white = CIImage(color:CIColor(red:1,green:1,blue:1)).cropped(to:bounds)
        let full = qr.composited(over:white).cropped(to:bounds)
        let scale = CGAffineTransform(scaleX:8,y:8)
        let image = full.transformed(by:scale)
        let context = CIContext(options:[.cacheIntermediates:false])
        guard let output = context.createCGImage(image,from:image.extent) else { throw failure }
        return output
    }
    #endif
}
