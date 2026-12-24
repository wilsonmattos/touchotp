import AppKit
import SwiftUI

// Share, from an account's page in the vault: choose a person, then the Mac's share menu gets the sealed file. In the
// look of Settings, over the vault, inside the same visit. The file here is erased when sending ends, after 5 minutes,
// and at the lock, whichever comes first (ISA F22). It is named "TouchOTP Share", never after the site.

@MainActor final class ShareModel: ObservableObject {
    // How long the sealed file stays on this Mac, which is not how long the share opens (ShareRules.life). Tests shorten it.
    static var life = TimeInterval(ShareRules.copyKept)
    let account: Account
    @Published private(set) var outgoing: URL?          // the sealed share, while the share menu may have it
    @Published private(set) var to: String?             // the person it was sealed for
    @Published private(set) var until: Date?
    @Published private(set) var problem: String?
    @Published private(set) var sent: String?           // "Shared with …" or "Saved a file for …", once a way to send reported it
    private(set) var session: Session
    private var timer: Timer?
    init(_ account: Account,in session: Session) { (self.account,self.session) = (account,session) }
    var people: [Person] { session.sharing.list }

    // Sealed for every device of that person, then handed to the share menu.
    func pick(_ person: Person) {
        end()
        problem = nil
        do {
            let (file,next) = try session.shared { body,now,me in try Sharing.seal(account.id,for:person.id,in:body,me:me,now:now) }
            session = next
            let url = try Outbox.keep(file,named:ShareRules.shareFileName), note = MacPeopleWords.saveShareNote(person.name)
            (outgoing,to,until) = (url,person.name,Date().addingTimeInterval(Self.life))
            let clock = Timer(timeInterval:Self.life,repeats:false) { [weak self] _ in MainActor.assumeIsolated { self?.expire() } }
            RunLoop.main.add(clock,forMode:.common)
            timer = clock
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.outgoing == url else { return }
                // Picked with a click in this page, which runs as the window in front (runWindow).
                SendOut.show(url,note,MenuAnchor.view(in:NSApp.modalWindow)) { [weak self] in self?.reported(url,$0) }
            }
        } catch { problem = error.localizedDescription }
    }
    // What the share menu said. Sent or saved: the page closes. Closed or canceled: the file goes, and the person can be
    // chosen again. A save that failed says why.
    func reported(_ url: URL,_ how: SendEnd) {
        guard outgoing == url, let name = to else { return }
        end()
        switch how {
        case .sent: sent = "Shared with \(name)"; NSApp.stopModal()
        case .saved: sent = "Saved a file for \(name)"; NSApp.stopModal()
        case .closed: break
        case .failed(let why): problem = why
        }
    }
    // The 5 minutes are over: the file goes, and so does the page.
    private func expire() { end(); NSApp.stopModal() }
    func end() {
        timer?.invalidate()
        timer = nil
        let file = outgoing
        (outgoing,to,until) = (nil,nil,nil)
        if let file = file { Outbox.erase(file) }
    }
    func cancel() { end(); NSApp.stopModal() }
    func key(_ event: NSEvent) -> NSEvent? {
        guard event.keyCode == 53 else { return event }
        cancel()
        return nil
    }
}

// Runs the page over the vault. Whatever closes it (Cancel, sent, the 5 minutes, another visit ending at the lock),
// the sealed file is erased before this returns.
// `given`: a model made beforehand, for the tests that drive the page.
@MainActor func shareAccount(_ account: Account,in session: Session,model given: ShareModel? = nil) -> (session: Session,sent: String?) {
    let model = given ?? ShareModel(account,in:session)
    FileSave.failedLate = { tellLater("The file was not saved",$0) }
    runWindow(ShareView(model:model),SettingsWindow.size,title:"Share via TouchOTP",lifetime:.infinity,secret:false,resizable:false) { model.key($0) }
    model.end()
    return (model.session,model.sent)
}

@MainActor struct ShareView: View {
    @ObservedObject var model: ShareModel
    var body: some View {
        ZStack {
            Paper.ground
            VStack(spacing:0) {
                Color.clear.frame(height:30)        // the window buttons sit here
                page
            }
        }
        .frame(width:SettingsWindow.size.width).frame(maxHeight:SettingsWindow.size.height)
        .tint(accent)
    }
    private var page: some View {
        SettingsPage(title:model.outgoing == nil ? "Share \(model.account.site)" : "Send \(model.account.site)",
                     text:model.to.map(MacPeopleWords.shareNote) ?? MacPeopleWords.pickNote) {
            if let until = model.until {
                TimelineView(.periodic(from:.now,by:1)) { clock in
                    let left = max(0,Int(until.timeIntervalSince(clock.date).rounded(.up)))
                    Label("Erased here in \(left/60):\(String(format:"%02d",left%60))",systemImage:"timer")
                        .font(.system(size:17).monospacedDigit()).foregroundColor(Paper.ink)
                }
            } else if model.people.isEmpty {
                Text(MacPeopleWords.nobody).font(.system(size:17)).foregroundColor(Paper.ink).fixedSize(horizontal:false,vertical:true)
            } else {
                VStack(spacing:0) {
                    ForEach(model.people) { person in
                        if person.id != model.people.first?.id { Hairline().padding(.leading,58) }
                        PageRow(symbol:"person",title:person.name) { model.pick(person) }
                    }
                }.slab()
            }
            if let problem = model.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("Cancel") { model.cancel() }
        }
    }
}
