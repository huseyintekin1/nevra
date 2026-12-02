import Foundation
import WebKit

public enum FlipHTML5Book {
    public static func isBookURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "fliphtml5.com" || host.hasSuffix(".fliphtml5.com")
    }

    public static func inspect(_ url: URL, token: CancellationToken = .init()) async throws -> WebMediaInfo {
        try token.check()
        try Task.checkCancellation()
        let (title, rawPaths) = try await fetchPagesWithWebView(url: url, token: token)
        let baseURL = normalizedBookBaseURL(url)
        var resolved: [URL] = []
        resolved.reserveCapacity(rawPaths.count)
        for path in rawPaths {
            if let direct = URL(string: path), direct.scheme != nil {
                resolved.append(direct)
            } else if let rel = URL(string: path, relativeTo: baseURL)?.absoluteURL {
                resolved.append(rel)
            }
        }
        guard !resolved.isEmpty else {
            throw NevraError.failed("Could not find any book pages on this FlipHTML5 link.")
        }
        let cleanTitle = sanitizeTitle(title.isEmpty ? "FlipHTML5 Book" : title)
        return WebMediaInfo(
            url: url,
            title: cleanTitle,
            kind: .pdf,
            site: "FlipHTML5",
            duration: nil,
            heights: [],
            direct: true,
            filename: "\(cleanTitle).pdf",
            byteCount: nil,
            pageURLs: resolved
        )
    }

    public static func downloadToPDF(
        _ info: WebMediaInfo,
        directory: URL,
        token: CancellationToken = .init(),
        progress: @escaping ProgressHandler
    ) async throws -> [URL] {
        let pages = info.pageURLs
        guard !pages.isEmpty else {
            throw NevraError.invalidInput("No FlipHTML5 pages to download.")
        }
        let pagesDir = directory.appendingPathComponent("fliphtml5-pages-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: pagesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: pagesDir) }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var downloaded: [URL] = []
        downloaded.reserveCapacity(pages.count)
        let total = pages.count
        for (index, pageURL) in pages.enumerated() {
            try token.check()
            try Task.checkCancellation()
            progress(Double(index) / Double(total) * 0.85, "Downloading page \(index + 1) of \(total)…")
            var request = URLRequest(url: pageURL)
            request.setValue(info.url.absoluteString, forHTTPHeaderField: "Referer")
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(statusCode), !data.isEmpty else {
                throw NevraError.failed("Failed to download page \(index + 1) of \(total) (HTTP \(statusCode)).")
            }
            let ext = pageURL.pathExtension.isEmpty ? "webp" : pageURL.pathExtension
            let fileURL = pagesDir.appendingPathComponent(String(format: "page_%05d.%@", index + 1, ext))
            try data.write(to: fileURL, options: .atomic)
            downloaded.append(fileURL)
        }

        try token.check()
        try Task.checkCancellation()
        progress(0.9, "Building PDF from \(total) pages…")
        var options = OperationOptions()
        options.outputDirectory = directory
        let outURLs = try PDFEngine.create(inputs: downloaded, options: options, token: token) { fraction, label in
            let scaled = 0.9 + fraction * 0.1
            progress(scaled, label)
        }
        guard let first = outURLs.first else {
            throw NevraError.failed("PDF creation returned no output file.")
        }
        let targetName = sanitizeTitle(info.title) + ".pdf"
        let renamedURL = directory.appendingPathComponent(targetName)
        if first != renamedURL {
            try? FileManager.default.removeItem(at: renamedURL)
            try FileManager.default.moveItem(at: first, to: renamedURL)
            return [renamedURL]
        }
        return [first]
    }

    private static func normalizedBookBaseURL(_ url: URL) -> URL {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        components?.query = nil
        let cleanURL = components?.url ?? url
        if cleanURL.absoluteString.hasSuffix("/") || !cleanURL.lastPathComponent.contains(".") {
            return cleanURL.absoluteString.hasSuffix("/") ? cleanURL : cleanURL.appendingPathComponent("")
        }
        return cleanURL.deletingLastPathComponent()
    }

    private static func sanitizeTitle(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = raw.components(separatedBy: invalid).joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "FlipHTML5 Book" : String(cleaned.prefix(120))
    }

    @MainActor
    private static func fetchPagesWithWebView(url: URL, token: CancellationToken) async throws -> (String, [String]) {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        defer { webView.stopLoading() }
        webView.load(URLRequest(url: url))

        let js = """
        (function() {
          var cfg = (window.htmlConfig && window.htmlConfig.bookConfig) || window.bookConfig || {};
          var pages = cfg.fliphtml5_pages || window.fliphtml5_pages;
          if (!Array.isArray(pages) || pages.length === 0) return null;
          var base = window.location.href.split('#')[0].split('?')[0];
          if (!base.endsWith('/')) base += '/';
          var list = [];
          for (var i = 0; i < pages.length; i++) {
            var p = pages[i];
            if (!p) continue;
            var src = (typeof p.n === 'string' && p.n) || (Array.isArray(p.n) && p.n[0]) || p.l || p.p || p.src || '';
            if (src) {
              src = String(src);
              if (src.startsWith('./')) src = src.slice(2);
              if (src.startsWith('/')) src = src.slice(1);
              if (!src.startsWith('http://') && !src.startsWith('https://') && src.indexOf('/') === -1) {
                src = 'files/large/' + src;
              }
              try { list.push(new URL(src, base).href); }
              catch (e) { list.push(src); }
            }
          }
          if (list.length === 0) return null;
          var title = (cfg.meta && cfg.meta.title) || cfg.bookTitle || document.title || '';
          return { title: String(title), pages: list };
        })();
        """

        let deadline = Date().addingTimeInterval(25)
        while Date() < deadline {
            try token.check()
            try Task.checkCancellation()
            if let result = try? await webView.evaluateJavaScript(js) as? [String: Any],
               let pages = result["pages"] as? [String],
               !pages.isEmpty {
                let title = (result["title"] as? String) ?? ""
                return (title, pages)
            }
            try await Task.sleep(nanoseconds: 350_000_000)
        }
        throw NevraError.failed("Timed out waiting for FlipHTML5 book pages to load.")
    }
}
