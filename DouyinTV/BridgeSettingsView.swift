import SwiftUI

struct BridgeSettingsView: View {
    @Binding var address: String
    @Binding var code: String
    @Binding var autoplayNext: Bool
    let connect: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Run the guest bridge on a computer on the same network. Use the address and pairing code shown in its terminal.")
                    TextField("http://MacBook.local:8787", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Pairing code", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("Connect", action: connect).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || code.isEmpty)
                } header: { Text("Guest bridge") }
                Section {
                    Toggle("Play the next video automatically", isOn: $autoplayNext)
                    Text("The pairing code connects to your local bridge. You do not need a Douyin account.")
                }
                Button("Done") { dismiss() }
            }.navigationTitle("Connection settings")
        }
    }
}
