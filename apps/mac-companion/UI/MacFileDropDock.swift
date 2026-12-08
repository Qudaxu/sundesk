import AppKit
import SunDeckCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class MacFileDropDockModel: ObservableObject {
    enum Mode: Equatable {
        case collapsed
        case expanded
        case dragging
    }

    @Published var mode: Mode = .collapsed
    @Published var outgoingFiles: [OutgoingFileTransferRecord] = []
    @Published var inlineNotice: (text: String, isError: Bool)?
    @Published var isProBlocked = false
}

@MainActor
final class MacFileDropDockController: NSObject {
    private static let verticalRatioKey = "SunDeckMacFileDropDockTopRatio"

    private let model = MacFileDropDockModel()
    private var panel: MacFileDropPanel?
    private var hostingView: NSHostingView<MacFileDropDockView>?
    private var hoverWorkItem: DispatchWorkItem?
    private var collapseWorkItem: DispatchWorkItem?
    private var noticeWorkItem: DispatchWorkItem?

    private var isEnabled = true
    private var hasConnectedClient = false
    private var isDraggingInside = false
    private var isChoosingFiles = false

    private let onSendFiles: ([URL]) -> Void
    private let onChooseFiles: () -> Void
    private let onCancelTransfer: (String) -> Void

    init(
        onSendFiles: @escaping ([URL]) -> Void,
        onChooseFiles: @escaping () -> Void,
        onCancelTransfer: @escaping (String) -> Void
    ) {
        self.onSendFiles = onSendFiles
        self.onChooseFiles = onChooseFiles
        self.onCancelTransfer = onCancelTransfer
        super.init()
    }

    func update(syncState: SyncServerSnapshot, licenseState: LicenseStatusSnapshot) {
        hasConnectedClient = syncState.connectedClientCount > 0
        model.outgoingFiles = syncState.outgoingFiles
        model.isProBlocked = !licenseState.entitlements.fileDownload

        let activeTransfer = syncState.outgoingFiles.first {
            $0.phase == .hashing || $0.phase == .offered || $0.phase == .streaming
        }
        if activeTransfer != nil && model.mode == .collapsed && hasConnectedClient && isEnabled {
            model.mode = .expanded
            scheduleCollapseIfIdle(delay: 2.5)
        }

        if let latest = syncState.outgoingFiles.first, latest.phase == .completed {
            // Brief toast when a newly completed item finishes
            if Date().timeIntervalSince(latest.createdAt) < 15 && model.inlineNotice == nil {
                showInlineNotice(
                    SunDeckL10n.t("Sent \"\(latest.fileName)\"", zh: "已发送「\(latest.fileName)」"),
                    isError: false,
                    duration: 3.0
                )
            }
        }

        syncVisibility()
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        syncVisibility()
    }

    func showNotice(_ text: String, isError: Bool) {
        if hasConnectedClient && isEnabled {
            model.mode = .expanded
            syncVisibility()
            layoutPanel()
        }
        showInlineNotice(text, isError: isError, duration: 3.5)
    }

    func shutdown() {
        hoverWorkItem?.cancel()
        collapseWorkItem?.cancel()
        noticeWorkItem?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }

    private func syncVisibility() {
        let shouldShow = isEnabled && hasConnectedClient
        if !shouldShow {
            hoverWorkItem?.cancel()
            collapseWorkItem?.cancel()
            model.mode = .collapsed
            panel?.orderOut(nil)
            return
        }

        ensurePanel()
        layoutPanel()
        panel?.orderFrontRegardless()
    }

    private func ensurePanel() {
        if panel != nil { return }
        let contentView = MacFileDropDockView(
            model: model,
            onChooseFiles: { [weak self] in
                guard let self else { return }
                self.isChoosingFiles = true
                self.collapseWorkItem?.cancel()
                self.onChooseFiles()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    self?.isChoosingFiles = false
                }
            },
            onCancelTransfer: { [weak self] id in
                self?.onCancelTransfer(id)
            },
            onToggleExpand: { [weak self] in
                guard let self else { return }
                self.hoverWorkItem?.cancel()
                self.collapseWorkItem?.cancel()
                self.model.mode = (self.model.mode == .collapsed) ? .expanded : .collapsed
                self.layoutPanel()
            },
            onHoverChanged: { [weak self] hovering in
                self?.handleHoverChanged(hovering)
            },
            onVerticalDragDelta: { [weak self] deltaY in
                self?.adjustVerticalRatio(deltaScreenY: deltaY)
            }
        )

        let hosting = NSHostingView(rootView: contentView)
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let container = MacFileDropContainerView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        container.onDragActiveChanged = { [weak self] active in
            self?.handleDragActiveChanged(active)
        }
        container.onFilesDropped = { [weak self] urls in
            self?.handleDroppedURLs(urls)
        }
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        let dropPanel = MacFileDropPanel(
            contentRect: NSRect(x: 0, y: 0, width: 12, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        dropPanel.level = .floating
        dropPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        dropPanel.isFloatingPanel = true
        dropPanel.hidesOnDeactivate = false
        dropPanel.isOpaque = false
        dropPanel.backgroundColor = .clear
        dropPanel.hasShadow = false
        dropPanel.ignoresMouseEvents = false
        dropPanel.contentView = container

        self.hostingView = hosting
        self.panel = dropPanel
    }

    private func handleHoverChanged(_ hovering: Bool) {
        guard !isDraggingInside, !isChoosingFiles else { return }
        if hovering {
            collapseWorkItem?.cancel()
            if model.mode == .collapsed {
                hoverWorkItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.model.mode == .collapsed else { return }
                    self.model.mode = .expanded
                    self.layoutPanel()
                }
                hoverWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
            }
        } else {
            hoverWorkItem?.cancel()
            scheduleCollapseIfIdle(delay: 0.8)
        }
    }

    private func handleDragActiveChanged(_ active: Bool) {
        isDraggingInside = active
        hoverWorkItem?.cancel()
        collapseWorkItem?.cancel()
        if active {
            model.mode = .dragging
            layoutPanel()
        } else {
            model.mode = .expanded
            layoutPanel()
            scheduleCollapseIfIdle(delay: 1.0)
        }
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        isDraggingInside = false
        var validFiles: [URL] = []
        var sawDirectory = false

        let fm = FileManager.default
        for url in urls {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                if isDir.boolValue {
                    sawDirectory = true
                } else {
                    validFiles.append(url)
                }
            }
        }

        if sawDirectory {
            showInlineNotice(
                SunDeckL10n.t(
                    "Folders aren't supported yet — zip the folder first.",
                    zh: "暂不支持文件夹，请先压缩为 ZIP 后发送"
                ),
                isError: true,
                duration: 3.5
            )
        }
        if !validFiles.isEmpty {
            model.mode = .expanded
            layoutPanel()
            onSendFiles(validFiles)
            scheduleCollapseIfIdle(delay: 3.0)
        } else if sawDirectory {
            model.mode = .expanded
            layoutPanel()
            scheduleCollapseIfIdle(delay: 3.0)
        } else {
            model.mode = .collapsed
            layoutPanel()
        }
    }

    private func scheduleCollapseIfIdle(delay: TimeInterval) {
        collapseWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.isDraggingInside, !self.isChoosingFiles else { return }
            let hasActive = self.model.outgoingFiles.contains {
                $0.phase == .hashing || $0.phase == .offered || $0.phase == .streaming
            }
            if !hasActive && self.model.inlineNotice == nil {
                self.model.mode = .collapsed
                self.layoutPanel()
            }
        }
        collapseWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func showInlineNotice(_ text: String, isError: Bool, duration: TimeInterval) {
        noticeWorkItem?.cancel()
        model.inlineNotice = (text, isError)
        layoutPanel()
        let work = DispatchWorkItem { [weak self] in
            self?.model.inlineNotice = nil
            self?.scheduleCollapseIfIdle(delay: 0.8)
        }
        noticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    private func savedTopRatio() -> CGFloat {
        let stored = UserDefaults.standard.double(forKey: Self.verticalRatioKey)
        if stored >= 0.52 && stored <= 0.85 {
            return CGFloat(stored)
        }
        return 0.70
    }

    private func adjustVerticalRatio(deltaScreenY: CGFloat) {
        guard let screen = panel?.screen ?? NSScreen.main else { return }
        let height = max(1, screen.frame.height)
        // AppKit Y increases upward, so moving down decreases origin.y and increases topRatio.
        let current = savedTopRatio()
        let next = min(0.85, max(0.55, current - (deltaScreenY / height)))
        UserDefaults.standard.set(Double(next), forKey: Self.verticalRatioKey)
        layoutPanel()
    }

    private func layoutPanel() {
        guard let panel else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let frame = screen?.frame else { return }

        let size: CGSize
        let rightInset: CGFloat
        switch model.mode {
        case .collapsed:
            size = CGSize(width: 12, height: 52)
            rightInset = 0
        case .expanded, .dragging:
            let hasActive = model.outgoingFiles.contains {
                $0.phase == .hashing || $0.phase == .offered || $0.phase == .streaming
            }
            let extraHeight: CGFloat = (hasActive ? 42 : 0) + (model.inlineNotice != nil ? 28 : 0)
            size = CGSize(width: 244, height: 100 + extraHeight)
            rightInset = 12
        }

        let topRatio = savedTopRatio()
        let targetTopY = frame.maxY - (frame.height * topRatio)
        let clampedOriginY = min(
            frame.maxY - size.height - 40,
            max(frame.minY + 16, targetTopY - size.height)
        )
        let originX = frame.maxX - size.width - rightInset

        panel.setFrame(NSRect(x: originX, y: clampedOriginY, width: size.width, height: size.height), display: true)
    }
}

private final class MacFileDropPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class MacFileDropContainerView: NSView {
    var onDragActiveChanged: ((Bool) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return [] }
        onDragActiveChanged?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragActiveChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onDragActiveChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractFileURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private func extractFileURLs(from info: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL]) ?? []
    }
}

private struct MacFileDropDockView: View {
    @ObservedObject var model: MacFileDropDockModel
    let onChooseFiles: () -> Void
    let onCancelTransfer: (String) -> Void
    let onToggleExpand: () -> Void
    let onHoverChanged: (Bool) -> Void
    let onVerticalDragDelta: (CGFloat) -> Void

    @State private var lastDragY: CGFloat?

    var body: some View {
        Group {
            if model.mode == .collapsed {
                ZStack(alignment: .trailing) {
                    Color.clear.frame(width: 12, height: 52)
                    Capsule()
                        .fill(Color.white.opacity(0.75))
                        .overlay(
                            Capsule()
                                .stroke(Color.black.opacity(0.28), lineWidth: 1)
                        )
                        .frame(width: 5, height: 44)
                        .opacity(0.42)
                }
                .contentShape(Rectangle())
                .onTapGesture { onToggleExpand() }
                .gesture(
                    DragGesture(minimumDistance: 4, coordinateSpace: .global)
                        .onChanged { value in
                            let currentY = NSEvent.mouseLocation.y
                            if let prev = lastDragY {
                                onVerticalDragDelta(currentY - prev)
                            }
                            lastDragY = currentY
                            _ = value
                        }
                        .onEnded { _ in
                            lastDragY = nil
                        }
                )
            } else {
                expandedCard
            }
        }
        .onHover { hovering in
            onHoverChanged(hovering)
        }
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.doc")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(model.mode == .dragging ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.mode == .dragging
                         ? SunDeckL10n.t("Drop to Send to Windows", zh: "松手发送到 Windows")
                         : SunDeckL10n.t("Send Files to Windows", zh: "发送文件到 Windows"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(model.isProBlocked
                         ? SunDeckL10n.t("Trial ended — activate license to send files", zh: "试用已到期，激活授权后发送文件")
                         : SunDeckL10n.t("Drop Mac files here or choose files", zh: "将 Mac 文件拖到此处，或点选文件"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: onChooseFiles) {
                    Text(SunDeckL10n.t("Choose", zh: "选择"))
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(model.isProBlocked)
            }

            if let active = model.outgoingFiles.first(where: {
                $0.phase == .hashing || $0.phase == .offered || $0.phase == .streaming
            }) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(active.fileName)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(Int((active.progressFraction * 100).rounded()))%")
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Button {
                            onCancelTransfer(active.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    ProgressView(value: active.progressFraction)
                        .progressViewStyle(.linear)
                }
            }

            if let notice = model.inlineNotice {
                Text(notice.text)
                    .font(.system(size: 11))
                    .foregroundStyle(notice.isError ? Color.orange : Color.green)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .frame(width: 244, alignment: .leading)
        .background(
            MacDockHUDMaterialView()
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(
                    model.mode == .dragging ? Color.accentColor.opacity(0.7) : Color.primary.opacity(0.14),
                    lineWidth: model.mode == .dragging ? 1.5 : 1
                )
        )
        .shadow(color: Color.black.opacity(0.18), radius: 12, x: 0, y: 4)
    }
}

private struct MacDockHUDMaterialView: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .hudWindow
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}
