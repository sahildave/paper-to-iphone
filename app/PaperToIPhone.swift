import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI

struct Status: Decodable {
    var link: String
    var phones: Int
    var frame: String?
}

@MainActor @Observable
final class Preview {
    private(set) var isOn = false
    private(set) var status: Status?
    private(set) var failure: String?
    private(set) var qrCode: NSImage?
    private(set) var frameImage: NSImage?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private let downloads: URL
    @ObservationIgnored private let paperWindow: @MainActor () -> CGRect?
    @ObservationIgnored private let mouseLocation: @MainActor () -> CGPoint
    @ObservationIgnored private let pressExport: @MainActor () -> Void
    @ObservationIgnored private var clickMonitor: Any?
    @ObservationIgnored private var pendingClick: Task<Void, Never>?
    @ObservationIgnored private var exporting: Task<Void, Never>?
    @ObservationIgnored private var lastSent: (name: String, png: Data)?
    static let folder = URL.homeDirectory.appending(path: "paper-mirror")
    private static let paper = "com.todesktop.2601167vjw8xe"
    private static let toolbarHeight: CGFloat = 40
    private static let downloadsProblem = "Allow Downloads access in System Settings"

    init(
        downloads: URL = .downloadsDirectory,
        paperWindow: @escaping @MainActor () -> CGRect? = Preview.frontPaperWindow,
        mouseLocation: @escaping @MainActor () -> CGPoint = { NSEvent.mouseLocation },
        pressExport: @escaping @MainActor () -> Void = Preview.pressExportInPaper
    ) {
        self.downloads = downloads
        self.paperWindow = paperWindow
        self.mouseLocation = mouseLocation
        self.pressExport = pressExport
        start()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    var symbol: String {
        guard isOn else { return "iphone.slash" }
        return isPhoneConnected ? "iphone.radiowaves.left.and.right" : "iphone"
    }

    var isPhoneConnected: Bool { (status?.phones ?? 0) > 0 }

    func start() {
        guard process == nil else { return }
        failure = nil
        let bundled = Bundle.main.path(forAuxiliaryExecutable: "node")
        let candidates = [bundled].compactMap(\.self) + [NSHomeDirectory() + "/.local/bin/node", "/opt/homebrew/bin/node", "/usr/local/bin/node"]
        guard let node = candidates.first(where: FileManager.default.isExecutableFile),
              let script = Bundle.main.path(forResource: "paper-to-iphone", ofType: "mjs")
        else {
            failure = "Node.js wasn’t found"
            return
        }
        let process = Process()
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(filePath: node)
        process.arguments = [script]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        do {
            try process.run()
        } catch {
            failure = error.localizedDescription
            return
        }
        self.process = process
        self.input = input.fileHandleForWriting
        isOn = true
        CGRequestPostEventAccess()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            MainActor.assumeIsolated { self?.clicked() }
        }
        Task {
            let lines = output.fileHandleForReading.bytes.lines
            do {
                for try await line in lines {
                    guard self.process === process else { return }
                    if let status = try? JSONDecoder().decode(Status.self, from: Data(line.utf8)) { show(status) }
                }
            } catch {}
            guard self.process === process else { return }
            let message = String(decoding: errors.fileHandleForReading.availableData, as: UTF8.self)
            stop()
            failure = message.split(separator: "\n").first.map(String.init) ?? "Stopped unexpectedly"
        }
    }

    func stop() {
        pendingClick?.cancel()
        exporting?.cancel()
        clickMonitor.map(NSEvent.removeMonitor)
        clickMonitor = nil
        lastSent = nil
        process?.terminate()
        process = nil
        input = nil
        status = nil
        frameImage = nil
        isOn = false
        failure = nil
    }

    func clicked() {
        guard isPhoneConnected, isOnCanvas(mouseLocation()) else { return }
        pendingClick?.cancel()
        pendingClick = Task {
            try? await Task.sleep(for: .milliseconds(350))
            await exporting?.value
            guard !Task.isCancelled, paperWindow() != nil else { return }
            exporting = Task { await export() }
        }
    }

    private func isOnCanvas(_ mouse: CGPoint) -> Bool {
        guard let window = paperWindow(), let screen = NSScreen.screens.first else { return false }
        let canvas = CGRect(x: window.minX + 280, y: window.minY + Self.toolbarHeight, width: window.width - 560, height: window.height - Self.toolbarHeight)
        return canvas.contains(CGPoint(x: mouse.x, y: screen.frame.maxY - mouse.y))
    }

    static func frontPaperWindow() -> CGRect? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == paper else { return nil }
        return frontWindow(of: app.processIdentifier)
    }

    static func frontWindow(of process: pid_t) -> CGRect? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        return windows?.lazy
            .filter { $0[kCGWindowOwnerPID as String] as? pid_t == process && $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
            .first { $0.height > toolbarHeight }
    }

    private static func pressExportInPaper() {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == paper else { return }
        for isDown in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: 14, keyDown: isDown)
            event?.flags = [.maskCommand, .maskShift]
            event?.postToPid(app.processIdentifier)
        }
    }

    private func export() async {
        do {
            let before = try pngNames()
            pressExport()
            var found: [String: Data] = [:]
            var quietPolls = 0
            for _ in 0..<40 where quietPolls < 5 {
                try await Task.sleep(for: .milliseconds(100))
                var next: [String: Data] = [:]
                for name in try pngNames().subtracting(before) { next[name] = exportedPNG(name) }
                quietPolls = next.isEmpty || next != found ? 0 : quietPolls + 1
                found = next
            }
            if found.count == 1, let (name, png) = found.first, isPhoneFrame(png, named: name), png != lastSent?.png {
                try send(name, png)
            } else {
                if let lastSent, found.values.contains(lastSent.png) { try show(lastSent.name) }
                for name in found.keys {
                    try FileManager.default.trashItem(at: downloads.appending(path: name), resultingItemURL: nil)
                }
            }
        } catch is CancellationError {
        } catch CocoaError.fileReadNoPermission {
            failure = Self.downloadsProblem
        } catch {
            failure = error.localizedDescription
        }
    }

    private func pngNames() throws -> Set<String> {
        let names = try FileManager.default.contentsOfDirectory(atPath: downloads.path(percentEncoded: false))
        if failure == Self.downloadsProblem { failure = nil }
        return Set(names.filter { $0.hasSuffix(".png") })
    }

    private func exportedPNG(_ name: String) -> Data? {
        let file = downloads.appending(path: name)
        guard getxattr(file.path(percentEncoded: false), "com.apple.quarantine", nil, 0, 0, 0) < 0,
              let data = try? Data(contentsOf: file),
              data.suffix(8).elementsEqual([0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
        else { return nil }
        return data
    }

    private func isPhoneFrame(_ png: Data, named name: String) -> Bool {
        guard let image = NSBitmapImageRep(data: png) else { return false }
        let width = Double(image.pixelsWide)
        let scales: [Double] = name.firstMatch(of: /@([123])x( \(\d+\))?\.png$/).flatMap { Double($0.1) }.map { [$0] } ?? [1, 2, 3]
        return scales.contains { (320...500).contains(width / $0) } && Double(image.pixelsHigh) / width >= 1.5
    }

    private func send(_ exported: String, _ png: Data) throws {
        let time = Date.now.formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
            timeZone: .current, calendar: .init(identifier: .gregorian)
        ))
        let frame = exported.replacing(/(@\dx)?( \(\d+\))?\.png$/, with: "")
        let name = "\(time) \(frame).png"
        let copy = Self.folder.appending(path: name)
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.moveItem(at: downloads.appending(path: exported), to: copy)
        try show(name)
        lastSent = (name, png)
        failure = nil
        try removeOldFrames()
    }

    private func show(_ name: String) throws {
        try input?.write(contentsOf: Data("\(name)\n".utf8))
    }

    private func removeOldFrames() throws {
        let copies = try FileManager.default.contentsOfDirectory(atPath: Self.folder.path())
            .filter { $0.wholeMatch(of: /\d{4}-\d\d-\d\d \d\d\.\d\d\.\d\d( .*)?\.png/) != nil }
            .sorted()
        for name in copies.dropLast(30) {
            try FileManager.default.removeItem(at: Self.folder.appending(path: name))
        }
    }

    private func show(_ next: Status) {
        if next.link != status?.link { qrCode = Self.makeQRCode(next.link) }
        if next.frame != status?.frame {
            frameImage = next.frame.flatMap { NSImage(contentsOf: Self.folder.appending(path: $0)) }
        }
        status = next
    }

    private static func makeQRCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let image = filter.outputImage,
              let pixels = CIContext().createCGImage(image, from: image.extent)
        else { return nil }
        return NSImage(cgImage: pixels, size: image.extent.size)
    }
}

struct Panel: View {
    let preview: Preview
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text("Paper to iPhone").font(.headline)
                Spacer()
                Menu {
                    Toggle("Open at Login", isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
                    Button("Show Recent Frames") {
                        NSWorkspace.shared.open(Preview.folder)
                    }
                    Divider()
                    Button("Quit Paper to iPhone") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("More")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                Toggle("Paper to iPhone", isOn: Binding(
                    get: { preview.isOn }, set: { $0 ? preview.start() : preview.stop() }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
            }
            if let problem = preview.failure {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if preview.isOn {
                if preview.isPhoneConnected { FrameStage(preview: preview) } else { PairingStage(qrCode: preview.qrCode) }
            }
        }
        .padding(16)
        .frame(width: 256)
    }

    private func setOpensAtLogin(_ enabled: Bool) {
        try? enabled ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        opensAtLogin = SMAppService.mainApp.status == .enabled
    }
}

struct PairingStage: View {
    let qrCode: NSImage?

    var body: some View {
        Group {
            if let qrCode {
                Image(nsImage: qrCode)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: qrCode.size.width * 4, height: qrCode.size.height * 4)
                    .padding(8)
                    .background(.white, in: .rect(cornerRadius: 12))
                    .accessibilityLabel("Scan with your iPhone")
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct FrameStage: View {
    let preview: Preview

    var body: some View {
        VStack(spacing: 12) {
            if let image = preview.frameImage {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.separator) }
                    .frame(height: 220)
                    .accessibilityLabel("Frame on your iPhone")
            }
            Text("Click a frame in Paper").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

@main
struct PaperToIPhone: App {
    @State private var preview = Preview()

    var body: some Scene {
        MenuBarExtra("Paper to iPhone", systemImage: preview.symbol) { Panel(preview: preview) }
            .menuBarExtraStyle(.window)
    }
}
