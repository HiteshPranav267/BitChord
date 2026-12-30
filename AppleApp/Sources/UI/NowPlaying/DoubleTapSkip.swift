import SwiftUI

/// Double-tap the left or right half of the cover to go back or forward ten
/// seconds, as video players do.
struct DoubleTapSkip: ViewModifier {
    var enabled: Bool
    @Environment(PlaybackController.self) private var controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Direction?
    @State private var taps = 0

    private enum Direction { case back, forward }

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    // Behind nothing and drawn as nothing: a single tap, a swipe
                    // and the video card's own controls all pass through.
                    Color.clear
                        .overlay(alignment: shown == .back ? .leading : .trailing) {
                            if let shown {
                                badge(shown)
                                    .frame(width: geo.size.width / 2)
                                    .transition(.opacity)
                            }
                        }
                }
                .allowsHitTesting(false)
            }
            .simultaneousGesture(
                SpatialTapGesture(count: 2).onEnded { tap in
                    skip(tap.location.x < width / 2 ? .back : .forward)
                },
                isEnabled: enabled && controller.current != nil
            )
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .accessibilityAction(named: Text("Back 10 Seconds")) { skip(.back) }
            .accessibilityAction(named: Text("Forward 10 Seconds")) { skip(.forward) }
            .task(id: taps) {
                guard shown != nil else { return }
                do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                withAnimation(.easeOut(duration: 0.25)) { shown = nil }
            }
    }

    @State private var width: CGFloat = 1

    private func skip(_ direction: Direction) {
        controller.skip(by: direction == .back ? -PlaybackController.skipInterval : PlaybackController.skipInterval)
        Haptics.play(.tap)
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.1)) { shown = direction }
        taps += 1
    }

    private func badge(_ direction: Direction) -> some View {
        Image(systemName: direction == .back ? "gobackward.10" : "goforward.10")
            .font(.system(size: 34, weight: .semibold))
            .foregroundStyle(.white)
            .padding(18)
            .background(.black.opacity(0.45), in: .circle)
            .accessibilityHidden(true)
            .frame(maxHeight: .infinity)
    }
}
