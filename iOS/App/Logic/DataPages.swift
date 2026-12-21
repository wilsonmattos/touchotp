import Foundation
import Observation

// The Devices and Daily Backups pages of Settings, as TouchSafe has them. What they do is in AppModel (the extension at
// the end of AppModel.swift), the files in Cloud.swift. Nothing here holds a setup key: a day shows names only.
enum DataPage: String, Identifiable, Sendable {
    case devices, dailyBackups
    var id: Self { self }
}

@MainActor @Observable final class DataDesk {
    var page: DataPage?                         // the page over Settings, or nil
    var devices: [CloudDevice] = []             // this device first
    var copies: [DailyCopy] = []                // the newest day first
    var day: DailyCopy?                         // the day that is open on the Daily Backups page
    var missing: [Account] = []                 // what that day has and the list does not, without setup keys
    var removing: CloudDevice?                  // the question "Remove …?" is on the page
    var loading = false                         // a list is being read
    var working = false                         // a step is running: one at a time
    var problem: String?
    // Everything the pages show goes at a lock, and the page with it.
    func clear() { (page,devices,copies,day,missing,removing,loading,working,problem) = (nil,[],[],nil,[],nil,false,false,nil) }
}
