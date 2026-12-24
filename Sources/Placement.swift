import Foundation

// Where windows open, as plain geometry: no window and no real screen, so every shape of display can be tested.
// Points are AppKit's: y grows upward, and (0,0) is the lower left corner of the main display.

// One display, and the part of it that the menu bar and the Dock leave free.
struct ScreenArea: Equatable { let frame: CGRect, visible: CGRect }

enum Placement {
    // The display that holds a point, or the nearest one when none does (a display was unplugged). A point on the line
    // between two displays belongs to the one below it: that is where the mouse is when it touches the very top of a screen.
    static func area(at point: CGPoint,of areas: [ScreenArea]) -> ScreenArea? {
        func away(_ f: CGRect) -> CGFloat {
            hypot(max(f.minX-point.x,point.x-f.maxX,0),max(f.minY-point.y,point.y-f.maxY,0))
        }
        return areas.first { $0.frame.minX <= point.x && point.x < $0.frame.maxX && $0.frame.minY < point.y && point.y <= $0.frame.maxY }
            ?? areas.min { away($0.frame) < away($1.frame) }
    }
    // Centered left to right, with the top edge right under the menu bar. `top` is the middle of another window's top
    // edge, to open in its place instead. All of the window is inside `visible`: one that is too large becomes smaller.
    static func frame(_ size: CGSize,in visible: CGRect,top: CGPoint? = nil) -> CGRect {
        let width = min(size.width,visible.width), height = min(size.height,visible.height)
        let at = top ?? CGPoint(x:visible.midX,y:visible.maxY)
        let x = min(max((at.x-width/2).rounded(),visible.minX),visible.maxX-width)
        let y = min(max((at.y-height).rounded(),visible.minY),visible.maxY-height)
        return CGRect(x:x,y:y,width:width,height:height)
    }
    // Whether no part of it is off the displays: it lies on one of them, or across several. Displays never overlap.
    static func covers(_ areas: [ScreenArea],_ window: CGRect) -> Bool {
        let seen = areas.reduce(0) { sum,area in let part = area.visible.intersection(window); return sum+(part.isNull ? 0 : part.width*part.height) }
        return seen >= window.width*window.height-1
    }
    // The displays changed under an open window. It stays where the person has it, unless a part of it is off the screen
    // now, or it was made smaller for a short screen and has room again (`full` is its own size). `home` is where it
    // was before a display made it smaller: it goes back there as soon as there is room.
    static func kept(_ now: CGRect,full: CGSize,home: CGRect? = nil,in areas: [ScreenArea]) -> CGRect {
        let whole = now.width >= full.width && now.height >= full.height
        if !whole, let home = home, covers(areas,home) { return home }
        if whole && covers(areas,now) { return now }
        let top = CGPoint(x:now.midX,y:now.maxY)
        guard let area = area(at:top,of:areas) else { return now }
        return frame(CGSize(width:max(now.width,full.width),height:max(now.height,full.height)),in:area.visible,top:top)
    }
    // The size to remember once the person let go of an edge or a corner, or nil when it was no such drag. `full` is the size
    // remembered so far, `least` the smallest one. Only a side that changed counts, so what a short screen or Zoom made of
    // the other one is not remembered.
    static func chosen(from start: CGRect,to end: CGRect,full: CGSize,least: CGSize) -> CGSize? {
        // An edge that is dragged leaves the opposite one where it was, or the middle with Option held down.
        func side(_ a: (CGFloat,CGFloat),_ b: (CGFloat,CGFloat),_ full: CGFloat) -> CGFloat? {
            let same = { (x: CGFloat,y: CGFloat) in abs(x-y) <= 1 }
            if same(a.1-a.0,b.1-b.0) { return full }
            return same(a.0,b.0) || same(a.1,b.1) || same((a.0+a.1)/2,(b.0+b.1)/2) ? b.1-b.0 : nil
        }
        guard let width = side((start.minX,start.maxX),(end.minX,end.maxX),full.width),
              let height = side((start.minY,start.maxY),(end.minY,end.maxY),full.height) else { return nil }
        let size = CGSize(width:max(width,least.width),height:max(height,least.height))
        return size == full ? nil : size
    }
}

// The size the person gave a window, kept in the app's preferences as two numbers. Never its place: see Placement.frame.
enum WindowSize: String {
    case vault          // the vault, an account and the Trash, which take each other's place
    case picker         // the list that otp and the menu open to choose one account
    static var store = UserDefaults.standard        // a var only for the tests
    private var key: String { "windowSize."+rawValue }
    // nil without a size, or with one that no window of this kind can have: the built-in size is used then.
    func kept(least: CGSize) -> CGSize? {
        guard let two = Self.store.object(forKey:key) as? [Double], two.count == 2, two.allSatisfy({ $0.isFinite && $0 > 0 }),
              two[0] >= least.width, two[1] >= least.height else { return nil }
        return CGSize(width:two[0],height:two[1])
    }
    func keep(_ size: CGSize) { Self.store.set([Double(size.width),Double(size.height)],forKey:key) }
}
