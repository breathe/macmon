import AppKit
import SwiftUI
import Kit

@Observable
final class ClockPortalModel {
    var clocks: [Clock_t] = []
}

// Dashboard tile: the clocks the popup shows, in its order.
public class Portal: SwiftUIPortal {
    private let model = ClockPortalModel()

    public override func makeView() -> AnyView {
        AnyView(ClockPortalView(model: self.model))
    }

    public func callback(_ list: [Clock_t]) {
        self.model.clocks = list.sorted { $0.popupIndex < $1.popupIndex }.filter(\.popupState)
    }
}

struct ClockPortalView: View {
    let model: ClockPortalModel

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                ForEach(Array(self.model.clocks.enumerated()), id: \.element.id) { index, clock in
                    if index > 0 { Divider() }
                    ClockRow(clock: clock)
                }
            }
            .padding(6)
        }
        .scrollIndicators(.never)
        .background(RoundedRectangle(cornerRadius: Constants.Popup.radius).fill(.quinary))
    }
}
