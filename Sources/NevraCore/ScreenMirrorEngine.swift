import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreMedia
import Foundation
import ImageIO
import Network
import ScreenCaptureKit
import UniformTypeIdentifiers

public enum MirrorQualityPreset: String, CaseIterable, Sendable, Identifiable {
    case presentation
    case smooth

    public var id: String { rawValue }
    public var maxWidth: Int {
        switch self {
        case .presentation: return 1920
        case .smooth: return 1280
        }
    }
    public var framesPerSecond: Int {
        switch self {
        case .presentation: return 10
        case .smooth: return 24
        }
    }
    public var jpegQuality: CGFloat {
        switch self {
        case .presentation: return 0.80
        case .smooth: return 0.72
        }
    }
}

public struct MirrorDisplayInfo: Identifiable, Hashable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let width: Int
    public let height: Int

    public init(id: CGDirectDisplayID, name: String, width: Int, height: Int) {
        self.id = id
        self.name = name
        self.width = width
        self.height = height
    }
}

public enum ScreenMirrorUtilities {
    public static func generatePin() -> String {
        String(format: "%04d", Int.random(in: 1000...9999))
    }

    public static func localIPv4Addresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var preferred: [String] = []
        var fallback: [String] = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let interface = current.pointee
            if interface.ifa_addr != nil, interface.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                let flags = Int32(interface.ifa_flags)
                let upAndRunning = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
                let loopback = (flags & IFF_LOOPBACK) != 0
                if upAndRunning && !loopback {
                    let name = String(cString: interface.ifa_name)
                    var addr = interface.ifa_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                    if inet_ntop(AF_INET, &addr.sin_addr, &buffer, socklen_t(INET_ADDRSTRLEN)) != nil {
                        let ip = String(cString: buffer)
                        if name.hasPrefix("en") {
                            preferred.append(ip)
                        } else if !name.hasPrefix("utun") && !name.hasPrefix("awdl") && !name.hasPrefix("llw") {
                            fallback.append(ip)
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return preferred + fallback
    }

    public static func parseRequestLine(_ requestText: String) -> (path: String, query: [String: String])? {
        guard let firstLine = requestText.split(whereSeparator: \.isNewline).first else { return nil }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else { return nil }
        let rawTarget = String(parts[1])
        guard let components = URLComponents(string: rawTarget) else {
            return (rawTarget, [:])
        }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }
        return (components.path.isEmpty ? "/" : components.path, query)
    }

    public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    public static func makeQRCodeImage(for text: String, size: CGFloat = 240) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        guard extent.width > 0 else { return nil }
        let scale = max(1, floor(size / extent.width))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: transformed.extent.width, height: transformed.extent.height))
    }

    public static func viewerHTML(pinRequired: Bool, initialPin: String?) -> String {
        let escapedPin = (initialPin ?? "").replacingOccurrences(of: "\"", with: "")
        return """
        <!DOCTYPE html>
        <html lang="tr">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1" />
          <title>Nevra TV · Ekran Yansıtma</title>
          <style>
            * { box-sizing: border-box; }
            html, body {
              margin: 0; width: 100%; height: 100%;
              background: #090a0d; color: #f5f5f4;
              font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
              overflow: hidden;
            }
            .center {
              width: 100%; height: 100%;
              display: flex; align-items: center; justify-content: center; padding: 24px;
            }
            .card {
              width: 100%; max-width: 380px;
              background: #17171a; border: 1px solid #2c2c32; border-radius: 20px;
              padding: 28px 24px; text-align: center;
              box-shadow: 0 20px 50px rgba(0,0,0,0.45);
            }
            .badge {
              display: inline-block; font-size: 12px; font-weight: 700;
              color: #6ee7b7; background: rgba(16,185,129,0.14);
              border: 1px solid rgba(16,185,129,0.35);
              padding: 4px 12px; border-radius: 999px; margin-bottom: 14px;
            }
            h1 { margin: 0 0 8px; font-size: 22px; }
            p { margin: 0 0 18px; font-size: 14px; color: #a8a29e; line-height: 1.45; }
            input {
              width: 100%; padding: 14px; font-size: 24px; text-align: center;
              letter-spacing: 8px; font-weight: 700;
              border-radius: 12px; border: 1px solid #3f3f46;
              background: #090a0d; color: #fff; outline: none; margin-bottom: 14px;
            }
            input:focus { border-color: #10b981; }
            button.primary {
              width: 100%; padding: 13px 18px; border: 0; border-radius: 12px;
              background: #059669; color: #fff; font-size: 16px; font-weight: 700; cursor: pointer;
            }
            button.primary:hover { background: #047857; }
            .err { color: #fca5a5; font-size: 13px; margin-top: 10px; min-height: 18px; }
            .stage {
              position: relative; width: 100%; height: 100%;
              display: none; align-items: center; justify-content: center; background: #000;
            }
            .stage.active { display: flex; }
            #streamImg {
              width: 100%; height: 100%; object-fit: contain; user-select: none;
            }
            .hud {
              position: fixed; top: 14px; right: 14px; z-index: 20;
              display: flex; align-items: center; gap: 8px;
              background: rgba(23,23,26,0.78); backdrop-filter: blur(8px);
              border: 1px solid rgba(255,255,255,0.14); border-radius: 999px;
              padding: 6px 10px; opacity: 0.92; transition: opacity 0.3s;
            }
            .dot { width: 8px; height: 8px; border-radius: 50%; background: #10b981; }
            .hud button {
              background: rgba(255,255,255,0.1); border: 0; color: #fff;
              font-size: 12px; font-weight: 600; padding: 6px 11px; border-radius: 999px; cursor: pointer;
            }
            .hud button:hover { background: rgba(255,255,255,0.2); }
          </style>
        </head>
        <body>
          <div id="authBox" class="center">
            <div class="card">
              <div class="badge">Nevra · Kablosuz Yansıtma</div>
              <h1>Ekrana Bağlan</h1>
              <p>Bilgisayardaki Nevra penceresinde görünen 4 haneli PIN kodunu girin.</p>
              <form id="pinForm">
                <input id="pinInput" type="tel" inputmode="numeric" maxlength="4" placeholder="••••" value="\(escapedPin)" autofocus />
                <button class="primary" type="submit">Bağlan</button>
              </form>
              <div id="errBox" class="err"></div>
            </div>
          </div>

          <div id="stage" class="stage">
            <div class="hud" id="hud">
              <span class="dot"></span>
              <span style="font-size:12px;font-weight:600;margin-right:4px;">Nevra Canlı</span>
              <button id="pauseBtn" type="button">Duraklat</button>
              <button id="fsBtn" type="button">Tam Ekran</button>
            </div>
            <img id="streamImg" alt="Nevra Canlı Ekran" />
          </div>

          <script>
            const pinRequired = \(pinRequired ? "true" : "false");
            const authBox = document.getElementById('authBox');
            const stage = document.getElementById('stage');
            const pinForm = document.getElementById('pinForm');
            const pinInput = document.getElementById('pinInput');
            const errBox = document.getElementById('errBox');
            const streamImg = document.getElementById('streamImg');
            const pauseBtn = document.getElementById('pauseBtn');
            const fsBtn = document.getElementById('fsBtn');

            let activePin = "\(escapedPin)";
            let paused = false;
            let hudTimer = null;

            function bumpHud() {
              const hud = document.getElementById('hud');
              hud.style.opacity = '0.95';
              clearTimeout(hudTimer);
              hudTimer = setTimeout(() => { hud.style.opacity = '0.28'; }, 3500);
            }
            window.addEventListener('mousemove', bumpHud);
            window.addEventListener('touchstart', bumpHud);

            function startStream(pin) {
              activePin = pin;
              errBox.textContent = '';
              authBox.style.display = 'none';
              stage.classList.add('active');
              streamImg.src = '/stream?pin=' + encodeURIComponent(pin) + '&t=' + Date.now();
              bumpHud();
            }

            streamImg.addEventListener('error', () => {
              if (paused) return;
              setTimeout(() => {
                if (!paused && stage.classList.contains('active')) {
                  streamImg.src = '/stream?pin=' + encodeURIComponent(activePin) + '&t=' + Date.now();
                }
              }, 1200);
            });

            pauseBtn.addEventListener('click', () => {
              paused = !paused;
              if (paused) {
                streamImg.removeAttribute('src');
                pauseBtn.textContent = 'Devam Et';
              } else {
                startStream(activePin);
                pauseBtn.textContent = 'Duraklat';
              }
            });

            fsBtn.addEventListener('click', () => {
              if (!document.fullscreenElement) {
                document.documentElement.requestFullscreen?.().catch(() => {});
                fsBtn.textContent = 'Çık';
              } else {
                document.exitFullscreen?.().catch(() => {});
                fsBtn.textContent = 'Tam Ekran';
              }
            });

            pinForm.addEventListener('submit', async (e) => {
              e.preventDefault();
              const pin = pinInput.value.trim();
              try {
                const res = await fetch('/check?pin=' + encodeURIComponent(pin));
                if (!res.ok) {
                  errBox.textContent = 'PIN hatalı. Bilgisayardaki kodu kontrol edin.';
                  return;
                }
                startStream(pin);
              } catch {
                errBox.textContent = 'Bağlantı kurulamadı.';
              }
            });

            (async function init() {
              if (!pinRequired || activePin) {
                const res = await fetch('/check?pin=' + encodeURIComponent(activePin)).catch(() => null);
                if (res && res.ok) {
                  startStream(activePin);
                  return;
                }
                if (activePin) errBox.textContent = 'PIN geçersiz veya süresi doldu.';
              }
            })();
          </script>
        </body>
        </html>
        """
    }
}

public final class ScreenMirrorServer: @unchecked Sendable {
    public var onViewerCountChanged: (@Sendable (Int) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "local.nevra.screen-mirror.server")
    private let captureQueue = DispatchQueue(label: "local.nevra.screen-mirror.capture", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var listener: NWListener?
    private var stream: SCStream?
    private var streamOutput: CaptureOutput?

    private let lock = NSLock()
    private var subscribers: [ObjectIdentifier: StreamSubscriber] = [:]
    private var latestJPEG: Data?
    private var pinRequired = true
    private var currentPin = ""
    private var jpegQuality: CGFloat = 0.80
    private var isRunning = false

    public init() {}

    public static func availableDisplays() async throws -> [MirrorDisplayInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        let sorted = content.displays.sorted { a, b in
            if a.displayID == mainID { return true }
            if b.displayID == mainID { return false }
            return a.displayID < b.displayID
        }
        return sorted.enumerated().map { idx, disp in
            let suffix = disp.displayID == mainID ? "Ana Ekran" : "Ekran \(idx + 1)"
            return MirrorDisplayInfo(
                id: disp.displayID,
                name: "\(suffix) (\(disp.width)×\(disp.height))",
                width: disp.width,
                height: disp.height
            )
        }
    }

    public func start(displayID: CGDirectDisplayID?, preset: MirrorQualityPreset, pin: String, requirePIN: Bool) async throws -> UInt16 {
        stop()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let targetDisplay = content.displays.first { $0.displayID == displayID }
            ?? content.displays.first { $0.displayID == CGMainDisplayID() }
            ?? content.displays.first
        guard let display = targetDisplay else {
            throw NevraError.failed("Paylaşılacak ekran bulunamadı.")
        }

        configureStartState(pin: pin, requirePIN: requirePIN, jpegQuality: preset.jpegQuality)

        let port = try await startListener()

        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        let aspect = Double(display.height) / max(1.0, Double(display.width))
        let targetWidth = min(display.width * 2, preset.maxWidth)
        let targetHeight = max(2, Int(Double(targetWidth) * aspect) & ~1)
        config.width = targetWidth
        config.height = targetHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(preset.framesPerSecond))
        config.queueDepth = 3
        config.showsCursor = true

        let output = CaptureOutput { [weak self] sampleBuffer in
            self?.handleFrame(sampleBuffer)
        }
        let scStream = SCStream(filter: filter, configuration: config, delegate: output)
        output.onError = { [weak self] error in
            self?.onFailure?(error.localizedDescription)
        }
        try scStream.addStreamOutput(output, type: .screen, sampleHandlerQueue: captureQueue)
        try await scStream.startCapture()

        attachCaptureStream(scStream, output: output)

        return port
    }

    public func updatePin(required: Bool, pin: String) {
        lock.lock()
        self.pinRequired = required
        self.currentPin = pin
        lock.unlock()
    }

    public func stop() {
        lock.lock()
        isRunning = false
        let activeStream = stream
        stream = nil
        streamOutput = nil
        let activeListener = listener
        listener = nil
        let activeSubs = Array(subscribers.values)
        subscribers.removeAll()
        latestJPEG = nil
        lock.unlock()

        if let activeStream {
            Task { try? await activeStream.stopCapture() }
        }
        activeListener?.cancel()
        for sub in activeSubs { sub.close() }
        onViewerCountChanged?(0)
    }

    private func configureStartState(pin: String, requirePIN: Bool, jpegQuality: CGFloat) {
        lock.lock()
        defer { lock.unlock() }
        self.pinRequired = requirePIN
        self.currentPin = pin
        self.jpegQuality = jpegQuality
        self.latestJPEG = nil
        self.isRunning = true
    }

    private func attachCaptureStream(_ scStream: SCStream, output: CaptureOutput) {
        lock.lock()
        defer { lock.unlock() }
        self.stream = scStream
        self.streamOutput = output
    }

    private func startListener() async throws -> UInt16 {
        let candidatePorts: [UInt16] = [47820, 47821, 47822, 0]
        for candidate in candidatePorts {
            do {
                return try await bindListener(port: candidate)
            } catch {
                if candidate == 0 { throw error }
            }
        }
        throw NevraError.failed("Yerel ağ portu açılamadı.")
    }

    private func bindListener(port: UInt16) async throws -> UInt16 {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port == 0 ? .any : NWEndpoint.Port(rawValue: port)!
        let newListener = try NWListener(using: params, on: nwPort)

        return try await withCheckedThrowingContinuation { continuation in
            let resumeLock = NSLock()
            var resumed = false
            let finish: @Sendable (Result<UInt16, Error>) -> Void = { result in
                resumeLock.lock()
                defer { resumeLock.unlock() }
                guard !resumed else { return }
                resumed = true
                continuation.resume(with: result)
            }

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if let assigned = newListener.port?.rawValue {
                        self?.lock.lock()
                        self?.listener = newListener
                        self?.lock.unlock()
                        finish(.success(assigned))
                    }
                case .failed(let error):
                    newListener.cancel()
                    finish(.failure(error))
                case .cancelled:
                    finish(.failure(NevraError.cancelled))
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.start(queue: queue)
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let text = String(data: data, encoding: .utf8),
                  let req = ScreenMirrorUtilities.parseRequestLine(text) else {
                connection.cancel()
                return
            }

            self.lock.lock()
            let needPin = self.pinRequired
            let expectedPin = self.currentPin
            let frameSnapshot = self.latestJPEG
            self.lock.unlock()

            let givenPin = req.query["pin"] ?? ""
            let authorized = !needPin || ScreenMirrorUtilities.constantTimeEqual(givenPin, expectedPin)

            if req.path == "/" {
                let html = ScreenMirrorUtilities.viewerHTML(pinRequired: needPin, initialPin: authorized ? givenPin : nil)
                self.sendResponse(connection, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8))
                return
            }
            if req.path == "/check" {
                if authorized {
                    self.sendResponse(connection, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                } else {
                    self.sendResponse(connection, status: "401 Unauthorized", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
                }
                return
            }
            if req.path == "/frame.jpg" {
                guard authorized else {
                    self.sendResponse(connection, status: "401 Unauthorized", contentType: "text/plain", body: Data("Unauthorized".utf8))
                    return
                }
                if let frameSnapshot {
                    self.sendResponse(connection, status: "200 OK", contentType: "image/jpeg", body: frameSnapshot)
                } else {
                    self.sendResponse(connection, status: "503 Service Unavailable", contentType: "text/plain", body: Data("Waiting for frame".utf8))
                }
                return
            }
            if req.path == "/stream" {
                guard authorized else {
                    self.sendResponse(connection, status: "401 Unauthorized", contentType: "text/plain", body: Data("Unauthorized".utf8))
                    return
                }
                self.attachStreamSubscriber(connection, initialFrame: frameSnapshot)
                return
            }
            self.sendResponse(connection, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8))
        }
    }

    private func sendResponse(_ connection: NWConnection, status: String, contentType: String, body: Data) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        var payload = Data(header.utf8)
        payload.append(body)
        connection.send(content: payload, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private func attachStreamSubscriber(_ connection: NWConnection, initialFrame: Data?) {
        let header = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=nevraframe\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        let subscriber = StreamSubscriber(connection: connection) { [weak self] sub in
            self?.removeSubscriber(sub)
        }
        let id = ObjectIdentifier(subscriber)
        lock.lock()
        guard isRunning else {
            lock.unlock()
            connection.cancel()
            return
        }
        subscribers[id] = subscriber
        let count = subscribers.count
        lock.unlock()
        onViewerCountChanged?(count)

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak subscriber] error in
            if error != nil {
                subscriber?.close()
                return
            }
            if let initialFrame { subscriber?.enqueue(initialFrame) }
        })
    }

    private func removeSubscriber(_ subscriber: StreamSubscriber) {
        let id = ObjectIdentifier(subscriber)
        lock.lock()
        let removed = subscribers.removeValue(forKey: id)
        let count = subscribers.count
        lock.unlock()
        if removed != nil { onViewerCountChanged?(count) }
    }

    private func handleFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw), status == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        lock.lock()
        let running = isRunning
        let quality = jpegQuality
        lock.unlock()
        guard running else { return }

        let ciImage = CIImage(cvImageBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
        let outData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(outData, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return }
        let jpeg = outData as Data

        lock.lock()
        latestJPEG = jpeg
        let subs = Array(subscribers.values)
        lock.unlock()

        for sub in subs { sub.enqueue(jpeg) }
    }
}

private final class CaptureOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onFrame: @Sendable (CMSampleBuffer) -> Void
    var onError: (@Sendable (Error) -> Void)?

    init(onFrame: @escaping @Sendable (CMSampleBuffer) -> Void) {
        self.onFrame = onFrame
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        onFrame(sampleBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError?(error)
    }
}

private final class StreamSubscriber: @unchecked Sendable {
    private let connection: NWConnection
    private let onClose: (StreamSubscriber) -> Void
    private let lock = NSLock()
    private var pendingFrame: Data?
    private var sending = false
    private var closed = false

    init(connection: NWConnection, onClose: @escaping (StreamSubscriber) -> Void) {
        self.connection = connection
        self.onClose = onClose
        connection.stateUpdateHandler = { [weak self] state in
            if case .failed = state { self?.close() }
            else if case .cancelled = state { self?.close() }
        }
    }

    func enqueue(_ jpeg: Data) {
        lock.lock()
        if closed { lock.unlock(); return }
        if sending {
            // Keep only the newest frame so TV never builds up latency
            pendingFrame = jpeg
            lock.unlock()
            return
        }
        sending = true
        lock.unlock()
        sendFrame(jpeg)
    }

    private func sendFrame(_ jpeg: Data) {
        let header = "--nevraframe\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n"
        var packet = Data(header.utf8)
        packet.append(jpeg)
        packet.append(Data("\r\n".utf8))

        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            if error != nil {
                self.close()
                return
            }
            self.lock.lock()
            if self.closed { self.lock.unlock(); return }
            if let next = self.pendingFrame {
                self.pendingFrame = nil
                self.lock.unlock()
                self.sendFrame(next)
            } else {
                self.sending = false
                self.lock.unlock()
            }
        })
    }

    func close() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        pendingFrame = nil
        lock.unlock()
        connection.cancel()
        onClose(self)
    }
}
