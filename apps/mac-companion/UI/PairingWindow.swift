import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import SunDeckCore
import SwiftUI

@MainActor
final class PairingWindowController {
    private var window: NSWindow?

    func show(model: SunDeckCompanionModel, delegate: SunDeckAppDelegate) {
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = PairingWindowView(model: model, delegate: delegate)
        let hosting = NSHostingController(rootView: rootView)
        let win = NSWindow(contentViewController: hosting)
        win.title = "配对控制端设备 — SunDeck"
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.setContentSize(NSSize(width: 520, height: 640))
        win.center()
        win.isReleasedWhenClosed = false
        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
        window = nil
    }
}

private struct PairingWindowView: View {
    @ObservedObject var model: SunDeckCompanionModel
    let delegate: SunDeckAppDelegate

    @State private var selectedCandidateId: String = ""
    @State private var customPortText: String = ""
    @State private var copiedFeedback: String?
    @State private var now = Date()

    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    var body: some View {
        let sync = model.syncState
        let candidates = sync.candidateAddresses
        let selectedAddress = candidates.first(where: { $0.id == selectedCandidateId }) ?? candidates.first
        let pairingURI = selectedAddress.flatMap { candidate in
            sync.activePin.map { pin in
                NetworkAddressDiscovery.buildPairingURI(
                    host: candidate.address,
                    port: sync.listenPort,
                    pin: pin,
                    certSHA256: sync.certSHA256
                )
            }
        }

        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection(sync: sync)

                if let conflict = sync.portConflictError {
                    portConflictBanner(conflict: conflict, currentPort: sync.listenPort)
                }

                pinSection(sync: sync)

                if !candidates.isEmpty {
                    addressAndQRSection(
                        candidates: candidates,
                        selected: selectedAddress,
                        pairingURI: pairingURI,
                        sync: sync
                    )
                } else {
                    Text("未检测到可用的非回环网卡地址（请检查 Tailscale / Wi-Fi / 以太网连接）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                fingerprintSection(certSHA256: sync.certSHA256)
                portSection(sync: sync)
                pairedDevicesSection(clients: sync.pairedClients)
            }
            .padding(20)
        }
        .frame(width: 520, height: 640)
        .onAppear {
            if sync.activePin == nil {
                delegate.refreshPairingPin()
            }
            if selectedCandidateId.isEmpty, let first = candidates.first {
                selectedCandidateId = first.id
            }
            if customPortText.isEmpty {
                customPortText = String(sync.listenPort)
            }
        }
        .onReceive(timer) { tick in
            now = tick
        }
    }

    @ViewBuilder
    private func headerSection(sync: SyncServerSnapshot) -> some View {
        HStack(spacing: 12) {
            Image(systemName: sync.isListening ? "lock.shield.fill" : "exclamationmark.triangle.fill")
                .font(.title2)
                .foregroundStyle(sync.isListening ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("跨设备安全配对 (TLS 1.2+)")
                    .font(.headline)
                Text(sync.isListening
                     ? "同步服务监听中 [::]:\(sync.listenPort) · 在线设备 \(sync.connectedClientCount)"
                     : "同步服务未监听")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private func portConflictBanner(conflict: String, currentPort: UInt16) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("⚠️ 端口冲突：\(conflict)")
                .font(.caption)
                .foregroundStyle(.red)
            Button("一键切换到备用端口 \(SyncProtocolConstants.fallbackPort)") {
                customPortText = String(SyncProtocolConstants.fallbackPort)
                delegate.changeSyncPort(SyncProtocolConstants.fallbackPort)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08))
        .cornerRadius(8)
    }

    @ViewBuilder
    private func pinSection(sync: SyncServerSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("6 位一次性配对 PIN")
                    .font(.subheadline.bold())
                Spacer()
                Button("刷新 PIN") {
                    delegate.refreshPairingPin()
                }
                .controlSize(.small)
            }

            if let lockedUntil = sync.pairingLockedUntil, lockedUntil > now {
                let sec = max(1, Int(lockedUntil.timeIntervalSince(now)))
                Text("连续输错次数过多，已锁定配对接口（剩余 \(sec) 秒）")
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if let pin = sync.activePin, let exp = sync.pinExpiresAt, exp > now {
                let remaining = max(0, Int(exp.timeIntervalSince(now)))
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(pin)
                        .font(.system(size: 32, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    Text("有效期剩余 \(remaining / 60):\(String(format: "%02d", remaining % 60))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack {
                    Text("PIN 已过期或已使用")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("生成新 PIN") {
                        delegate.refreshPairingPin()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    @ViewBuilder
    private func addressAndQRSection(
        candidates: [CandidateNetworkAddress],
        selected: CandidateNetworkAddress?,
        pairingURI: String?,
        sync: SyncServerSnapshot
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("连接地址与一键配对串")
                .font(.subheadline.bold())

            Picker("选择推荐网卡", selection: $selectedCandidateId) {
                ForEach(candidates) { addr in
                    Text("\(addr.kind.displayLabel): \(addr.address) (\(addr.interfaceName))")
                        .tag(addr.id)
                }
            }
            .labelsHidden()

            if let pairingURI {
                HStack(alignment: .top, spacing: 14) {
                    if let qrImage = makeQRCode(from: pairingURI) {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 128, height: 128)
                            .background(Color.white)
                            .cornerRadius(6)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text(pairingURI)
                            .font(.system(size: 11, design: .monospaced))
                            .lineLimit(4)
                            .textSelection(.enabled)
                        HStack(spacing: 8) {
                            Button("复制配对串") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(pairingURI, forType: .string)
                                copiedFeedback = "已复制配对串"
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)

                            if let selected {
                                Button("仅复制地址") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString("\(selected.formattedHost):\(sync.listenPort)", forType: .string)
                                    copiedFeedback = "已复制地址"
                                }
                                .controlSize(.small)
                            }
                        }
                        if let copiedFeedback {
                            Text(copiedFeedback)
                                .font(.caption2)
                                .foregroundStyle(.green)
                        }
                    }
                }
            } else {
                Text("请先生成 6 位 PIN 以构建配对串和二维码。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    @ViewBuilder
    private func fingerprintSection(certSHA256: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("TLS 证书指纹 (cert_sha256)")
                    .font(.subheadline.bold())
                Spacer()
                Button("复制指纹") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(certSHA256, forType: .string)
                    copiedFeedback = "已复制证书指纹"
                }
                .controlSize(.small)
            }
            Text(certSHA256)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    @ViewBuilder
    private func portSection(sync: SyncServerSnapshot) -> some View {
        HStack(spacing: 8) {
            Text("同步服务端口:")
                .font(.caption)
            TextField("48100", text: $customPortText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 84)
            Button("应用端口") {
                if let p = UInt16(customPortText.trimmingCharacters(in: .whitespaces)), p > 0 {
                    delegate.changeSyncPort(p)
                }
            }
            .controlSize(.small)
            Spacer()
            Text("默认 \(SyncProtocolConstants.defaultPort)（避开 Sunshine 端口段）")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func pairedDevicesSection(clients: [PairedClientSummary]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已配对设备 (\(clients.count))")
                .font(.subheadline.bold())
            if clients.isEmpty {
                Text("暂无已配对控制端设备。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(clients) { client in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(client.clientName) (\(client.clientOS.rawValue))")
                                .font(.callout)
                            Text("ID: \(client.id)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("撤销", role: .destructive) {
                            delegate.revokePairedClient(clientId: client.id)
                        }
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor))
        .cornerRadius(10)
    }

    private func makeQRCode(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 6, y: 6))
        let rep = NSCIImageRep(ciImage: scaled)
        let nsImage = NSImage(size: rep.size)
        nsImage.addRepresentation(rep)
        return nsImage
    }
}
