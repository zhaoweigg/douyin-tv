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
                    Text("Open Douyin TV Companion on a Mac on the same network. Click its icon in the Mac's menu bar and enter the address and pairing code shown there.")
                    TextField("http://MacBook.local:8787", text: $address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Pairing code", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    Button("Connect", action: connect).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || code.isEmpty)
                } header: { Text("Douyin TV Companion") }
                Section {
                    Toggle("Play the next video automatically", isOn: $autoplayNext)
                    Text("The pairing code connects this Apple TV to your Mac. You do not need a Douyin account.")
                }
                Button("Done") { dismiss() }
            }.navigationTitle("Connection settings")
        }
    }
}
