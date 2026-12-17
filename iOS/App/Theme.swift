import SwiftUI
import UIKit

enum Theme {
    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red:CGFloat(hex >> 16 & 255)/255,green:CGFloat(hex >> 8 & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
    }
    // For text, symbols and the countdown: readable on either background.
    static let tint = Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ? rgb(0x3CC2AE) : rgb(0x0F6F63) })
    // Behind white text, in light and dark.
    static let fill = Color(uiColor:rgb(0x0F766A))
}

enum Metrics {
    static let row: CGFloat = 76        // smallest height of an account row
    static let button: CGFloat = 56     // smallest height of a big button
    static let target: CGFloat = 52     // smallest side of anything that can be tapped
    static let gap: CGFloat = 16
    static let corner: CGFloat = 14
}
