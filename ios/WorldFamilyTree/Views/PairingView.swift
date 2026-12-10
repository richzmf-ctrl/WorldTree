import SwiftUI
import UIKit

/// Pairing: 1) enter the PC address shown on HQ → Mobile Devices, 2) compare the certificate fingerprint,
/// 3) enter the one-time 8-digit code. The token is stored in the Keychain; the certificate is pinned.
struct PairingView: View {
    @EnvironmentObject var state: AppState
    @State private var host = UserDefaults.standard.string(forKey: "hq.host") ?? ""
    @State private var port = "5780"
    @State private var fingerprint: String?
    @State private var confirmed = false
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Connect this iPhone to your WorldFamilyTree headquarters PC. Use your home Wi‑Fi or a private VPN (WireGuard / Tailscale). The PC must never be exposed to the public internet.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("1 · Headquarters address") {
                    TextField("192.168.1.20 or 100.x.y.z", text: $host)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Port", text: $port).keyboardType(.numberPad)
                    Button(busy && fingerprint == nil ? "Connecting…" : "Connect") { Task { await probe() } }
                        .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                }
                if let fp = fingerprint {
                    Section("2 · Verify certificate") {
                        Text("Compare with the fingerprint on the PC (WorldFamilyTree → Mobile Devices). Pair only if they match exactly.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(grouped(fp)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        Toggle("The fingerprint matches my PC", isOn: $confirmed)
                    }
                    if confirmed {
                        Section("3 · One-time pairing code") {
                            TextField("8-digit code", text: $code).keyboardType(.numberPad).font(.title2.monospacedDigit())
                            Button(busy ? "Pairing…" : "Pair this iPhone") { Task { await pair(fp) } }
                                .disabled(code.filter(\.isNumber).count != 8 || busy)
                        }
                    }
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
            }
            .navigationTitle("WorldFamilyTree")
        }
    }

    private func grouped(_ fp: String) -> String {
        stride(from: 0, to: fp.count, by: 2).map { i -> String in
            let s = fp.index(fp.startIndex, offsetBy: i)
            return String(fp[s..<fp.index(s, offsetBy: 2)])
        }.joined(separator: ":")
    }

    private func probe() async {
        busy = true; error = nil; fingerprint = nil; confirmed = false
        defer { busy = false }
        let h = host.trimmingCharacters(in: .whitespaces)
        if let fp = await APIClient.shared.probeFingerprint(host: h, port: Int(port) ?? 5780) {
            fingerprint = fp
        } else {
            error = "Could not reach \(h):\(port). Check that headquarters is running, the PC and iPhone are on the same network or VPN, and Local Network access is allowed for this app in iOS Settings."
        }
    }

    private func pair(_ fp: String) async {
        busy = true; error = nil
        defer { busy = false }
        do {
            let r = try await APIClient.shared.pair(code: code.filter(\.isNumber), fingerprint: fp, deviceName: UIDevice.current.name)
            state.didPair(r)
        } catch {
            APIClient.shared.pinnedFingerprint = nil
            self.error = error.localizedDescription
        }
    }
}
