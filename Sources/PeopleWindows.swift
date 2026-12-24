import AppKit
import SwiftUI

// Settings → People on the Mac, and a card or a share that came as a file (Sharing.swift). The pages open inside the
// Settings window in place of its list, in its look, as on the iPhone (iOS/App/Share/PeopleView.swift). The vault
// Settings holds open covers the visit (SettingsModel.vault); every change after that is saved on it (Session.shared).

enum PeopleStep: Equatable {
    case list
    case name                   // the owner's own name on the card
    case add                    // Show My Code, Scan Their Code, Send My Card
    case showCode, scan, sendCard
    case person(UUID)
    case check                  // the 6 words of a card that came as a file or from this screen
    case received               // a share that opened here, before it is added
}

// From the People row in Settings.
@MainActor func showPeople() {
    guard let settings = SettingsWindow.model else { return }
    settings.act {
        let model = PeopleModel(try settings.vault(for:.people),settings:settings)
        settings.page = .people
        settings.peoplePage = model
    }
}

@MainActor final class PeopleModel: ObservableObject {
    @Published private(set) var book: SharingBook
    @Published private(set) var step = PeopleStep.list
    @Published var typed = "" { didSet { if typed.count > ShareRules.longest { typed = String(typed.prefix(ShareRules.longest)) } } }
    @Published var renaming = false
    @Published private(set) var card: Card?             // the owner's card, for My Code and Send My Card
    @Published private(set) var code: CGImage?          // its QR code
    @Published private(set) var cardWords: [String] = []
    @Published private(set) var cardFile: URL?          // the owner's card as a file, while the share menu has it, 5 minutes at most
    private var sending: URL?                           // the card the share menu has now, until it says it is done
    @Published private(set) var checking: Card?         // a card that waits for the 6 words
    @Published private(set) var checkWords: [String] = []
    @Published private(set) var received: ReceivedShare?
    @Published private(set) var reply: Card?            // the owner's own card, made to answer `checking`
    @Published private(set) var cardSent = false        // the share menu said the last card file was sent
    @Published private(set) var wordsFailed = false     // the words of this card could not be made: none are shown
    @Published private(set) var working = false
    @Published var problem: String?
    @Published var note: String?
    private var then: PeopleStep?                       // where to go once the owner has chosen a name
    private var turn = 0                                // a step that finishes late finds the page moved on
    private(set) var session: Session
    private weak var settings: SettingsModel?
    init(_ session: Session,settings: SettingsModel) {
        self.session = session
        self.settings = settings
        book = session.sharing
    }

    // A change on the open vault. A problem is said on the page.
    private func change<T>(_ work: (VaultBody,Int,ShareDevice) throws -> (T,VaultBody)) -> T? {
        problem = nil
        do {
            let (answer,next) = try session.shared(work)
            session = next
            book = next.sharing
            return answer
        } catch { problem = error.localizedDescription; return nil }
    }
    // The words of a card are slow on purpose (100,000 rounds), so they are found away from the screen.
    // A derivation that fails gives no words at all: never a partial or a guessed list.
    static var derive: @Sendable (Card) throws -> [String] = { try $0.words }      // tests make it fail
    // The words of a reply and the card it answers (ISA F23): from both whole cards, found the same way.
    static var deriveBoth: @Sendable (Data,Card) throws -> [String] = { try CardWords.of(answered:$0,reply:$1) }
    // `answered`: the digest of the owner's own card that `card` answers, or nil for a plain card.
    private static func words(_ card: Card,answered: Data? = nil) async -> Result<[String],Error> {
        let (derive,both) = (derive,deriveBoth)
        return await Task.detached(priority:.userInitiated) { Result { try answered.map { try both($0,card) } ?? derive(card) } }.value
    }

    func go(_ next: PeopleStep) {
        endCardFile()
        reply = nil
        // A scan still running belongs to the page that was left: the next page takes clicks at once.
        (problem,note,renaming,cardSent,wordsFailed,working) = (nil,nil,false,false,false,false)
        turn += 1
        // Without the owner's name there is no card: that comes first.
        if [.add,.showCode,.sendCard,.scan].contains(next), book.me == nil { (step,then,typed) = (.name,next,""); return }
        step = next
        switch next {
        case .name: typed = book.me?.name ?? ""
        case .showCode, .sendCard: makeCard(file:next == .sendCard)
        default: break
        }
    }
    // Escape: one step back, as the buttons go. false: the page itself closes.
    func back() -> Bool {
        switch step {
        case .list, .check, .received: return false
        case .person where renaming: renaming = false; problem = nil
        case .scan: go(.add)
        case .name, .add, .showCode, .sendCard, .person: go(.list)
        }
        return true
    }
    // The page goes: the card file with it, and what a share showed. keepingSend: another app came to the front; a card
    // the share menu is still sending stays for it (Outbox.keepUntilSent) and goes when the sending is over.
    func leave(keepingSend: Bool = false) {
        if keepingSend, let file = cardFile, file == sending {
            Outbox.keepUntilSent(file)
            cardFile = nil
            SendOut.closeMenu(for:file)         // nothing was chosen yet: it goes with the page, and the file with it
        } else { endCardFile() }
        turn += 1
        (received,checking,checkWords,reply) = (nil,nil,[],nil)
    }

    // Your Name
    func saveName() {
        let typed = typed
        guard change({ body,_,_ in ((),try Sharing.name(typed,in:body)) }) != nil else { return }
        let next = then ?? .list
        then = nil
        go(next)
    }

    // My Code and Send My Card
    private func makeCard(file: Bool) {
        guard let card = change({ body,now,me in try Sharing.myCard(body,me:me,now:now) }) else { return }
        self.card = card
        code = try? QRCodec.image(card.text)
        // Never the words of an earlier card: none, and no Send Again, until this card's own have been found.
        cardWords = []
        let mine = turn
        Task { @MainActor [weak self] in
            // Finding them takes about a second. A page that goes meanwhile, as at a lock, takes its open vault with it.
            let words = await Self.words(card)
            guard let self = self, mine == turn else { return }
            switch words {
            case .success(let found):
                cardWords = found
                // Sent only once its words can be read out: a card nobody can check is no use to them.
                if file { send() }
            case .failure(let error): (cardWords,wordsFailed,problem) = ([],true,error.localizedDescription)
            }
        }
    }
    // Opens the share menu again with a new copy of the card.
    func send() { if let card = card { sendOut(card) } }
    // A new file of this card for the share menu, for 5 minutes at most. After them the page stays, and Send Again makes
    // another one.
    private func sendOut(_ card: Card) {
        newSending()
        let file: URL
        do { file = try Outbox.keepCard(card) { [weak self] old in if self?.cardFile == old { self?.cardFile = nil } } }
        catch { problem = error.localizedDescription; return }
        cardFile = file
        let mine = turn
        // Once on the screen, so the menu has a place to open from.
        DispatchQueue.main.async { [weak self] in
            guard let self = self, mine == self.turn else { return }
            self.present(file)
        }
    }
    // The last file goes, and nothing is said to be on its way until the share menu says so about the next one.
    private func newSending() {
        endCardFile()
        (sending,cardSent) = (nil,false)
    }
    // The share menu for a card file. When it is done, the file goes, also after its page went (Outbox.keepUntilSent).
    private func present(_ file: URL) {
        sending = file
        note = nil
        SendOut.show(file,MacPeopleWords.saveCardNote,MenuAnchor.view(in:SettingsWindow.window)) { [weak self,weak settings] end in
            // A late word about an earlier file changes nothing on the page.
            let current = self?.sending == file
            if current { self?.sending = nil }
            switch end {
            case .sent: if current { self?.cardSent = true }
            case .saved: if current { self?.note = MacPeopleWords.cardSaved }
            case .closed: break
            // Over Settings, because the page may have gone (another app in front).
            case .failed(let why): settings?.question = .message(title:"Your card was not saved",text:why)
            }
            if Outbox.sendingOver(file) { return }
            if self?.cardFile == file { self?.endCardFile() }
        }
    }
    func endCardFile() {
        let file = cardFile
        cardFile = nil
        if let file = file { Outbox.erase(file) }
    }

    // Scan Their Code: a code on this screen. A Mac screen can show a picture from anywhere, so it is checked with the
    // 6 words like a card, unless a key already trusted for that person signed it.
    // What the screen scan read. Tests bring a stand-in, so no overlay opens.
    static var read: @MainActor () async throws -> [String?]? = { try await scanCodesFromScreen() }
    func scan() {
        guard !working else { return }
        (working,problem) = (true,nil)
        let mine = turn
        Task { @MainActor [weak self] in
            // Choosing the area can take a minute. A page that goes meanwhile, as at a lock, takes its open vault with it.
            let read: Result<[String?]?,Error>
            do { read = .success(try await Self.read()) } catch { read = .failure(error) }
            guard let self = self else { return }
            // Whatever page comes next. A newer scan cannot be running: go() ended this one's page first.
            defer { if mine == turn || step != .scan { working = false } }
            do {
                guard let codes = try read.get(), mine == turn else { return }
                guard let card = Card.found(codes) else { throw Problem("Select exactly one TouchOTP code, with its white border.") }
                arrived(card)
            } catch { if mine == turn { problem = error.localizedDescription } }
        }
    }
    // A card from this screen or from a file.
    func arrived(_ card: Card) {
        problem = nil
        switch book.check(card) {
        case .same(let id):
            go(.person(id))
            note = "\(book.people[id]?.name ?? card.name) is already in People."
        case .update(let id):
            guard change({ body,_,_ in let (next,_) = try Sharing.add(card,proven:false,in:body); return ((),next) }) != nil else { return }
            go(.person(id))
            note = MacPeopleWords.updated(book.people[id]?.name ?? card.name)
        case .new, .words:
            if card.devices.contains(where:{ d in book.mine.contains { $0.agree == d.agree || $0.sign == d.sign } }) {
                problem = MacPeopleWords.ownCard
                return
            }
            go(.check)
            (checking,checkWords,typed) = (card,[],card.name)
            let mine = turn
            // A reply to one of the owner's cards: the words come from both cards.
            let answered = book.answered(card)
            Task { @MainActor [weak self] in
                let words = await Self.words(card,answered:answered)
                guard let self = self, mine == turn else { return }
                switch words { case .success(let found): checkWords = found; case .failure(let error): (checkWords,wordsFailed,problem) = ([],true,error.localizedDescription) }
            }
        }
    }
    // Send Your Card Back: the owner's card, naming the one that came, goes to the share menu once the words
    // from both cards are found and shown. Until then no words stand on the page, so They Match stays off.
    var canSendBack: Bool { checking.map(book.canAnswer) ?? false }
    func sendBack() {
        guard let card = checking, !working, canSendBack || reply != nil else { return }
        let made: Card
        if let again = reply { made = again }
        else {
            guard let new = change({ body,now,me in let r = try Sharing.reply(to:card,in:body,me:me,now:now); return (r.card,r.body) }) else { return }
            made = new
        }
        newSending()
        (reply,checkWords,wordsFailed,problem) = (made,[],false,nil)
        // The words of the card alone may still be on their way: they are no longer wanted, so only this derivation may
        // set the words from here on.
        turn += 1
        let mine = turn
        Task { @MainActor [weak self] in
            // The words of this screen: from the reply and the card it answers, the same as on the other screen.
            let words = await Self.words(made,answered:card.digest)
            guard let self = self, mine == turn else { return }
            switch words {
            case .success(let found):
                checkWords = found
                sendOut(made)
            case .failure(let error): (checkWords,wordsFailed,problem) = ([],true,error.localizedDescription)
            }
        }
    }
    // What the 6-word page says about the card on it.
    var checkNote: String {
        if reply != nil { return cardSent ? MacPeopleWords.sentBackNote : MacPeopleWords.savedBackNote }
        return checking.flatMap(book.answered) != nil ? MacPeopleWords.answersNote : MacPeopleWords.wordsNote
    }
    // The answer on the 4-word page. `name`: the owner's label, prefilled from the card.
    func answer(match: Bool) {
        guard let card = checking else { return }
        guard match else {
            settings?.question = .message(title:"Not added",text:MacPeopleWords.notAdded(card.name))
            checking = nil
            go(.list)
            return
        }
        // Nobody can have matched words that were never shown.
        guard !checkWords.isEmpty, !wordsFailed else { return }
        let typed = typed
        guard let id = change({ body,_,_ in let (next,id) = try Sharing.add(card,proven:true,name:typed,in:body); return (id,next) }) else { return }
        checking = nil
        go(.person(id))
        note = "Added \(book.people[id]?.name ?? card.name)."
    }

    // A person's page
    func startRename(_ person: Person) { (typed,renaming,problem,note) = (person.name,true,nil,nil) }
    func rename(_ id: UUID) {
        let typed = typed
        if change({ body,_,_ in ((),try Sharing.rename(id,to:typed,in:body)) }) != nil { renaming = false }
    }
    func remove(_ id: UUID) {
        let name = book.people[id]?.name ?? "This person"
        guard change({ body,_,_ in ((),Sharing.remove(id,in:body)) }) != nil else { return }
        go(.list)
        note = "Removed \(name)."
    }

    // A share that came as a file. Refused ones say why, over Settings.
    func open(_ file: Data) -> Bool {
        guard ShareDevice.live != nil else { problem = MacPeopleWords.unavailable; return true }
        do {
            // Sharing.open, not ShareFile.open: a card signed by a key already trusted updates that person at once, with
            // the owner's label kept, and the vault is saved. Nothing else about People changes by opening a share.
            let (got,next) = try session.shared { body,now,me in try Sharing.open(file,in:body,me:me,now:now) }
            session = next
            book = next.sharing
            go(.received)
            received = got
            if case .update(let id)? = got.cardCheck, let person = book.people[id] { note = MacPeopleWords.updatedByShare(person.name) }
            return true
        } catch let refusal as ShareRefusal {
            let words = refusal.words()
            settings?.question = .message(title:words.title,text:words.text)
            return false
        } catch {
            settings?.question = .message(title:"This share did not open",text:error.localizedDescription)
            return false
        }
    }
    func addReceived() {
        guard let got = received else { return }
        guard change({ body,now,_ in ((),try Sharing.take(got,into:body,now:now)) }) != nil else { return }
        received = nil
        settings?.page = nil
        settings?.question = .message(title:"Added \(got.account.site)",text:"It is in your list now. Open the vault to see its code.")
    }
}

// Settings → People and its steps.
@MainActor struct PeoplePage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var people: PeopleModel
    var body: some View {
        Group {
            switch people.step {
            case .list: list
            case .name: name
            case .add: add
            case .showCode: showCode
            case .scan: scan
            case .sendCard: sendCard
            case .person(let id): person(id)
            case .check: check
            case .received: received
            }
        }
        .disabled(people.working && people.step != .scan)
    }
    @ViewBuilder private var said: some View {
        if let problem = people.problem { ProblemLabel(problem) }
        if let note = people.note { Label(note,systemImage:"checkmark.circle").font(.system(size:15)).foregroundColor(Paper.ink).fixedSize(horizontal:false,vertical:true) }
    }

    private var list: some View {
        SettingsPage(title:"People",text:MacPeopleWords.note) {
            PageRow(symbol:"person.crop.circle",title:"Your Name",detail:people.book.me?.name ?? "Not chosen yet") { people.go(.name) }.slab()
            if people.book.list.isEmpty {
                Text("Nobody yet. Click Add Person, together or on a call.").font(.system(size:17)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            } else {
                VStack(spacing:0) {
                    ForEach(people.book.list) { person in
                        if person.id != people.book.list.first?.id { Hairline().padding(.leading,58) }
                        PageRow(symbol:"person",title:person.name) { people.go(.person(person.id)) }
                    }
                }.slab()
            }
            said
        } buttons: {
            BigButton("Add Person",symbol:"person.badge.plus",kind:.plain) { people.go(.add) }
            BigButton("Done") { model.page = nil }.keyboardShortcut(.defaultAction)
        }
    }

    private var name: some View {
        SettingsPage(title:"Your Name",text:MacPeopleWords.nameNote) {
            GroupField(label:"Your name",text:$people.typed,secret:false,first:true).slab()
            said
        } buttons: {
            BigButton("Cancel",kind:.plain) { people.go(.list) }
            BigButton("Save",symbol:"checkmark") { people.saveName() }.keyboardShortcut(.defaultAction).disabled(ShareRules.tidy(people.typed) == nil)
        }
    }

    private var add: some View {
        SettingsPage(title:"Add Person",text:MacPeopleWords.addNote) {
            VStack(alignment:.leading,spacing:0) {
                SectionTitle("Together").padding(.top,-12)
                VStack(spacing:0) {
                    PageRow(symbol:"qrcode",title:"Show My Code",detail:"They scan it with TouchOTP") { people.go(.showCode) }
                    Hairline().padding(.leading,58)
                    PageRow(symbol:"viewfinder",title:"Scan Their Code",detail:"You select the code on this screen") { people.go(.scan) }
                }.slab()
                SectionTitle("Apart")
                PageRow(symbol:"paperplane",title:"Send My Card",detail:"Then read the 6 words on a call") { people.go(.sendCard) }.slab()
            }
            said
        } buttons: {
            BigButton("Back",kind:.plain) { people.go(.list) }
        }
    }

    private var showCode: some View {
        SettingsPage(title:"My Code",text:MacPeopleWords.showNote) {
            if let code = people.code, let card = people.card {
                Image(decorative:code,scale:1).interpolation(.none).resizable().scaledToFit()
                    .frame(width:186,height:186).padding(12)
                    .background(Color.white,in:RoundedRectangle(cornerRadius:Paper.corner,style:.continuous))
                    .frame(maxWidth:.infinity)
                    .accessibilityElement(children:.ignore).accessibilityAddTraits(.isImage)
                    .accessibilityLabel("Your code. They scan it with TouchOTP.")
                Text(card.name).font(.system(size:22,weight:.bold)).foregroundColor(Paper.ink).frame(maxWidth:.infinity)
                // The words of exactly this card, the ones a Mac that scans it asks to check. Nothing until they are found.
                if !people.cardWords.isEmpty {
                    Text(MacPeopleWords.showWords).font(.system(size:15)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
                    Words(words:people.cardWords)
                }
            }
            said
        } buttons: {
            BigButton("Done") { people.go(.list) }.keyboardShortcut(.defaultAction)
        }
    }

    private var scan: some View {
        SettingsPage(title:"Scan Their Code",text:MacPeopleWords.scanNote) {
            if people.working { ProgressView().controlSize(.small).frame(maxWidth:.infinity).accessibilityLabel("Scanning") }
            said
        } buttons: {
            BigButton("Back",kind:.plain) { people.go(.add) }
            BigButton("Scan",symbol:"viewfinder") { people.scan() }.keyboardShortcut(.defaultAction).disabled(people.working)
        }
    }

    private var sendCard: some View {
        SettingsPage(title:"Send My Card",text:MacPeopleWords.sendNote) {
            SectionTitle("Your 6 words").padding(.top,-8).padding(.bottom,-12)
            if !people.wordsFailed { Words(words:people.cardWords) }
            said
        } buttons: {
            BigButton("Send Again",symbol:"square.and.arrow.up",kind:.plain) { people.send() }.disabled(people.card == nil || people.cardWords.isEmpty)
            BigButton("Done") { people.go(.list) }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private func person(_ id: UUID) -> some View {
        if let person = people.book.people[id], !person.removed {
            SettingsPage(title:people.renaming ? "Rename" : person.name,text:people.renaming ? MacPeopleWords.labelNote : MacPeopleWords.personNote) {
                if people.renaming { GroupField(label:"Name of this person",text:$people.typed,secret:false,first:true).slab() }
                if let calls = MacPeopleWords.callsThemselves(person) { Text(calls).font(.system(size:15)).foregroundColor(Paper.soft) }
                said
                if !people.renaming { QuietLink(title:"Remove \(person.name)") { model.question = .removePerson(id,person.name) }.padding(.top,8) }
            } buttons: {
                if people.renaming {
                    BigButton("Cancel",kind:.plain) { people.renaming = false; people.problem = nil }
                    BigButton("Save",symbol:"checkmark") { people.rename(id) }.keyboardShortcut(.defaultAction).disabled(ShareRules.tidy(people.typed) == nil)
                } else {
                    BigButton("Rename",symbol:"pencil",kind:.plain) { people.startRename(person) }
                    BigButton("Done") { people.go(.list) }.keyboardShortcut(.defaultAction)
                }
            }
        } else { list }
    }

    private var check: some View {
        SettingsPage(title:"Check the 6 Words",text:people.checkNote) {
            if let card = people.checking {
                Text("The card of \(card.name)").font(.system(size:22,weight:.bold)).foregroundColor(Paper.ink).fixedSize(horizontal:false,vertical:true)
            }
            if !people.wordsFailed { Words(words:people.checkWords) }
            if people.canSendBack || people.reply != nil {
                PageRow(symbol:"paperplane",title:people.reply == nil ? MacPeopleWords.sendBackTitle : MacPeopleWords.sendAgainTitle,
                        detail:people.reply == nil ? MacPeopleWords.sendBackDetail : nil) { people.sendBack() }.slab()
            }
            // Above the field, as on the iPhone.
            Text(MacPeopleWords.labelNote).font(.system(size:15)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            GroupField(label:"Name in your People",text:$people.typed,secret:false).slab()
            said
        } buttons: {
            BigButton("They Differ",kind:.plain) { people.answer(match:false) }
            BigButton("They Match",symbol:"checkmark") { people.answer(match:true) }
                .disabled(people.checkWords.isEmpty || ShareRules.tidy(people.typed) == nil)
        }
    }

    private var received: some View {
        SettingsPage(title:"Shared With You") {
            if let got = people.received {
                HStack(spacing:14) {
                    AccountIcon(got.account,size:56)
                    VStack(alignment:.leading,spacing:2) {
                        Text(got.account.site).font(.system(size:22,weight:.bold)).foregroundColor(Paper.ink)
                        if !got.account.username.trimmed.isEmpty { Text(got.account.username).font(.system(size:15)).foregroundColor(Paper.soft) }
                    }
                    Spacer(minLength:0)
                }
                .padding(16).slab()
                .accessibilityElement(children:.combine)
                VStack(spacing:0) {
                    row("From",got.sender)
                    Hairline().padding(.leading,16)
                    row("Code","••• •••").accessibilityLabel("Code hidden until you add it")
                }.slab()
                if !got.known { ProblemLabel(MacPeopleWords.unknownSender) }
                Text(MacPeopleWords.receivedNote).font(.system(size:17)).foregroundColor(Paper.soft).fixedSize(horizontal:false,vertical:true)
            }
            said
        } buttons: {
            BigButton("Not Now",kind:.plain) { model.page = nil }
            BigButton("Add Account",symbol:"plus") { people.addReceived() }.keyboardShortcut(.defaultAction).disabled(people.received == nil)
        }
    }
    private func row(_ name: String,_ value: String) -> some View {
        HStack {
            Text(name).font(.system(size:17)).foregroundColor(Paper.soft)
            Spacer()
            Text(value).font(.system(size:17,weight:.semibold)).foregroundColor(Paper.ink).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal,16).frame(minHeight:Paper.button+6)
        .accessibilityElement(children:.combine)
    }
}

// The 6 words, large and numbered, read aloud on a call. Two columns of three, 1 to 3 down the left and 4 to 6 down the
// right, so all of them fit beside the rest of the page. However many words the card gives, none is dropped.
struct Words: View {
    let words: [String]
    var body: some View {
        Group {
            if words.isEmpty {
                HStack(spacing:10) { ProgressView().controlSize(.small); Text("Finding the 6 words…").foregroundColor(Paper.soft) }
                    .padding(16).frame(maxWidth:.infinity,alignment:.leading)
            } else {
                let half = (words.count+1)/2
                HStack(alignment:.top,spacing:0) {
                    column(0..<half)
                    Rectangle().fill(Paper.hairline).frame(width:1).accessibilityHidden(true)
                    column(half..<words.count)
                }
            }
        }
        .slab()
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(words.isEmpty ? "Finding the 6 words" : "The 6 words: "+words.joined(separator:", "))
    }
    private func column(_ range: Range<Int>) -> some View {
        VStack(alignment:.leading,spacing:0) {
            ForEach(Array(range),id:\.self) { n in
                if n > range.lowerBound { Hairline().padding(.leading,16) }
                HStack(spacing:14) {
                    Text("\(n+1)").font(.system(size:17).monospacedDigit()).foregroundColor(Paper.soft).frame(minWidth:20)
                    Text(words[n]).font(.system(size:26,weight:.semibold)).foregroundColor(Paper.ink).lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.horizontal,16).padding(.vertical,9)
                .frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        .frame(maxWidth:.infinity)
    }
}
