import SwiftUI

/// Prototype screen: take a Tandem pump from the iPhone by pairing, see that the watch holds it, give it back.
struct TandemPumpHandoffView: View {
    @ObservedObject var model: TandemPumpHandoffModel
    @State private var enteringCode = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tandem pump")
                    .font(.headline)
                Text("Prototype, not for use on a person. This watch reads the pump and sends it no insulin.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                content
                if let message = model.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("tandem_handoff_message")
                }
            }
            .padding(.horizontal, 4)
        }
        .sheet(isPresented: $enteringCode) {
            TandemPinPad { model.pair(code: $0) }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            Text("After you hand off the pump on your iPhone, this watch can take it by pairing with the pump's PIN.")
                .font(.footnote)
            Button("Take pump from iPhone") { model.takeFromPhone() }
                .accessibilityIdentifier("tandem_handoff_take")
        case .asking:
            ProgressView()
            Text("Asking your iPhone…")
                .font(.footnote)
        case .needsCode:
            codeEntry
        case .pairing:
            ProgressView()
            Text("Pairing with the pump…")
                .font(.footnote)
                .accessibilityIdentifier("tandem_handoff_pairing")
        case .holding:
            holding
        }
    }

    @ViewBuilder private var codeEntry: some View {
        Text(
            "Place your Mobi on the charging pad. Pick it up, wait a second, then double-press its button. You should hear two beeps. Then enter the pump's 6-digit PIN."
        )
        .font(.footnote)
        Button("Enter PIN") { enteringCode = true }
            .accessibilityIdentifier("tandem_handoff_enter_pin")
        Button("Cancel", role: .cancel) { model.cancel() }
            .accessibilityIdentifier("tandem_handoff_cancel")
    }

    @ViewBuilder private var holding: some View {
        Text(model.isConnected ? "This watch holds the pump." : "This watch holds the pump. Not connected right now.")
            .accessibilityIdentifier("tandem_handoff_holding")
        if let units = model.reservoirUnits {
            Text("Reservoir: \(Int(units.rounded())) U")
                .font(.footnote)
        }
        if let percent = model.batteryPercent {
            Text("Pump battery: \(percent)%")
                .font(.footnote)
        }
        if let lastSync = model.lastSync {
            Text("Last read: \(lastSync.formatted(date: .omitted, time: .shortened))")
                .font(.footnote)
        }
        Text(
            "While the watch holds the pump, Trio on your iPhone can't reach it. The pump keeps delivering from its own settings."
        )
        .font(.footnote)
        .foregroundStyle(.secondary)
        Button(model.isReading ? "Reading the pump…" : "Read pump") { model.readPump() }
            .disabled(model.isReading)
            .accessibilityIdentifier("tandem_handoff_read")
        Button("Give pump back") { model.giveBack() }
            .accessibilityIdentifier("tandem_handoff_give_back")
    }
}

/// A sheet of its own that does not scroll: on the scrolling page the pad's first row could sit under the clock,
/// where a tap does not land.
private struct TandemPinPad: View {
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
