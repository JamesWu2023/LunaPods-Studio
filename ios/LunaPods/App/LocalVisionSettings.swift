import SwiftUI

struct LocalVisionSettings: View {
    @ObservedObject var studio: TravelStudio
    @State private var address = ""
    @State private var key = ""
    @State private var pairingCode = ""
    @State private var replacingPairing = false
    @State private var status = ""
    @State private var checking = false

    var body: some View {
        Section {
            if let target = studio.localVisionTarget {
                LabeledContent("Workstation", value: target.authority)
                Button("Test connection") { test(target) }.disabled(checking)
                if !replacingPairing {
                    Button(LP.text("更新配对码", "Update pairing code")) {
                        status = ""
                        replacingPairing = true
                    }.disabled(checking)
                }
                Button("Remove workstation", role: .destructive) {
                    status = studio.removeLocalVision() ? "" : "Could not remove the pairing key."
                }.disabled(checking)
            }
            if studio.localVisionTarget == nil || replacingPairing {
                SecureField(LP.text("粘贴工作站配对码 (LP1)", "Paste workstation pairing code (LP1)"), text: $pairingCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(LP.text("验证并配对", "Verify and pair"), action: pairWithCode)
                    .disabled(checking || LocalVisionClient.publicTarget(pairingCode) == nil)
                if replacingPairing {
                    Button(LP.text("取消", "Cancel")) {
                        replacingPairing = false
                        pairingCode = ""
                        status = ""
                    }.disabled(checking)
                }
            }
            if studio.localVisionTarget == nil {
                DisclosureGroup(LP.text("手动配置 Tailscale DNS", "Manual Tailscale DNS setup")) {
                    TextField("https://your-pc.example.ts.net", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Workstation pairing key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Pair workstation") {
                        if studio.storeLocalVision(address: address, token: key), let target = studio.localVisionTarget {
                            key = ""
                            test(target)
                        } else { status = "Check the Tailscale HTTPS address and pairing key." }
                    }.disabled(LocalVisionClient.origin(address) == nil || key.isEmpty)
                }
            }
            if !status.isEmpty { Text(status).font(.footnote) }
        } header: { Text(LP.text("Windows 工作站", "Windows workstation")) } footer: {
            Text(LP.text("使用 Tailscale 时，先连上同一网络，再粘贴 Windows 上的 LP1 配对码。语音请求可以向配对的工作站发送文字和一帧取景画面。", "For Tailscale, connect to the same tailnet and paste the LP1 code from Windows. Voice requests can send the transcript and one preview frame to the paired workstation."))
        }
        .onAppear { address = studio.localVisionAddress }
    }

    private func pairWithCode() {
        let code = pairingCode
        guard let target = LocalVisionClient.publicTarget(code) else { return }
        checking = true
        status = "Verifying your workstation…"
        Task {
            defer { checking = false }
            guard (try? await target.health()) == true else {
                status = "Could not verify the workstation. Check the pairing code and network connection."
                return
            }
            guard studio.storePublicVision(code) else {
                status = "Could not save the pairing on this iPhone."
                return
            }
            pairingCode = ""
            replacingPairing = false
            status = LP.text("工作站已连接。", "Workstation connected.")
        }
    }

    private func test(_ target: LocalVisionClient.Target) {
        checking = true
        status = "Checking workstation…"
        Task {
            let ready = (try? await target.health()) == true
            status = ready ? LP.text("工作站已连接。", "Workstation connected.") : "Could not verify the workstation. Check the network connection and pairing."
            checking = false
        }
    }
}
