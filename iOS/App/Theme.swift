import SwiftUI
import UIKit

enum Theme {
    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red:CGFloat(hex >> 16 & 255)/255,green:CGFloat(hex >> 8 & 255)/255,blue:CGFloat(hex & 255)/255,alpha:1)
    }
    // For text, symbols and the countdown: readable on either background.
    static let tint = Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ? rgb(0x3CC2AE) : rgb(0x0F6F63) })
    // In a question on the iPad one button is filled, the one that Return presses. Given to the
    // views, the tint colors its words too, and nobody can read them. Given to the window, it does
    // not. White words need 3 to 1 on it, and it is also text on a dark card: 3.1 and 4.6.
    static let window = UIColor { $0.userInterfaceStyle == .dark ? rgb(0x20A593) : rgb(0x0F6F63) }
    static var ofViews: Color? { Device.isPad ? nil : tint }
    // Behind white text, in light and dark.
    static let fill = Color(uiColor:rgb(0x0F766A))

    // Settings and its pages: a light gray ground with white groups, as in TouchSafe. Never red.
    private static func pair(_ light: UInt32,_ dark: UInt32) -> Color { Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) }) }
    // In the dark a cover over Settings is a step lighter, or nobody would see where it begins.
    private static func ground(_ light: UInt32,_ dark: UInt32,_ above: UInt32) -> Color {
        Color(uiColor:UIColor { $0.userInterfaceStyle == .dark ? rgb($0.userInterfaceLevel == .elevated ? above : dark) : rgb(light) })
    }
    static let paper = ground(0xF2F2F7,0x000000,0x1C1C1E)
    static let raised = ground(0xFFFFFF,0x1C1C1E,0x2C2C2E)     // the groups on the ground
    static let panel = pair(0xFFFFFF,0x242427)                  // a question over the page
    static let ink = pair(0x0B0D0E,0xFFFFFF)
    static let soft = pair(0x565B62,0xB6BAC0)                   // words under a title. Over 5 to 1 on the ground
    static let faint = pair(0xA9AEB6,0x6C7077)                  // arrows that only decorate
    static let hairline = ground(0xDCDCE1,0x38383B,0x48484B)
    static let quiet = pair(0xDCECE9,0x16332F)                  // behind tinted words, and a touched row
}

enum Metrics {
    static let row: CGFloat = 76        // smallest height of an account row
    static let button: CGFloat = 56     // smallest height of a big button
    static let target: CGFloat = 52     // smallest side of anything that can be tapped
    static let gap: CGFloat = 16
    static let corner: CGFloat = 14
    static let slab: CGFloat = 24       // the groups of Settings and its pages
}
