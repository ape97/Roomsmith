import SwiftUI

/// Holds what the bar of one editor pane shows. The editor publishes, only `KeyHintBar` observes, so a pressed key
/// never re-evaluates the editor itself.
@MainActor
@Observable
final class KeyHintModel {
    private(set) var state = KeyHintState()

    func publish(_ new: KeyHintState) {
        if new != state { state = new }
    }
}

/// The key-hint bar at the bottom of an editor pane: readouts on top, keycaps with short labels below.
/// Only its small button takes clicks (collapses the bar to a keyboard symbol and back, same setting as View > Key Hints);
/// everything else lets them through, so no parent may switch hit testing off. Must sit in an `.overlay` (its width must not reach the split-view minimum, see `SceneView`).
struct KeyHintBar: View {
    /// A line that stays visible even when the hints are switched off (walk values, move distance, typed length).
    struct Readout: Identifiable {
        let id: String
        let text: String
    }

    let state: KeyHintState
    var readouts: [Readout] = []
    @AppStorage(ViewKey.keyHints, store: AppDefaults.store) private var showHints = true

    var body: some View {
        let hints = showHints ? state.hints : []
        let hasButton = !state.hints.isEmpty
        if !hints.isEmpty || !readouts.isEmpty {
            VStack(spacing: 7) {
                ForEach(readouts) { r in
                    Text(r.text)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier(r.id)
                }
                if !hints.isEmpty {
                    // Wide: one row. Narrower: up to three rows, then fewer hints. Nothing is ever clipped.
                    ViewThatFits(in: .horizontal) {
                        ForEach(Array(KeyHint.layouts(hints).enumerated()), id: \.offset) { _, rows in
                            VStack(spacing: 6) {
                                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                    HStack(spacing: 14) {
                                        ForEach(row, id: \.label) { KeyHintItem(hint: $0, held: state.held) }
                                    }
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("keyHints")
                }
            }
            .padding(.leading, 14).padding(.trailing, hasButton ? 34 : 14).padding(.vertical, 8)
            .glassPanel(in: RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .contain)
            .allowsHitTesting(false)
            .overlay(alignment: .trailing) { if hasButton { toggle.padding(.trailing, 5) } }
        } else if hasButton {
            toggle.padding(3).glassPanel(in: Capsule())
        }
    }

    private var toggle: some View {
        Button { showHints.toggle() } label: {
            Image(systemName: showHints ? "chevron.down" : "keyboard")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: showHints ? 24 : 30, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(showHints ? "Collapse the key hints (⌥⌘/)" : "Show the key hints (⌥⌘/)")
        .accessibilityLabel(showHints ? "Collapse key hints" : "Show key hints")
        .accessibilityIdentifier("keyHints.toggle")
    }
}

private struct KeyHintItem: View {
    let hint: KeyHint
    let held: Set<HintKey>

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(hint.keys, id: \.self) { KeyCap(key: $0, lit: held.contains($0)) }
            }
            Text(hint.label).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.85))
        }
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(hint.keys.map(\.spoken).joined(separator: " ")): \(hint.label)")
    }
}

/// A keyboard key, or an outlined pill for a mouse or trackpad action. Lights up while the key is held.
private struct KeyCap: View {
    let key: HintKey
    let lit: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: key.isPointer ? 10 : 5)
        Group {
            if let symbol = key.symbol { Image(systemName: symbol) } else { Text(key.title ?? "") }
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(lit ? Color.white : Color.primary)
        .padding(.horizontal, key.isPointer ? 8 : 6)
        .frame(minWidth: 22, minHeight: 20)
        .background {
            if !key.isPointer {
                // The darker lower edge makes it read as a key.
                shape.fill(Color.primary.opacity(0.28)).offset(y: 1)
                shape.fill(Color(nsColor: .controlBackgroundColor))
                shape.fill(lit ? Color.accentColor : Color.primary.opacity(0.06))
            }
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(lit ? 0 : 0.22), lineWidth: 1))
    }
}
