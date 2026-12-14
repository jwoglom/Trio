import SwiftUI

/// A sheet of its own that does not scroll: on the scrolling page the pad's first row could sit under the clock,
/// where a tap does not land.
struct LoanPinPad: View {
    let submit: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""

    private static let codeLength = 6
    private static let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]

    var body: some View {
        VStack(spacing: 3) {
            Text(code.isEmpty ? "PIN" : code)
                .font(.headline.monospacedDigit())
                .accessibilityIdentifier("tandem_handoff_code")
            ForEach(Self.rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(row, id: \.self) { digit in
                        key(digit)
                    }
                }
            }
            HStack(spacing: 3) {
                Button {
                    if !code.isEmpty { code.removeLast() }
                } label: {
                    Image(systemName: "delete.left")
                }
                .buttonStyle(PadKeyStyle())
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("tandem_key_delete")
                key("0")
                Button("OK") {
                    submit(code)
                    dismiss()
                }
                .buttonStyle(PadKeyStyle())
                .disabled(code.count != Self.codeLength)
                .opacity(code.count == Self.codeLength ? 1 : 0.4)
                .accessibilityIdentifier("tandem_key_ok")
            }
        }
        .padding(.horizontal, 2)
    }

    private func key(_ digit: String) -> some View {
        Button(digit) {
            if code.count < Self.codeLength { code.append(digit) }
        }
        .buttonStyle(PadKeyStyle())
        .accessibilityIdentifier("tandem_key_\(digit)")
    }
}

private struct PadKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.monospacedDigit())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                Color.gray.opacity(configuration.isPressed ? 0.5 : 0.25),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(Rectangle())
    }
}
