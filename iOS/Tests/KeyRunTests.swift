import Foundation

// Random runs about the Recovery Key, see KeySimulation.swift.
//   bash iOS/test.sh T-599                  the usual short list
//   SEEDS=1-500 bash iOS/test.sh T-599      others, such as 7 or 3,12,40-60. More than 40 are split over three processes.
//   PAST="the page waits for good;…"        looks past these faults, to see what else a run finds
//   LOGS=<a folder>                         keeps the log of each run that failed there. One seed alone prints its log.
//
// The usual list has every opening of KeySimulation once. On 2.7.7 its runs found: 1, 21 and 24 a device that waits for good;
// 2 and 18 a key that was probably replaced and connects; 7, 11, 17, 19, 27 and 37 a replaced key that a device takes by itself,
// 16 and 26 also against a person's choice, and 37 also over a later change; 12 a device that leaves those that followed it;
// 13 and 30 a page that waits for good; 14 a late file that adds nothing; 15 the only copy of an account written over; 20 a
// change of the key that is forgotten; 22 two keys in use and one device that says nothing; 23 a late file that deletes; 28 a
// key that connects before its note is here; 29 a note that arrives alone and starts no visit; 168 a refused key that opens a file.
// Faults planted since then were noticed by: 2 and 18 a key that was probably replaced and connects; 16 and 18 Get My Accounts that
// brings nothing, and 418 one that brings an account from the Trash; 15 an own file with a key that no vault here has, written
// over; 14 and 23 earlier keys that are forgotten once a change is settled; 31 a change that is settled over an older copy of a
// file; 11 and 37 earlier changes that count again after another key was taken, only with
// both rules against it gone (SyncState.taking and SyncState.run). 25 is a fault that these runs found: a wait for files when none
// is on its way.
enum KeyRunTests {
    private static let usual: [UInt64] = Array(1...7)+Array(11...31)+[37,168,418]
    private static let name = "T-599 random runs with changed keys, Start Overs, lost devices and a slow iCloud end on one Recovery Key that was never replaced, with every account"
    @MainActor static func run() async {
        await test(name) {
            if let part = KeyRuns.settings["PART"] { try await play(part:seeds(part)); return }
            let asked: [UInt64]? = KeyRuns.settings["SEEDS"].map(seeds), all: [UInt64] = asked ?? usual
            var wrong = 0, played = 0, counts: [String:Int] = [:]
            func done(_ seed: String,_ took: String,_ faults: [String]) {
                Watchdog.shared.finished(); Watchdog.shared.began(name)         // the limit is for each run, not for all
                played += 1
                if !faults.isEmpty { wrong += 1 }
                if asked != nil || !faults.isEmpty { print("       seed \(seed), \(took) s"+faults.map { "\n         "+$0 }.joined()); fflush(stdout) }
            }
            if all.count > 40 {
                try await withThrowingTaskGroup(of:Void.self) { group in
                    for n in 0..<3 {
                        let part: [String] = all.enumerated().filter { $0.offset % 3 == n }.map { String($0.element) }
                        group.addTask { @MainActor in
                            for try await line in try child(part) {
                                let words: [String] = line.components(separatedBy:"\t")
                                if words[0] == "RUN", words.count > 2 { done(words[1],words[2],Array(words.dropFirst(3))) }
                                if words[0] == "COUNT", words.count == 3 { counts[words[2],default:0] += Int(words[1]) ?? 0 }
                            }
                        }
                    }
                    try await group.waitForAll()
                }
            } else {
                let report = await KeyRuns.play(all) { seed,faults,took in done(String(seed),took,faults) }
                if all.count == 1 { print(report.log.joined(separator:"\n")) }
                counts = report.counts
            }
            for (what,n) in counts.sorted(by:{ $0.key < $1.key }) { print("       \(n) \(what)") }
            try expect(wrong == 0 && played == all.count,"\(wrong) of \(played) runs"+(played == all.count ? "" : ", and \(all.count-played) were not played"))
            // A run in which nothing happens proves nothing.
            if asked == nil { for what in KeyRuns.mustHappen { try expect(counts[what,default:0] > 0,"never happened: \(what)") } }
        }
    }
    // This program once more, with a part of the seeds. What it finds comes back line by line.
    @MainActor private static func child(_ part: [String]) throws -> AsyncLineSequence<FileHandle.AsyncBytes> {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        process.arguments = ["T-599"]
        process.environment = KeyRuns.settings.merging(["PART":part.joined(separator:",")]) { $1 }
        process.standardOutput = pipe
        try process.run()
        return pipe.fileHandleForReading.bytes.lines
    }
    @MainActor private static func play(part: [UInt64]) async throws {
        let report = await KeyRuns.play(part) { seed,faults,took in
            Watchdog.shared.finished(); Watchdog.shared.began(name)
            print((["RUN",String(seed),took]+faults).joined(separator:"\t")); fflush(stdout)
        }
        for (what,n) in report.counts { print("COUNT\t\(n)\t\(what)") }
        fflush(stdout)
    }
    private static func seeds(_ words: String) -> [UInt64] {
        words.split(separator:",").flatMap { part -> [UInt64] in
            let ends: [UInt64] = part.split(separator:"-").compactMap { UInt64($0) }
            return ends.count == 2 && ends[0] <= ends[1] ? Array(ends[0]...ends[1]) : Array(ends.prefix(1))
        }
    }
}
