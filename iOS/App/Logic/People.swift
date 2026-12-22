import Foundation
import Observation

// Sharing on iPhone and iPad (Sources/Sharing.swift): Settings → People, the 6-word check of a card that came as a file,
// Share on an account's page, and a share that came in. What they do is at the end of AppModel.swift; the screens are in
// iOS/App/Share. Nothing here holds a setup key, except the account of a share that came in until it is added or closed.

// Where the People page is. Each step replaces its contents; Done or Back goes up one.
enum PeopleStep: Equatable, Sendable {
    case list
    case name                   // the owner's own name on the card
    case add                    // Show My Code, Scan Their Code, Send My Card
    case showCode, scan, sendCard
    case person(UUID)
}

@MainActor @Observable final class PeopleDesk {
    var book = SharingBook()                // People, the owner's name, this device's keys. No secret
    var step = PeopleStep.list
    var then: PeopleStep?                   // where to go once the owner has chosen a name
    var renameFirst = false                 // the person's page opens with their name ready to change
    var card: Card?                         // the owner's card, for Show My Code and Send My Card
    var cardWords: [String] = []            // its 6 words
    var checkWords: [String] = []           // the 6 words of the card being checked
    var cardFile: URL?                      // the owner's card as a file, while the share sheet has it, 5 minutes at most
    var cardSent = false                    // the share sheet said the last card file was sent
    var checking: Card?                     // a card that came as a file and waits for the 6 words
    var outgoing: URL?                      // a sealed share while the share sheet has it. Erased once it is sent or the sheet closes
    var sharingFor: String?                 // to whom, for the words of the page
    var received: ReceivedShare?            // a share that opened here, shown before it is added
    var removing: Person?                   // the question "Remove …?" is on the page
    var canReply = false                    // the card that waits for the 6 words may be answered with the owner's own card
    var isReply = false                     // it answers one of the owner's own cards: its words come from both cards
    var replyCard: Card?                    // the owner's card that was sent back; the words on the page are from both cards
    var working = false
    var problem: String?
    // Only the newest derivation of the 6 words may set them: a slower earlier one (the card's own words, or those of a page
    // that has closed) finds a later number and is dropped.
    private(set) var wordsTurn = 0
    func startWords() -> Int { wordsTurn += 1; return wordsTurn }
    func clear() {
        (book,step,then,renameFirst,card,cardWords,checkWords,cardFile,checking,sharingFor,received,removing,working,problem) = (SharingBook(),.list,nil,false,nil,[],[],nil,nil,nil,nil,nil,false,nil)
        (canReply,isReply,replyCard,cardSent) = (false,false,nil,false)
        wordsTurn += 1
    }
    // What the 6-word page says about the card on it.
    var checkNote: String {
        guard let card = checking else { return PeopleWords.wordsNote }
        if isReply { return PeopleWords.replyNote(card.name) }
        if replyCard != nil { return cardSent ? PeopleWords.sentBackNote(card.name) : PeopleWords.unsentBackNote(card.name) }
        return PeopleWords.wordsNote
    }
}

enum PeopleWords {
    static let unavailable = "Sharing is not available here."
    static let note = "Share an account with someone in People. Only they can open it, and only for 24 hours."
    static let nameNote = "People see this name when you show them your code or send them your card."
    static let addNote = "Together: show your code, or scan theirs. Apart: send your card, then read the 6 words to each other on a call."
    static let showNote = "Ask them to open TouchOTP, tap Settings, People, Add Person, then Scan Their Code."
    static let scanNote = "Hold your camera over the code on their screen. Being there is the proof, so no words are needed."
    static let codeWords = "If they scan this on a Mac, read these 6 words to them. A phone camera needs no words."
    static let sendNote = "Send your card any way you like. Then call them and read these 6 words. They add you only if the words on their screen are the same."
    static let wordsNote = "Call this person and ask them to read the 6 words on their screen. Add them only if every word is the same."
    static let removeText = "You can no longer share accounts with them. Accounts you shared before stay with them. Add them again at any time."
    static let personNote = "The name is only for you. A new card from them never changes it."
    static func updated(_ name: String) -> String { "Updated \(name)'s card." }
    static let labelNote = "Only you see this name. Change it so you know who it is."
    static func callsThemselves(_ person: Person) -> String? { person.cardName != person.name ? "Calls themselves: \(person.cardName)" : nil }
    static func shareNote(_ name: String) -> String {
        "Send this file to \(name) any way you like. Only \(name) can open it, and only for 24 hours after it was made. The copy here is erased once it is sent, or after 5 minutes."
    }
    static let pickNote = "Choose who gets this account. Only they can open what you send, and only for 24 hours."
    static let receivedNote = "The code shows once you add it. The account is new in your list; nothing else changes."
    static let unknownSender = "This sender is not in your People. Add it only if you expected it."
    static let ownCard = "This is your own card. Show it to the person you want to share with."
    // A card that came from a distance (2.7.1). A share never adds a person: new people come from a card or the QR code (2.7.2).
    static func fingerprint(_ key: String) -> String { "Their card is signed with key \(key). Anyone can pick a name, so check the 6 words with them." }
    static func updatedBy(_ name: String) -> String { "\(name) sent a newer card, so TouchOTP updated it. The name you gave them stays." }
    static let sendBack = "Send Your Card Back"
    static let backNote = "Want them to add you too? Send your card back. Then the 6 words come from both cards, and one call checks you both."
    static let needName = "To send your card back, first choose your name: Settings, People, Your Name."
    // Before the card was sent, and after a cancel, a failure or a save to Files.
    static func unsentBackNote(_ name: String) -> String {
        "When \(name) opens your card, they see the same 6 words. Call them and read these. Add them only if every word is the same."
    }
    // Only once the share sheet said it was sent.
    static func sentBackNote(_ name: String) -> String {
        "Your card is on its way to \(name). When they open it, they see the same 6 words. Call them and read these. Add them only if every word is the same."
    }
    static func replyNote(_ name: String) -> String {
        "\(name) sent their card back to you. Call them and read these 6 words. Add them only if every word is the same. They add you when their words match too."
    }
}
