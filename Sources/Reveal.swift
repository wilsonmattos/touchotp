import AppKit

// A drawing surface, not a selectable or draggable image control.
@MainActor private final class PrivateSquare: NSView {
    var bitmap: CGImage?
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        guard let bitmap = bitmap, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .none
        let modules = CGFloat(bitmap.width)/8
        let side = modules * floor(min(bounds.width,bounds.height)/modules)
        ctx.draw(bitmap,in:CGRect(x:floor((bounds.width-side)/2),y:floor((bounds.height-side)/2),width:side,height:side))
    }
}

@MainActor private final class RevealPanel: NSPanel {
    private let square = PrivateSquare(frame:NSRect(x:48,y:96,width:344,height:344))
    private let remaining = NSTextField(labelWithString:"")
    private var until = ContinuousClock.now
    private var active = false
    private var record: Account?
    private var failure: Error?
    private let focus = FocusWatch()

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close(nil) }
    override func resignKey() {
        super.resignKey()
        hideNow()
    }
    // Also ends the wait if the user cancels before the QR was ever drawn.
    @objc private func close(_ sender: Any?) {
        if active { hideNow() } else if NSApp.modalWindow === self { NSApp.stopModal() }
    }
    private func hideNow() {
        guard active else { return }
        active = false
        square.bitmap = nil
        square.display()
        orderOut(nil)
        if NSApp.modalWindow === self { NSApp.stopModal() }
    }
    @objc private func obscured(_ event: Notification) { hideNow() }
    // Draw the secret only once this panel is really frontmost. Activation is
    // asynchronous and can arrive a moment after the Touch ID sheet closes.
    private func revealWhenReady() {
        if isKeyWindow && NSApp.isActive {
            do {
                guard let record = record else { return }
                square.bitmap = try QRCodec.render(record)
                active = true
                until = .now.advanced(by:.seconds(30))
                square.needsDisplay = true
                remaining.stringValue = "Hides in 30s"
                return
            } catch { failure = error }
        } else if focus.lost() || focus.gaveUp {
            failure = Problem("Bring TouchOTP to the foreground and try again.")
        } else {
            if NSApp.isActive { makeKeyAndOrderFront(nil) }
            return
        }
        NSApp.stopModal()
    }
    @objc private func updateClock(_ timer: Timer) {
        if !active { revealWhenReady(); return }
        let now = ContinuousClock.now
        if now >= until || !NSApp.isActive || !isKeyWindow { hideNow(); return }
        let seconds = min(30,Int(now.duration(to:until).components.seconds)+1)
        remaining.stringValue = "Hides in \(seconds)s"
    }

    func present(_ record: Account) throws {
        title = screenTitle("Setup QR")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isReleasedWhenClosed = false
        isRestorable = false
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.moveToActiveSpace,.fullScreenAuxiliary,.transient]
        // Legacy best effort only. macOS does not guarantee capture exclusion.
        sharingType = .none
        let content = NSView(frame:NSRect(x:0,y:0,width:440,height:552))
        func line(_ value: String,_ y: CGFloat,_ font: NSFont) {
            let label = NSTextField(labelWithString:value)
            label.font = font
            label.alignment = .center
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x:18,y:y,width:404,height:24)
            content.addSubview(label)
        }
        let icon = NSImageView(frame:NSRect(x:14,y:522,width:24,height:24))
        icon.image = NSApp.applicationIconImage
        content.addSubview(icon)
        let heading = NSTextField(labelWithString:title)
        heading.font = titleFont
        heading.frame = NSRect(x:44,y:523,width:380,height:22)
        content.addSubview(heading)
        line(record.site,482,.systemFont(ofSize:18,weight:.semibold))
        line(record.username.isEmpty ? "Authenticator setup" : record.username,454,.systemFont(ofSize:14))
        content.addSubview(square)
        line("Anyone who scans this can generate future codes.",58,.systemFont(ofSize:13,weight:.medium))
        remaining.frame = NSRect(x:30,y:23,width:210,height:22)
        remaining.font = .monospacedDigitSystemFont(ofSize:13,weight:.regular)
        content.addSubview(remaining)
        let close = NSButton(title:"Hide now",target:self,action:#selector(close(_:)))
        close.frame = NSRect(x:298,y:17,width:116,height:32)
        close.keyEquivalent = "\r"
        content.addSubview(close)
        let size = content.frame.size
        WindowPlace.open(self,size,next:true)
        if frame.height < size.height {
            // A screen too short for the panel: it scrolls, from the top.
            let short = NSScrollView(frame:NSRect(origin:.zero,size:frame.size))
            short.hasVerticalScroller = true
            short.drawsBackground = false
            short.automaticallyAdjustsContentInsets = false
            short.documentView = content
            contentView = short
            content.scroll(NSPoint(x:0,y:size.height-frame.height))
        } else { contentView = content }
        // Render only after the panel is actually frontmost.
        NSApp.activate(ignoringOtherApps:true)
        makeKeyAndOrderFront(nil)
        defer {
            active = false
            square.bitmap = nil
            self.record = nil
            WindowPlace.closed(self)
            orderOut(nil)
            contentView = nil
            NotificationCenter.default.removeObserver(self)
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            ScreenLock.stopObserving(self)
        }
        self.record = record
        // Sleep, lock and screen saver come from one list, shared with the vault visit. A change of
        // Space is this panel's own.
        ScreenLock.observe(self,#selector(obscured(_:)))
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(obscured(_:)),
                                                          name:NSWorkspace.activeSpaceDidChangeNotification,object:nil)
        NotificationCenter.default.addObserver(self,selector:#selector(obscured(_:)),
                                               name:NSApplication.willResignActiveNotification,object:nil)
        let timer = Timer(timeInterval:0.15,target:self,selector:#selector(updateClock(_:)),userInfo:nil,repeats:true)
        RunLoop.main.add(timer,forMode:.modalPanel)
        defer { timer.invalidate() }
        _ = NSApp.runModal(for:self)
        if let failure = failure { throw failure }
    }
}

// Returns the vault that the fresh check opened, the newest one, for a window that goes on after this.
@MainActor @discardableResult func revealSetup(_ selection: Account) throws -> Session? {
    let settings = selection.token
    let identity = [selection.site,selection.username].filter{ !$0.isEmpty }.joined(separator:" · ")
    let detail = "\(identity)\n\(settings.algorithm.rawValue) · \(settings.digits) digits · \(settings.period)s\n\n" +
        "This QR contains a reusable secret. Stop screen sharing and recording first. Anyone who captures it can generate future codes until you reset this account’s authenticator."
    guard confirm("Show setup QR for 30 seconds?",detail,"Reveal with Touch ID") else { return nil }
    // No reuse of the vault's authorization. Require a fresh Secure Enclave
    // operation, and refuse an entry that changed during the confirmation.
    let fresh = try Session(reason:"show a setup QR code")
    guard let verified = fresh.accounts.first(where:{ $0 == selection }) else {
        throw Problem("The account changed. Select it again.")
    }
    let panel = RevealPanel(contentRect:NSRect(x:0,y:0,width:440,height:552),
                            styleMask:[.titled,.fullSizeContentView],backing:.buffered,defer:false)
    try panel.present(verified)
    return fresh
}
