import SwiftUI

// Share on an account's page: choose a person, then the share sheet gets the sealed file. The file here is erased when
// it is sent or the sheet closes, after 5 minutes and at the lock (AppModel.endSharing).
struct ShareView: View {
    @Environment(AppModel.self) private var model
    let id: UUID
    private var desk: PeopleDesk { model.people }
    var body: some View {
        let site = model.account(id)?.site ?? "Account"
        FullPage(desk.outgoing == nil ? "Share \(site)" : "Send \(site)") {
            if let to = desk.sharingFor, desk.outgoing != nil {
                Text(PeopleWords.shareNote(to)).pageWords()
                Ends(seconds:Int(model.shareLife))
            } else {
                Text(PeopleWords.pickNote).pageWords()
                if desk.book.list.isEmpty {
                    Text("Nobody is in People yet. Add a person in Settings, People.").font(.title3).fixedSize(horizontal:false,vertical:true)
                } else {
                    VStack(spacing:0) {
                        ForEach(desk.book.list) { person in
                            if person.id != desk.book.list.first?.id { Hairline().padding(.leading,16) }
                            SettingsRow(person.name,symbol:"person") { Task { await model.share(id,with:person) } }
                        }
                    }
                    .slab()
                    .disabled(desk.working)
                }
                if desk.working { WorkingLabel("Sealing it for them…").font(.title3).foregroundStyle(Theme.soft) }
            }
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("Cancel") { model.endSharing(); model.sheet = nil }.key(.cancelAction)
        }
        .background { FileSheet(file:desk.outgoing) { model.shareSheetReported(activity:$0,completed:$1) } }
        .onChange(of:model.account(id) == nil) { _,gone in if gone { model.endSharing(); model.sheet = nil } }
    }
}

// How long the sealed file stays here, on the second.
private struct Ends: View {
    let seconds: Int
    @State private var start = Date()
    var body: some View {
        TimelineView(.periodic(from:start,by:1)) { clock in
            let left = max(0,seconds-Int(clock.date.timeIntervalSince(start)))
            Label("Erased here in \(left/60):\(String(format:"%02d",left%60))",systemImage:"timer")
                .font(.title3.monospacedDigit()).foregroundStyle(Theme.ink)
        }
    }
}

// A card that came as a file: the 6 words, read on a call, and the answer They Match or They Differ. A card that may be
// answered offers Send Your Card Back, and then the words come from both cards. A reply to one of the owner's own cards
// shows the words of both too.
struct CardCheckView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    private var desk: PeopleDesk { model.people }
    private var note: String {
        guard let card = desk.checking else { return PeopleWords.wordsNote }
        if desk.isReply { return PeopleWords.replyNote(card.name) }
        if desk.replyCard != nil { return PeopleWords.sentBackNote(card.name) }
        return PeopleWords.wordsNote
    }
    var body: some View {
        FullPage("Check the 6 Words") {
            Text(note).pageWords()
            if let card = desk.checking {
                Text("The card of \(card.name)").font(.title2.bold()).fixedSize(horizontal:false,vertical:true)
                Text(PeopleWords.fingerprint(ShareFile.fingerprint(card.signerKeys.sign))).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
            }
            // Above the words, so it is seen without scrolling.
            if desk.canReply {
                if desk.book.me == nil {
                    Text(PeopleWords.needName).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                } else {
                    BigButton(PeopleWords.sendBack,symbol:"paperplane",kind:.plain,busy:desk.working) { Task { await model.sendCardBack() } }
                        .disabled(desk.checkWords.isEmpty)      // after the card's own words are found, never before
                    Text(PeopleWords.backNote).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                }
            }
            if desk.replyCard != nil {
                BigButton("Send Again",symbol:"square.and.arrow.up",kind:.plain) { model.sendReplyAgain() }
            }
            WordsCard(words:desk.checkWords)
            // The owner's own label, prefilled from the card.
            VStack(alignment:.leading,spacing:6) {
                Text("Name in your People").font(.body.weight(.semibold)).foregroundStyle(Theme.soft)
                // Above the field, so it never sits behind the buttons at the bottom.
                Text(PeopleWords.labelNote).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                TextField("",text:$name,prompt:Text("Name").foregroundStyle(Theme.soft))
                    .textFieldStyle(.plain).font(.title3).foregroundStyle(Theme.ink)
                    .autocorrectionDisabled().textInputAutocapitalization(.words).submitLabel(.done)
                    .onChange(of:name) { if name.count > ShareRules.longest { name = String(name.prefix(ShareRules.longest)) } }
                    .padding(.horizontal,16).frame(minHeight:Metrics.button)
                    .background(Theme.raised,in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                    .overlay(RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous).strokeBorder(Theme.hairline,lineWidth:1))
                    .accessibilityLabel("Name in your People")
            }
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("They Differ",kind:.plain) { Task { await model.cardWordsMatch(false) } }.key(.cancelAction)
            BigButton("They Match",symbol:"checkmark",busy:desk.working) { Task { await model.cardWordsMatch(true,name:name) } }
                .disabled(desk.checkWords.isEmpty || ShareRules.tidy(name) == nil)
        }
        .background { FileSheet(file:desk.cardFile) { activity,completed in if completed || !activity { model.endCardFile() } } }
        .onChange(of:desk.checking?.name,initial:true) { _,given in if let given, name.isEmpty { name = given } }
    }
}

// A share that opened here: what it is and who sent it, with the code covered until it is added. From someone new, the page
// then offers "Add <name> to People".
struct ReceivedView: View {
    @Environment(AppModel.self) private var model
    private var desk: PeopleDesk { model.people }
    var body: some View {
        FullPage(desk.added ? "Account Added" : "Shared With You") {
            if let got = desk.received {
                HStack(spacing:14) {
                    AccountIcon(got.account,size:56)
                    VStack(alignment:.leading,spacing:2) {
                        Text(got.account.site).font(.title2.bold()).foregroundStyle(Theme.ink)
                        if !got.account.username.trimmed.isEmpty { Text(got.account.username).font(.body).foregroundStyle(Theme.soft) }
                    }
                    .fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    if desk.added { Image(systemName:"checkmark.circle.fill").font(.title2).foregroundStyle(Theme.tint).accessibilityLabel("Added") }
                }
                .padding(16).slab()
                .accessibilityElement(children:.combine)
                if desk.added, let card = got.card {
                    Text(PeopleWords.addedSender(card.name)).pageWords()
                    Text(PeopleWords.fingerprint(ShareFile.fingerprint(card.signerKeys.sign))).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                    QuietChoice("Not Now") { model.closeReceived() }
                } else {
                    VStack(alignment:.leading,spacing:0) {
                        row("From",got.sender)
                        Hairline().padding(.leading,16)
                        row("Code","••• •••")
                            .accessibilityLabel("Code hidden until you add it")
                    }
                    .slab()
                    if !got.known { ProblemLabel(PeopleWords.unknownSender) }
                    if case .update? = got.cardCheck { Text(PeopleWords.updatedBy(got.sender)).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true) }
                    Text(PeopleWords.receivedNote).pageWords()
                }
            }
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            if desk.added, let card = desk.received?.card {
                BigButton(PeopleWords.addToPeople(card.name),symbol:"person.badge.plus",busy:desk.working) { Task { await model.addSenderToPeople() } }
            } else {
                BigButton("Not Now",kind:.plain) { model.closeReceived() }.key(.cancelAction)
                BigButton("Add Account",symbol:"plus",busy:desk.working) { Task { await model.addReceived() } }
            }
        }
    }
    private func row(_ name: String,_ value: String) -> some View {
        HStack {
            Text(name).font(.title3).foregroundStyle(Theme.soft)
            Spacer()
            Text(value).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).multilineTextAlignment(.trailing)
        }
        .padding(.horizontal,16).frame(minHeight:Metrics.target)
        .accessibilityElement(children:.combine)
    }
}
