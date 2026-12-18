import SwiftUI

// Touching the row anywhere copies. Only the button at its end opens the account,
// except in a wide window, where the account has its own place. With Hide codes on
// there is no code here and no such button: the row itself opens the account.
struct AccountRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.hasRoom) private var hasRoom
    let account: Account
    private var large: Bool { type.isAccessibilitySize }
    var body: some View {
        Group {
            if model.hideCodes {
                row { closed }.accessibilityHint("Shows the code")
            } else {
                LiveCode(account.token) { code,left in
                    row { face(code,left) }
                        .accessibilityValue(spoken(code))
                        .accessibilityHint("Copies the code")
                }
                .overlay(alignment:large ? .topTrailing : .trailing) { details }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in large ? Metrics.gap : Metrics.gap+44+12 }
    }
    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        Button { model.choose(account,beside:hasRoom) } label: {
            content().frame(maxWidth:.infinity,minHeight:Metrics.row,alignment:.leading)
        }
        .buttonStyle(RowStyle())
        .accessibilityLabel(spokenName(account))
    }
    private var closed: some View {
        let layout = large ? AnyLayout(VStackLayout(alignment:.leading,spacing:6)) : AnyLayout(HStackLayout(spacing:12))
        return layout {
            AccountIcon(account,size:large ? 52 : 44)
            VStack(alignment:.leading,spacing:3) { names }
            if !large && !hasRoom {
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.45))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal,Metrics.gap)
        .padding(.vertical,12)
    }
    @ViewBuilder private func face(_ code: String,_ left: Int) -> some View {
        if large {
            VStack(alignment:.leading,spacing:6) {
                AccountIcon(account,size:52).frame(height:DetailsButton.side).padding(.top,4)
                names
                CodeText(code,.largeTitle)
                mark(left)
            }
            .padding(.horizontal,Metrics.gap)
            .padding(.bottom,Metrics.gap)
        } else {
            HStack(spacing:12) {
                AccountIcon(account)
                VStack(alignment:.leading,spacing:3) {
                    names
                    HStack(spacing:8) {
                        CodeText(code,.largeTitle)
                        Spacer(minLength:0)
                        mark(left)
                    }
                }
            }
            .padding(.leading,Metrics.gap)
            .padding(.trailing,DetailsButton.side)
            .padding(.vertical,12)
        }
    }
    @ViewBuilder private var names: some View {
        Text(account.site).font(.body.weight(.semibold)).lineLimit(large ? 8 : 3)
        if !account.username.trimmed.isEmpty {
            Text(account.username).font(.subheadline).foregroundStyle(Color.primary.opacity(0.75)).lineLimit(large ? 6 : 2)
        }
    }
    private func mark(_ left: Int) -> some View {
        Countdown(left:left,period:account.token.period)
            .opacity(model.copied == account.id ? 0 : 1)
            .overlay {      // in the same place, so nothing moves
                if model.copied == account.id {
                    Image(systemName:"checkmark.circle.fill").resizable().scaledToFit().foregroundStyle(Theme.tint)
                }
            }
    }
    private var details: some View {
        DetailsButton(site:account.site,fills:!large) { model.path = [account.id] }
            .padding(.top,large ? 4 : 0)
    }
}

private struct DetailsButton: View {
    static let side: CGFloat = 60       // above the smallest size, with room for an unsteady touch
    let site: String, fills: Bool, action: () -> Void
    var body: some View {
        Button(action:action) {
            Image(systemName:"info.circle").font(.system(size:fills ? 24 : 34)).foregroundStyle(Theme.tint)
                .frame(minWidth:Self.side,maxWidth:Self.side,minHeight:Self.side,maxHeight:fills ? .infinity : Self.side)
        }
        .buttonStyle(RowStyle())
        .accessibilityLabel("Details for \(site)")
    }
}

// The whole area answers to a touch and shows it, also the empty parts.
private struct RowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.primary.opacity(0.1) : .clear)
            .contentShape(Rectangle())
            .hoverEffect(.highlight)
    }
}
