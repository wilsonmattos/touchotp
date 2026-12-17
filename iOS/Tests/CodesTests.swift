import Foundation

enum CodesTests {
    @MainActor static func run() async {
        await test("T-51 codes are grouped for reading") {
            try expect(grouped("123456") == "123 456","six digits: \(grouped("123456"))")
            try expect(grouped("1234567") == "123 4567","seven digits: \(grouped("1234567"))")
            try expect(grouped("12345678") == "1234 5678","eight digits: \(grouped("12345678"))")
            try expect(grouped("000000") == "000 000","zeros in front must stay")
        }
        await test("T-51 grouping changes nothing but the space") {
            for digits in 6...8 {
                for second in 0..<200 {
                    let code = demoAccount("Harbor",digits:digits).token.current(Double(second*30)).code
                    try expect(grouped(code).filter { $0 != " " } == code,"\(code) became \(grouped(code))")
                    try expect(grouped(code).filter { $0 == " " }.count == 1,"\(code) has no single gap")
                }
            }
            for odd in ["","12345","123456789"] { try expect(grouped(odd) == odd,"\(odd) is not a code and must stay as it is") }
        }
        await test("T-62 the question before deleting says which devices lose the account") {
            let account = demoAccount("Harbor Mail")
            let shared = removalText(account,syncing:true), alone = removalText(account,syncing:false)
            try expect(shared.contains("All your devices that share accounts through iCloud"),"with iCloud: \(shared)")
            try expect(!shared.contains("Only this iPhone"),"with iCloud it must not sound local: \(shared)")
            try expect(alone.contains("Only this iPhone") && alone.contains("other devices do not change"),"without iCloud: \(alone)")
            try expect(!alone.contains("All your devices") && !alone.contains("iCloud"),"without iCloud: \(alone)")
            for text in [shared,alone] {
                try expect(text.contains("this account (demo@example.com)"),"the username tells two accounts apart: \(text)")
                try expect(text.contains("sign in to Harbor Mail"),"the site is missing: \(text)")
            }
        }
        await test("T-207 the question before deleting says that the account goes to TouchOTP's Trash") {
            var account = demoAccount("Cedar Travel")
            account.username = "alex.travels"
            let start = "It goes to TouchOTP's Trash for 30 days, and you can put it back. ", end = "\n\nFirst make sure you can still sign in to Cedar Travel without these codes."
            let shared = removalText(account,syncing:true), alone = removalText(account,syncing:false)
            try expect(shared == start+"All your devices that share accounts through iCloud move this account (alex.travels)."+end,shared)
            try expect(alone == start+"Only this iPhone moves this account (alex.travels). Your other devices do not change."+end,alone)
        }
        await test("T-101 an account that went elsewhere says where it is") {
            try expect(deletedElsewhere(inTrash:true) == "This account was deleted on another device. You can put it back from the Trash.",deletedElsewhere(inTrash:true))
            try expect(deletedElsewhere(inTrash:false) == "This account was deleted on another device.",deletedElsewhere(inTrash:false))
        }
        await test("T-212 the question before deleting for good says what is left elsewhere") {
            let item = TrashItem(demoAccount("Harbor Mail"),daysLeft:3), one = TrashQuestion.one(item)
            try expect(one.title == "Delete Harbor Mail for good?" && one.button == "Delete for Good",one.title)
            try expect(one.text(syncing:false) == "You cannot put it back after this.",one.text(syncing:false))
            try expect(one.text(syncing:true) == "You cannot put it back after this.\n\nYour other devices follow when you open TouchOTP there. Daily copies in iCloud can still hold it.",one.text(syncing:true))
        }
        await test("T-213 the question before emptying the Trash says how many") {
            let items = ["Harbor","Juniper","Cedar"].map { TrashItem(demoAccount($0),daysLeft:3) }, all = TrashQuestion.all(items)
            try expect(all.title == "Empty TouchOTP's Trash?" && all.button == "Empty Trash" && all.items == items,all.title)
            try expect(all.text(syncing:false) == "3 accounts will be deleted for good. You cannot put them back after this.",all.text(syncing:false))
            try expect(all.text(syncing:true).hasSuffix("Daily copies in iCloud can still hold them."),all.text(syncing:true))
            let single = TrashQuestion.all([items[0]])
            try expect(single.text(syncing:false) == "1 account will be deleted for good. You cannot put it back after this.",single.text(syncing:false))
            try expect(single.text(syncing:true).hasSuffix("Daily copies in iCloud can still hold it."),single.text(syncing:true))
        }
        await test("T-212 the second half of one shaky tap is no answer") {
            try expect(!TrashQuestion.wasRead(after:0.1) && !TrashQuestion.wasRead(after:0.5),"deleted before anybody could read")
            try expect(TrashQuestion.wasRead(after:1),"a quick answer does not count")
        }
        await test("T-214 days are counted in plain words") {
            try expect([30,2,1].map(TrashWords.left) == ["30 days left","2 days left","1 day left"],"\([30,2,1].map(TrashWords.left))")
        }
        await test("T-209 an empty list does not call anybody new while deleted accounts wait") {
            try expect(TrashWords.noneLeft == "No accounts in your list",TrashWords.noneLeft)
            try expect(TrashWords.waiting(1) == "1 deleted account is in TouchOTP's Trash. You can put it back.",TrashWords.waiting(1))
            try expect(TrashWords.waiting(2) == "2 deleted accounts are in TouchOTP's Trash. You can put them back.",TrashWords.waiting(2))
        }
        await test("T-246 a search says how many deleted accounts match, and names none") {
            try expect(TrashWords.found(0).isEmpty,TrashWords.found(0))
            try expect(TrashWords.found(1) == "Found 1 deleted account in TouchOTP's Trash.",TrashWords.found(1))
            try expect(TrashWords.found(3) == "Found 3 deleted accounts in TouchOTP's Trash.",TrashWords.found(3))
        }
        await test("T-62 an account without a username still reads well") {
            var account = demoAccount("Harbor Mail")
            for empty in [""," "] {
                account.username = empty
                for syncing in [true,false] {
                    let text = removalText(account,syncing:syncing)
                    try expect(text.contains("this account.") && !text.contains("(") && !text.contains("  "),text)
                }
            }
        }
        // Only a person with VoiceOver on can hear whether this works. These are the words it gets.
        await test("a row is read as site, username, then single digits") {
            var account = demoAccount("Harbor Mail")
            try expect(spokenName(account) == "Harbor Mail, demo@example.com",spokenName(account))
            account.username = ""
            try expect(spokenName(account) == "Harbor Mail",spokenName(account))
            try expect(spoken("012345") == "0 1 2 3 4 5",spoken("012345"))
        }
    }
}
