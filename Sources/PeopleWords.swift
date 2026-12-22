import Foundation

// The words of sharing on the Mac: the iPhone's (iOS/App/Logic/People.swift), with the Mac's own ways to click and scan.
enum MacPeopleWords {
    static let unavailable = "Sharing is not available on this Mac. It needs TouchOTP as downloaded from GitHub."
    static let note = "Share an account with someone in People. Only they can open it, and only for 24 hours."
    static let nameNote = "People see this name when you show them your code or send them your card."
    static let addNote = "Together: show your code, or scan theirs. Apart: send your card, then read the 6 words to each other on a call."
    static let showNote = "Ask them to open TouchOTP on their iPhone, go to Settings, People, Add Person, then Scan Their Code, and hold it over this screen."
    // Under My Code. A Mac that scans a code asks for these words, because a code on its screen may be a picture.
    static let showWords = "If they scan this on a Mac, read these 6 words to them."
    // The screen of a Mac can show a picture from anywhere, so a code read from it is checked with the 6 words, as a card is.
    static let scanNote = "Click Scan, then drag around their code on this screen. You then check the 6 words with them, as with a card."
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
    static let nobody = "Nobody is in People yet. Add a person in Settings, People."
    static let receivedNote = "The code shows once you add it. The account is new in your list; nothing else changes."
    // The sender's line already says what they call themselves and their key (Sharing.swift): never a bare name here.
    static let unknownSender = "This sender is not in your People. Add it only if you expected it."
    static let ownCard = "This is your own card. Show it to the person you want to share with."
    static func notAdded(_ name: String) -> String { "\(name) was not added. If the words differ, the card may not be theirs. Ask them to send it again." }
    // Adding both ways (ISA F23). A card from a distance can be answered with the owner's own card.
    static let sendBackTitle = "Send Your Card Back"
    static let sendBackDetail = "So they can add you too"
    static let sendAgainTitle = "Send Your Card Again"
    static let answersNote = "This card answers yours. The 6 words come from both cards, so one call checks both of you."
    // Only once the share menu said it was sent. Until then, and after a save, a cancel or a failure: savedBackNote.
    static let sentBackNote = "Your card is on its way. When they open it, these 6 words are on their screen too. Add them only if every word is the same."
    // Save as File…, in the share menu. A card opens at any time; a share only for its 24 hours, also from a saved file.
    static let saveAsFile = "Save as File…"
    static let saveCardNote = "Save your card, then send the file any way you like."
    static let cardSaved = "Your card is saved as a file. Now send it to them."
    static let savedBackNote = "When they open your card, these 6 words are on their screen too. Add them only if every word is the same."
    static func saveShareNote(_ name: String) -> String {
        "Send this file to \(name) any way you like. Only \(name) can open it, and only for 24 hours after it was made. After that you can delete it."
    }
    static func updatedByShare(_ name: String) -> String { "\(name) sent a new card with this share. It updated them in People." }
    static let unreadableFile = "TouchOTP could not read this file. Nothing was changed."
}
