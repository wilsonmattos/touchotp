import SwiftUI
import UIKit

// Opens the system's share sheet once for each file, at the place of this view. A lock takes the view away, and the
// sheet with it. As TouchSafe learned on iOS 26: the iPhone gets no popover source (one has been reported to stop the
// handler from being called), and the send is over only when it completed or the sheet closed without an activity.
// AirDrop reports only when the person closes its panel; an activity that came back while the sheet is up ends nothing.
struct FileSheet: UIViewControllerRepresentable {
    let file: URL?
    let done: @MainActor (_ activity: String?,_ completed: Bool) -> Void     // the chosen way's name, nil when none was chosen
    func makeCoordinator() -> Keeper { Keeper() }
    func makeUIViewController(context: Context) -> UIViewController {
        let place = UIViewController()
        place.view.backgroundColor = .clear
        place.view.isUserInteractionEnabled = false
        return place
    }
    func updateUIViewController(_ place: UIViewController,context: Context) {
        let keeper = context.coordinator
        guard keeper.file != file else { return }
        keeper.close()
        keeper.file = file
        guard let file else { return }
        #if DEBUG
        if DemoSharing.quietSheet { return }
        #endif
        let done = done
        Task { @MainActor in
            // Not while the page is still moving in.
            for _ in 0..<30 where place.view.window == nil || place.transitionCoordinator != nil { try? await Task.sleep(for:.milliseconds(100)) }
            guard keeper.file == file else { return }
            guard place.view.window != nil else { done(nil,false); return }
            let sheet = UIActivityViewController(activityItems:[file],applicationActivities:nil)
            // A file on the clipboard would stay there and travel to nearby devices. The others have no use for it.
            sheet.excludedActivityTypes = [.copyToPasteboard,.saveToCameraRoll,.assignToContact,.print,.addToReadingList]
            sheet.completionWithItemsHandler = { type,finished,_,_ in
                MainActor.assumeIsolated {
                    guard keeper.file == file else { return }
                    if finished || type == nil { keeper.sheet = nil }       // over: a lock must not close it again
                    done(type?.rawValue,finished)
                }
            }
            if place.traitCollection.userInterfaceIdiom == .pad {
                sheet.popoverPresentationController?.sourceView = place.view
                sheet.popoverPresentationController?.sourceRect = place.view.bounds
            }
            keeper.sheet = sheet
            place.present(sheet,animated:true)
        }
    }
    static func dismantleUIViewController(_ place: UIViewController,coordinator: Keeper) { coordinator.file = nil; coordinator.close() }
    @MainActor final class Keeper {
        var file: URL?
        weak var sheet: UIViewController?
        func close() { sheet?.presentingViewController?.dismiss(animated:false); sheet = nil }
    }
}

// A person's code: their card as a QR code, black on white in dark mode too, or cameras cannot read it.
struct CardCode: View {
    let card: Card
    var fitsScreen = false              // leaves room for the words under it: as wide as the screen allows, never under about 220 points
    @State private var image: CGImage?
    private var limit: CGFloat {
        guard fitsScreen, !Device.isPad else { return 340 }
        return min(340,max(220,UIScreen.main.bounds.height-600))
    }
    var body: some View {
        Group {
            if let image {
                Image(decorative:image,scale:1).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth:limit).padding(limit < 340 ? 8 : 12)
                    .background(.white,in:RoundedRectangle(cornerRadius:Metrics.corner,style:.continuous))
                    .accessibilityElement(children:.ignore).accessibilityAddTraits(.isImage)
                    .accessibilityLabel("Your code. They scan it with TouchOTP.")
            } else { WorkingLabel("Drawing your code…").frame(minHeight:240) }
        }
        .frame(maxWidth:.infinity)
        .task(id:card.text) {
            let text = card.text
            image = await Task.detached(priority:.userInitiated) { try? QRCodec.image(text) }.value
        }
    }
}

// The 6 words in two columns (1 to 3 and 4 to 6), for the page that shows them under a code.
struct WordsGrid: View {
    let words: [String]
    var body: some View {
        HStack(alignment:.top,spacing:0) {
            column(0..<min(3,words.count))
            column(3..<min(6,words.count))
        }
        .padding(.horizontal,16).padding(.vertical,8)
        .frame(maxWidth:.infinity,alignment:.leading)
        .slab()
        .accessibilityElement(children:.ignore)
        .accessibilityLabel("The 6 words: "+words.joined(separator:", "))
    }
    private func column(_ range: Range<Int>) -> some View {
        VStack(alignment:.leading,spacing:6) {
            ForEach(Array(range),id:\.self) { n in
                HStack(spacing:10) {
                    Text("\(n+1)").font(.body.monospacedDigit()).foregroundStyle(Theme.soft).frame(minWidth:16)
                    Text(words[n]).font(.title3.weight(.semibold)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

// The 6 words, large, numbered, one under the other: read aloud on a call.
struct WordsCard: View {
    let words: [String]
    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if words.isEmpty { WorkingLabel("Finding the 6 words…").padding(16) }
            ForEach(Array(words.enumerated()),id:\.offset) { n,word in
                if n > 0 { Hairline().padding(.leading,16) }
                HStack(spacing:16) {
                    Text("\(n+1)").font(.title3.monospacedDigit()).foregroundStyle(Theme.soft).frame(minWidth:24)
                    Text(word).font(.title.weight(.semibold)).foregroundStyle(Theme.ink)
                }
                .padding(.horizontal,16).padding(.vertical,6)
                .frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        .slab()
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(words.isEmpty ? "Finding the 6 words" : "The 6 words: "+words.joined(separator:", "))
    }
}
