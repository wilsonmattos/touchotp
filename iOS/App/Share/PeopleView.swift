import SwiftUI

// Settings → People, in the look of every Settings page: a large title, white groups on the gray ground, the buttons at
// the bottom and no back arrows. Each step replaces the page's contents (PeopleStep); what they do is in AppModel.
struct PeopleView: View {
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    @State private var renaming = false
    @State private var camera = Camera(cards:true)
    @FocusState private var typing: Bool
    private var desk: PeopleDesk { model.people }
    var body: some View {
        Group {
            switch desk.step {
            case .list: list
            case .name: name
            case .add: add
            case .showCode: showCode
            case .scan: scan
            case .sendCard: sendCard
            case .person(let id): person(id)
            }
        }
        .disabled(desk.working && desk.step != .scan)
        .overlay {
            if let person = desk.removing {
                Panel(question:Question("Remove \(person.name)?",PeopleWords.removeText,stay:"Keep",onStay:{ [model] in model.keepPerson() },
                                        .init(title:"Remove") { [model] in Task { await model.removePerson(person) } }))
            }
        }
        .onChange(of:desk.step) { _,step in
            // A person just added opens with the name ready to change; every other step starts plain.
            if case .person(let id) = step, desk.renameFirst, let person = desk.book.people[id] {
                (typed,renaming,typing,desk.renameFirst) = (person.name,true,true,false)
            } else { (renaming,typing) = (false,false) }
        }
        .onChange(of:desk.step == .scan && !model.showsCover,initial:true) { _,on in camera.run(on) }
        .onAppear { camera.found = { [model] text in Task { await model.scanned(text) } } }
        .onDisappear { camera.run(false) }
    }

    private var list: some View {
        FullPage("People") {
            Text(PeopleWords.note).pageWords()
            VStack(spacing:0) {
                SettingsRow("Your Name",detail:desk.book.me?.name ?? "Not chosen yet",symbol:"person.crop.circle") { model.go(.name) }
            }
            .slab()
            if desk.book.list.isEmpty {
                Text("Nobody yet. Tap Add Person, together or on a call.").font(.title3).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
            } else {
                VStack(spacing:0) {
                    ForEach(desk.book.list) { person in
                        if person.id != desk.book.list.first?.id { Hairline().padding(.leading,16) }
                        SettingsRow(person.name,symbol:"person") { model.go(.person(person.id)) }
                    }
                }
                .slab()
            }
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("Add Person",symbol:"person.badge.plus",kind:.plain) { model.go(.add) }
            BigButton("Done") { model.closePeople() }.key(.cancelAction,when:desk.removing == nil)
        }
    }

    private var name: some View {
        FullPage("Your Name") {
            Text(PeopleWords.nameNote).pageWords()
            field("Your name",prompt:"Name")
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("Cancel",kind:.plain) { model.go(.list) }.key(.cancelAction)
            BigButton("Save",symbol:"checkmark",busy:desk.working) { Task { await model.saveMyName(typed) } }.disabled(ShareRules.tidy(typed) == nil)
        }
        .onAppear { (typed,typing) = (desk.book.me?.name ?? "",true) }
    }

    private var add: some View {
        FullPage("Add Person") {
            Text(PeopleWords.addNote).pageWords()
            Text("Together").sectionTitle()
            VStack(spacing:0) {
                SettingsRow("Show My Code",detail:"They scan it with TouchOTP",symbol:"qrcode") { model.go(.showCode) }
                Hairline().padding(.leading,16)
                SettingsRow("Scan Their Code",detail:"You scan the code on their screen",symbol:"camera") { model.go(.scan) }
            }
            .slab()
            Text("Apart").sectionTitle()
            VStack(spacing:0) {
                SettingsRow("Send My Card",detail:"Then read the 6 words on a call",symbol:"paperplane") { model.go(.sendCard) }
            }
            .slab()
        } buttons: {
            BigButton("Back",kind:.plain) { model.go(.list) }.key(.cancelAction)
        }
    }

    // As wide as the screen allows, and never under about 220 points: what is left after the words, the buttons and the texts.
    private var codeLimit: CGFloat {
        if Device.isPad { return 340 }
        return min(340,max(220,UIScreen.main.bounds.height-600))
    }
    private var showCode: some View {
        FullPage("My Code") {
            Text(PeopleWords.showNote).pageWords()
            if let card = desk.card {
                CardCode(card:card,limit:codeLimit)
                Text(card.name).font(.title2.bold()).frame(maxWidth:.infinity)
                // A code on a screen may be a picture, so a Mac that scans it asks for these words. Nothing until they are found.
                // Two short columns, so all 6 show on the smallest iPhone without scrolling.
                if !desk.cardWords.isEmpty {
                    Text(PeopleWords.codeWords).font(.body).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true)
                    WordsGrid(words:desk.cardWords)
                }
            } else if desk.problem == nil { WorkingLabel("Making your card…").font(.title3).foregroundStyle(Theme.soft) }
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("Done") { model.go(.list) }.key(.cancelAction)
        }
    }

    private var scan: some View {
        FullPage("Scan Their Code") {
            Text(PeopleWords.scanNote).pageWords()
            CameraView(camera:camera).frame(height:340)
            if desk.working { WorkingLabel("Adding…").font(.title3) }
            else { Text(camera.hint.rawValue).font(.title3).foregroundStyle(Theme.soft).fixedSize(horizontal:false,vertical:true) }
            if let problem = desk.problem {
                ProblemLabel(problem)
                BigButton("Scan Again",symbol:"camera",kind:.plain) { model.go(.scan); camera.run(false); camera.run(true) }
            }
        } buttons: {
            BigButton("Back",kind:.plain) { model.go(.add) }.key(.cancelAction)
        }
    }

    private var sendCard: some View {
        FullPage("Send My Card") {
            Text(PeopleWords.sendNote).pageWords()
            Text("Your 6 words").sectionTitle()
            WordsCard(words:desk.cardWords)
            if let problem = desk.problem { ProblemLabel(problem) }
        } buttons: {
            BigButton("Send Again",symbol:"square.and.arrow.up",kind:.plain) { model.go(.sendCard) }.disabled(desk.card == nil)
            BigButton("Done") { model.go(.list) }.key(.cancelAction)
        }
        .background { FileSheet(file:desk.cardFile) { activity,completed in if completed || !activity { model.endCardFile() } } }
    }

    @ViewBuilder private func person(_ id: UUID) -> some View {
        if let person = desk.book.people[id], !person.removed {
            FullPage(renaming ? "Rename" : person.name) {
                if renaming {
                    Text(PeopleWords.labelNote).pageWords()
                    field("Name of this person",prompt:"Name")
                    if let calls = PeopleWords.callsThemselves(person) { Text(calls).font(.body).foregroundStyle(Theme.soft) }
                } else {
                    Text(PeopleWords.personNote).pageWords()
                    if let calls = PeopleWords.callsThemselves(person) { Text(calls).font(.body).foregroundStyle(Theme.soft) }
                }
                if let problem = desk.problem { ProblemLabel(problem) }
                if !renaming { QuietChoice("Remove \(person.name)") { model.askRemovePerson(person) } }
            } buttons: {
                if renaming {
                    BigButton("Cancel",kind:.plain) { (renaming,typing,desk.problem) = (false,false,nil) }.key(.cancelAction)
                    BigButton("Save",symbol:"checkmark",busy:desk.working) {
                        Task { if await model.renamePerson(id,typed) { (renaming,typing) = (false,false) } }
                    }.disabled(ShareRules.tidy(typed) == nil)
                } else {
                    BigButton("Rename",symbol:"pencil",kind:.plain) { (typed,renaming,typing) = (person.name,true,true) }
                    BigButton("Done") { model.go(.list) }.key(.cancelAction,when:desk.removing == nil)
                }
            }
        } else {
            list
        }
    }

    private func field(_ label: String,prompt: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(label).font(.body.weight(.semibold)).foregroundStyle(Theme.soft)
            TextField("",text:$typed,prompt:Text(prompt).foregroundStyle(Theme.soft))
                .textFieldStyle(.plain).font(.title3).foregroundStyle(Theme.ink)
                .autocorrectionDisabled().textInputAutocapitalization(.words).submitLabel(.done)
                .focused($typing)
                .onChange(of:typed) { if typed.count > ShareRules.longest { typed = String(typed.prefix(ShareRules.longest)) } }
                .padding(.horizontal,16).frame(minHeight:Metrics.button)
                .background(Theme.raised,in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous).strokeBorder(Theme.hairline,lineWidth:1))
                .accessibilityLabel(label)
        }
    }
}
