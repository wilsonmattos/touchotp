import Foundation
#if os(macOS)
import Darwin
#else
import Glibc
import CSupport
#endif

func terminalPicker(_ entries: [Account], lifetime: Double = 60,
                    copy: (String,Int) throws -> Void) throws -> Bool {
    guard !entries.isEmpty else { throw Problem("No matching accounts. Try a shorter search or run otp list.") }
    guard otp_begin() == 1 else { throw Problem("Open an interactive terminal. Codes cannot be redirected.") }
    defer { otp_end() }
    var selected = 0, showing = false, redraw = true
    var last = "", dimensions = 0
    let end = ProcessInfo.processInfo.systemUptime + lifetime
    while ProcessInfo.processInfo.systemUptime < end {
        let width = Int(otp_width()), rows = Int(otp_rows())
        let page = max(1,min(9,rows - 7))
        let start = (selected / page) * page
        let stop = min(entries.count,start+page)
        let item = entries[selected]
        let now = item.token.current()
        let display = "\(now.code)  ·  \(now.left)s"
        if redraw || dimensions != width * 65536 + rows || (showing && last != display) {
            var lines = ["\u{1b}[1;36mTouchOTP\u{1b}[0m   \(selected+1) / \(entries.count)",""]
            if showing {
                lines.append(String(item.label.prefix(max(1,width-2))))
                lines.append(item.host ?? "")
                lines += ["", "  \u{1b}[1;36m\(display)\u{1b}[0m", "",
                          "Return  Copy and close    b  Back    Esc  Close"]
            } else {
                for i in start..<stop {
                    let entry = entries[i]
                    let mark = i == selected ? "\u{1b}[7m" : ""
                    let text = entry.label + (entry.host.map { "  ·  " + $0 } ?? "")
                    lines.append("\(mark) \(i-start+1)  \(text.prefix(max(1,width-6))) \u{1b}[0m")
                }
                lines += ["","↑ ↓  Move    1–\(stop-start) or Return  View    Esc  Close"]
                if entries.count > page { lines.append("← →  Change page") }
            }
            print("\u{1b}[H\u{1b}[2J"+lines.joined(separator:"\n"),terminator:"")
            fflush(stdout)
            dimensions = width * 65536 + rows
            redraw = false
            last = display
        }
        let key = otp_read(100)
        if key == -1 { continue }
        if key < 0 || key == 113 || key == 4 { return false }
        if key == 27 {
            let next = otp_read(40)
            guard next == 91 || next == 79 else { return false }
            let arrow = otp_read(40)
            if showing { continue }
            switch arrow {
            case 65: selected = max(0,selected-1)
            case 66: selected = min(entries.count-1,selected+1)
            case 67: selected = min(entries.count-1,selected+page)
            case 68: selected = max(0,selected-page)
            default: break
            }
        } else if key == 13 || key == 10 {
            if showing {
                let fresh = item.token.current()
                try copy(fresh.code,fresh.left)
                return true
            }
            showing = true
        } else if showing {
            if key == 98 || key == 127 { showing = false }
        } else if (49...57).contains(key), start + Int(key-49) < stop {
            selected = start + Int(key-49)
            showing = true
        } else if key == 106 { selected = min(entries.count-1,selected+1) }
        else if key == 107 { selected = max(0,selected-1) }
        redraw = true
    }
    return false
}
