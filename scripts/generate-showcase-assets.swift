#!/usr/bin/env swift

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import WebKit

// MARK: - Helpers

struct RenderSpec {
    let outputPath: String
    let width: Int
    let height: Int
    let html: String
}

func resolveRepoRoot() -> URL {
    let fm = FileManager.default
    let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
    if fm.fileExists(atPath: cwd.appendingPathComponent("AirLatch.xcodeproj").path) {
        return cwd
    }
    let scriptURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    return scriptURL.deletingLastPathComponent().deletingLastPathComponent()
}

func base64DataURI(for fileURL: URL) throws -> String {
    let data = try Data(contentsOf: fileURL)
    return "data:image/png;base64,\(data.base64EncodedString())"
}

func htmlEscape(_ value: String) -> String {
    value
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
}

enum PosterLocale: String, CaseIterable {
    case enUS = "en-US"
    case zhHans = "zh-Hans"
    case zhHant = "zh-Hant"
    case ja = "ja"

    var folderName: String { rawValue }

    var catalogKey: String {
        switch self {
        case .enUS: return "en"
        case .zhHans, .zhHant, .ja: return rawValue
        }
    }

    var htmlLang: String {
        switch self {
        case .enUS: return "en"
        case .zhHans, .zhHant, .ja: return rawValue
        }
    }

    var isCJK: Bool { self != .enUS }

    var fontFamily: String {
        switch self {
        case .enUS:
            return #"-apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Helvetica Neue", sans-serif"#
        case .zhHans:
            return #"-apple-system, BlinkMacSystemFont, "PingFang SC", "SF Pro Display", "SF Pro Text", sans-serif"#
        case .zhHant:
            return #"-apple-system, BlinkMacSystemFont, "PingFang TC", "SF Pro Display", "SF Pro Text", sans-serif"#
        case .ja:
            return #"-apple-system, BlinkMacSystemFont, "Hiragino Sans", "SF Pro Display", "SF Pro Text", sans-serif"#
        }
    }
}

struct StringCatalog {
    private let entries: [String: [String: String]]

    init(fileURL: URL) throws {
        let data = try Data(contentsOf: fileURL)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let strings = root["strings"] as? [String: Any]
        else {
            throw NSError(domain: "AirLatchAssets", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "Invalid String Catalog format at \(fileURL.path)"
            ])
        }

        var parsed: [String: [String: String]] = [:]
        for (key, rawEntry) in strings {
            guard let entry = rawEntry as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any]
            else { continue }

            var localeMap: [String: String] = [:]
            for (locale, rawLoc) in localizations {
                if let locDict = rawLoc as? [String: Any],
                   let unit = locDict["stringUnit"] as? [String: Any],
                   let value = unit["value"] as? String {
                    localeMap[locale] = value
                }
            }
            parsed[key] = localeMap
        }
        self.entries = parsed
    }

    func text(_ key: String, locale: PosterLocale) -> String {
        if locale == .enUS {
            return key
        }
        if let translated = entries[key]?[locale.catalogKey], !translated.isEmpty {
            return translated
        }
        fputs("Warning: Missing \(locale.catalogKey) translation for key '\(key)'\n", stderr)
        return key
    }

    func format(_ key: String, arg: String, locale: PosterLocale) -> String {
        let template = text(key, locale: locale)
        if template.contains("%1$@") {
            return template.replacingOccurrences(of: "%1$@", with: arg)
        }
        return template.replacingOccurrences(of: "%@", with: arg)
    }
}

// MARK: - Offscreen WebKit Renderer

@MainActor
final class OffscreenRenderer: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var activeWebView: WKWebView?

    func render(_ spec: RenderSpec) async throws {
        let size = NSSize(width: spec.width, height: spec.height)
        let config = WKWebViewConfiguration()
        config.suppressesIncrementalRendering = true

        let webView = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: config)
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        self.activeWebView = webView

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.continuation = cont
            webView.loadHTMLString(spec.html, baseURL: nil)
        }

        // Allow SF font shaping, gradients, and SVG strokes to settle before snapshotting.
        try await Task.sleep(nanoseconds: 250_000_000)

        let snapConfig = WKSnapshotConfiguration()
        snapConfig.rect = CGRect(origin: .zero, size: size)
        snapConfig.snapshotWidth = NSNumber(value: spec.width)

        let image = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<NSImage, Error>) in
            webView.takeSnapshot(with: snapConfig) { nsImage, error in
                if let error {
                    cont.resume(throwing: error)
                } else if let nsImage {
                    cont.resume(returning: nsImage)
                } else {
                    cont.resume(throwing: NSError(domain: "AirLatchAssets", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "WKWebView.takeSnapshot returned nil for \(spec.outputPath)"
                    ]))
                }
            }
        }

        try saveOpaquePNG(image: image, width: spec.width, height: spec.height, path: spec.outputPath)
        self.activeWebView = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        continuation?.resume()
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }

    private func saveOpaquePNG(image: NSImage, width: Int, height: Int, path: String) throws {
        var proposedRect = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        guard let srcCG = image.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) else {
            throw NSError(domain: "AirLatchAssets", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Missing CGImage representation for \(path)"
            ])
        }

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              )
        else {
            throw NSError(domain: "AirLatchAssets", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Failed to create opaque sRGB CGContext for \(path)"
            ])
        }

        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(srgbRed: 7.0 / 255.0, green: 10.0 / 255.0, blue: 15.0 / 255.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: width, height: height))

        guard let outCG = ctx.makeImage() else {
            throw NSError(domain: "AirLatchAssets", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "Failed to build output CGImage for \(path)"
            ])
        }

        let outURL = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "AirLatchAssets", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "Failed to create PNG destination for \(path)"
            ])
        }

        CGImageDestinationAddImage(dest, outCG, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "AirLatchAssets", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "Failed to write PNG for \(path)"
            ])
        }
    }
}

// MARK: - Shared Design System & UI Fragments

let baseCSS = """
* { box-sizing: border-box; margin: 0; padding: 0; }
html, body {
  width: 100%;
  height: 100%;
  overflow: hidden;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Helvetica Neue", sans-serif;
  -webkit-font-smoothing: antialiased;
  font-variant-numeric: tabular-nums;
}
.mono {
  font-family: "SF Mono", ui-monospace, SFMono-Regular, Menlo, monospace;
}
.pill {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 5px 12px;
  border-radius: 999px;
  font-size: 13px;
  font-weight: 600;
  white-space: nowrap;
}
.pill-green { background: rgba(16,185,129,0.18); color: #10B981; }
.pill-green-light { background: rgba(16,185,129,0.16); color: #047857; }
.pill-amber { background: rgba(245,158,11,0.20); color: #F59E0B; }
.pill-amber-light { background: rgba(245,158,11,0.18); color: #B45309; }
.pill-sky { background: rgba(56,189,248,0.18); color: #38BDF8; }
.pill-muted { background: rgba(255,255,255,0.10); color: rgba(232,238,248,0.68); }
.switch-on {
  width: 44px; height: 24px; border-radius: 999px; background: #10B981;
  position: relative; flex-shrink: 0;
  box-shadow: inset 0 0 0 1px rgba(255,255,255,0.12);
}
.switch-on::after {
  content: ""; position: absolute; right: 3px; top: 3px;
  width: 18px; height: 18px; border-radius: 50%; background: #fff;
  box-shadow: 0 2px 5px rgba(0,0,0,0.35);
}
"""

func sfIconLock(color: String = "currentColor", size: Int = 18) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
      <rect x="5" y="11" width="14" height="10" rx="2.5"></rect>
      <path d="M8 11V7a4 4 0 0 1 8 0v4"></path>
    </svg>
    """
}

func sfIconUnlock(color: String = "currentColor", size: Int = 18) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
      <rect x="5" y="11" width="14" height="10" rx="2.5"></rect>
      <path d="M8 11V7a4 4 0 0 1 7.6-1.6"></path>
    </svg>
    """
}

func sfIconLaptop(color: String = "currentColor", size: Int = 24) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">
      <rect x="3" y="4" width="18" height="12" rx="2"></rect>
      <path d="M2 19h20"></path>
    </svg>
    """
}

func sfIconTimer(color: String = "currentColor", size: Int = 20) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
      <circle cx="12" cy="13" r="8"></circle>
      <path d="M12 9v4l2.5 2"></path>
      <path d="M9 2h6"></path>
    </svg>
    """
}

func sfIconWatch(color: String = "currentColor", size: Int = 15) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
      <rect x="6" y="6" width="12" height="12" rx="3"></rect>
      <path d="M9 6V3h6v3M9 18v3h6v-3"></path>
    </svg>
    """
}

func sfIconQR(color: String = "currentColor", size: Int = 20) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
      <rect x="3" y="3" width="7" height="7" rx="1"></rect>
      <rect x="14" y="3" width="7" height="7" rx="1"></rect>
      <rect x="3" y="14" width="7" height="7" rx="1"></rect>
      <path d="M14 14h3v3h-3zM19 14v3M14 19h7"></path>
    </svg>
    """
}

func sfIconFaceID(color: String = "currentColor", size: Int = 20) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round">
      <path d="M4 8V6a2 2 0 0 1 2-2h2M16 4h2a2 2 0 0 1 2 2v2M4 16v2a2 2 0 0 0 2 2h2M16 20h2a2 2 0 0 0 2-2v-2"></path>
      <path d="M9 9v1M15 9v1M12 9v4h-1M9 15.5c.8.9 1.9 1.3 3 1.3s2.2-.4 3-1.3"></path>
    </svg>
    """
}

func sfIconShield(color: String = "currentColor", size: Int = 18) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
      <path d="M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z"></path>
      <path d="m9 12 2 2 4-4"></path>
    </svg>
    """
}

func sfChevronDown(color: String = "currentColor", size: Int = 12) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round">
      <path d="m6 9 6 6 6-6"></path>
    </svg>
    """
}

func sfChevronUpDown(color: String = "currentColor", size: Int = 12) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2.3" stroke-linecap="round" stroke-linejoin="round">
      <path d="m7 15 5 5 5-5"></path>
      <path d="m7 9 5-5 5 5"></path>
    </svg>
    """
}

func sfIconClipboard(color: String = "currentColor", size: Int = 16) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
      <rect x="8" y="2" width="8" height="4" rx="1"></rect>
      <path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"></path>
    </svg>
    """
}

func sfIconGlobe(color: String = "currentColor", size: Int = 14) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
      <circle cx="12" cy="12" r="10"></circle>
      <path d="M2 12h20"></path>
      <path d="M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z"></path>
    </svg>
    """
}

func sfIconCopy(color: String = "currentColor", size: Int = 15) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
      <rect x="9" y="9" width="13" height="13" rx="2"></rect>
      <path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"></path>
    </svg>
    """
}

func sfIconShare(color: String = "currentColor", size: Int = 15) -> String {
    """
    <svg width="\(size)" height="\(size)" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
      <path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"></path>
      <polyline points="16 6 12 2 8 6"></polyline>
      <line x1="12" y1="2" x2="12" y2="15"></line>
    </svg>
    """
}

/// Faithful HTML mirror of `MenuBarView` (dark macOS appearance).
func macMenuBarPopoverHTML(macIconURI: String, widthPx: Int = 376, showExtraDevice: Bool = true) -> String {
    let extraSection = showExtraDevice ? """
      <div style="display:flex;flex-direction:column;gap:7px;">
        <div style="font-size:11px;font-weight:700;letter-spacing:0.6px;color:rgba(232,238,248,0.62);padding-left:2px;">EXTRA DEVICES</div>
        <div style="display:flex;align-items:center;justify-content:space-between;padding:10px 13px;border-radius:12px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.10);">
          <div style="display:flex;align-items:center;gap:9px;font-size:13px;font-weight:500;color:#F5F7FA;">
            \(sfIconWatch(color: "rgba(232,238,248,0.65)", size: 15))
            <span>Apple Watch</span>
          </div>
          <span class="mono" style="font-size:12.5px;color:rgba(232,238,248,0.65);">1.4 m</span>
        </div>
      </div>
    """ : ""

    return """
    <div style="width:\(widthPx)px;padding:18px;border-radius:20px;background:rgba(27,30,37,0.96);border:1px solid rgba(255,255,255,0.14);box-shadow:0 34px 90px rgba(0,0,0,0.65), inset 0 1px 0 rgba(255,255,255,0.08);display:flex;flex-direction:column;gap:13px;color:#F5F7FA;">
      <div style="display:flex;align-items:center;justify-content:space-between;">
        <div style="display:flex;align-items:center;gap:10px;">
          <img src="\(macIconURI)" style="width:26px;height:26px;border-radius:6px;display:block;" />
          <span style="font-size:15.5px;font-weight:600;letter-spacing:-0.01em;">AirLatch</span>
        </div>
        <div class="switch-on"></div>
      </div>

      <div style="padding:15px;border-radius:15px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.11);display:flex;flex-direction:column;gap:13px;">
        <div style="display:flex;align-items:center;justify-content:space-between;">
          <div style="display:flex;align-items:center;gap:8px;">
            <span style="width:9px;height:9px;border-radius:50%;background:#10B981;box-shadow:0 0 10px rgba(16,185,129,0.75);"></span>
            <span style="font-size:13.5px;font-weight:600;">iPhone 16 Pro</span>
          </div>
          <span class="pill pill-green" style="font-size:12px;padding:4px 10px;">Connected</span>
        </div>

        <div style="display:flex;align-items:baseline;justify-content:space-between;">
          <div style="display:flex;align-items:baseline;gap:6px;">
            <span style="font-size:26px;font-weight:700;letter-spacing:-0.02em;">1.2 m</span>
            <span style="font-size:13px;color:rgba(232,238,248,0.64);">away</span>
          </div>
          <span style="font-size:13px;color:rgba(232,238,248,0.64);">Lock past 3.5 m</span>
        </div>

        <div style="height:1px;background:rgba(255,255,255,0.09);"></div>

        <div style="display:flex;flex-direction:column;gap:11px;">
          <div style="position:relative;height:18px;display:flex;align-items:center;">
            <div style="width:100%;height:5px;border-radius:999px;background:rgba(255,255,255,0.12);overflow:hidden;">
              <div style="width:36%;height:100%;background:linear-gradient(90deg,#10B981,#34D399);border-radius:999px;"></div>
            </div>
            <div style="position:absolute;left:36%;transform:translateX(-50%);width:15px;height:15px;border-radius:50%;background:#FFFFFF;box-shadow:0 2px 6px rgba(0,0,0,0.45);"></div>
          </div>

          <div style="display:grid;grid-template-columns:repeat(3,1fr);gap:7px;">
            <div style="text-align:center;padding:7px 0;border-radius:9px;background:rgba(255,255,255,0.10);font-size:12.5px;font-weight:500;">Close</div>
            <div style="text-align:center;padding:7px 0;border-radius:9px;background:#10B981;color:#042F2E;font-size:12.5px;font-weight:700;">Standard</div>
            <div style="text-align:center;padding:7px 0;border-radius:9px;background:rgba(255,255,255,0.10);font-size:12.5px;font-weight:500;">Far</div>
          </div>
        </div>
      </div>

      \(extraSection)

      <div style="display:grid;grid-template-columns:1fr 1fr;gap:9px;">
        <div style="display:flex;align-items:center;justify-content:center;gap:6px;padding:8px 0;border-radius:9px;background:rgba(255,255,255,0.11);font-size:13px;font-weight:500;">
          \(sfIconLock(color: "#F5F7FA", size: 14))
          <span>Lock Now</span>
        </div>
        <div style="display:flex;align-items:center;justify-content:center;gap:6px;padding:8px 0;border-radius:9px;background:rgba(255,255,255,0.11);font-size:13px;font-weight:500;">
          <span>Pause</span>
          \(sfChevronDown(color: "rgba(232,238,248,0.78)", size: 12))
        </div>
      </div>

      <div style="display:flex;align-items:center;justify-content:space-between;padding:10px 13px;border-radius:13px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.10);">
        <span style="font-size:13px;color:rgba(232,238,248,0.68);">When Returning</span>
        <span style="padding:5px 10px;border-radius:8px;background:rgba(255,255,255,0.10);border:1px solid rgba(255,255,255,0.11);font-size:12.5px;font-weight:500;display:inline-flex;align-items:center;gap:6px;">
          <span>Confirm on iPhone</span>
          \(sfChevronUpDown(color: "rgba(232,238,248,0.72)", size: 12))
        </span>
      </div>

      <div style="height:1px;background:rgba(255,255,255,0.09);margin-top:2px;"></div>
      <div style="display:flex;align-items:center;justify-content:space-between;font-size:13px;">
        <span style="color:#10B981;font-weight:600;">Settings...</span>
        <span style="color:rgba(232,238,248,0.62);font-weight:500;">Quit</span>
      </div>
    </div>
    """
}

/// Faithful HTML mirror of `CountdownHUDPanel`.
func macCountdownHUDHTML(widthPx: Int = 446) -> String {
    """
    <div style="width:\(widthPx)px;padding:13px 16px;border-radius:18px;background:rgba(27,30,37,0.95);border:1.5px solid rgba(245,158,11,0.52);box-shadow:0 26px 70px rgba(0,0,0,0.62), 0 0 40px rgba(245,158,11,0.14);display:flex;align-items:center;gap:13px;color:#F5F7FA;">
      <div style="width:38px;height:38px;border-radius:11px;background:rgba(245,158,11,0.18);border:1px solid rgba(245,158,11,0.38);display:flex;align-items:center;justify-content:center;flex-shrink:0;">
        \(sfIconTimer(color: "#F59E0B", size: 19))
      </div>
      <div style="flex:1;min-width:0;">
        <div style="font-size:14px;font-weight:600;color:#F5F7FA;">Locking Mac in 6s</div>
        <div style="font-size:12px;color:rgba(232,238,248,0.64);margin-top:2px;">Your iPhone moved away</div>
      </div>
      <div style="display:flex;align-items:center;gap:7px;flex-shrink:0;">
        <span style="padding:7px 12px;border-radius:9px;background:rgba(255,255,255,0.11);font-size:12.5px;font-weight:600;color:#F5F7FA;">Cancel</span>
        <span style="padding:7px 12px;border-radius:9px;background:#F59E0B;font-size:12.5px;font-weight:700;color:#1C1917;">Pause 30m</span>
      </div>
    </div>
    """
}

/// Titanium iPhone device frame wrapping an inner iOS viewport scaled cleanly.
func iphoneFrameHTML(
    frameWidth: Int,
    frameHeight: Int,
    isLightScreen: Bool,
    scale: Double,
    screenHTML: String
) -> String {
    let bezelBg = "linear-gradient(145deg,#3A3E46 0%,#1B1E24 48%,#2B2F36 100%)"
    let screenBg = isLightScreen ? "#F1F4F9" : "#070A0F"
    let statusText = isLightScreen ? "#0F172A" : "#F5F7FA"
    let barFill = isLightScreen ? "#0F172A" : "#F5F7FA"
    let bezelPad = Int(round(14.0 * scale))
    let outerRadius = Int(round(58.0 * scale))
    let innerRadius = Int(round(46.0 * scale))
    let innerW = frameWidth - bezelPad * 2
    let innerH = frameHeight - bezelPad * 2

    return """
    <div style="width:\(frameWidth)px;height:\(frameHeight)px;border-radius:\(outerRadius)px;padding:\(bezelPad)px;background:\(bezelBg);box-shadow:0 48px 120px rgba(0,0,0,0.68), inset 0 0 0 2px rgba(255,255,255,0.16), inset 0 0 0 4px rgba(0,0,0,0.55);position:relative;flex-shrink:0;">
      <div style="width:\(innerW)px;height:\(innerH)px;border-radius:\(innerRadius)px;background:\(screenBg);overflow:hidden;position:relative;">
        <div style="width:\(Int(round(Double(innerW) / scale)))px;height:\(Int(round(Double(innerH) / scale)))px;transform:scale(\(scale));transform-origin:top left;display:flex;flex-direction:column;">
          <!-- iOS Status Bar + Dynamic Island -->
          <div style="height:52px;padding:14px 26px 0;display:flex;align-items:center;justify-content:space-between;position:relative;flex-shrink:0;color:\(statusText);">
            <span style="font-size:15px;font-weight:700;letter-spacing:-0.02em;">9:41</span>
            <div style="position:absolute;left:50%;top:11px;transform:translateX(-50%);width:118px;height:32px;border-radius:999px;background:#000000;box-shadow:inset 0 0 0 1px rgba(255,255,255,0.08);"></div>
            <div style="display:flex;align-items:center;gap:6px;">
              <div style="display:flex;align-items:flex-end;gap:1.5px;height:10px;">
                <span style="width:3px;height:4px;border-radius:1px;background:\(barFill);"></span>
                <span style="width:3px;height:6px;border-radius:1px;background:\(barFill);"></span>
                <span style="width:3px;height:8px;border-radius:1px;background:\(barFill);"></span>
                <span style="width:3px;height:10px;border-radius:1px;background:\(barFill);"></span>
              </div>
              <div style="width:24px;height:12px;border-radius:3.5px;border:1.5px solid \(barFill);padding:1.5px;display:flex;align-items:center;position:relative;">
                <div style="width:82%;height:100%;border-radius:1.5px;background:\(barFill);"></div>
              </div>
            </div>
          </div>

          <div style="flex:1;display:flex;flex-direction:column;overflow:hidden;">
            \(screenHTML)
          </div>

          <!-- Home Indicator -->
          <div style="height:24px;display:flex;align-items:center;justify-content:center;flex-shrink:0;">
            <div style="width:132px;height:5px;border-radius:999px;background:\(barFill);opacity:0.28;"></div>
          </div>
        </div>
      </div>
    </div>
    """
}

enum IOSScreenVariant {
    case pairedDark
    case mode3Confirm
    case remoteLight
    case onboardingQR
    case privacySecurity
}

func iosScreenHTML(
    iosIconURI: String,
    variant: IOSScreenVariant,
    locale: PosterLocale,
    iosCatalog: StringCatalog,
    posterCatalog: StringCatalog
) -> String {
    let t = { (key: String) in htmlEscape(iosCatalog.text(key, locale: locale)) }
    let p = { (key: String) in htmlEscape(posterCatalog.text(key, locale: locale)) }

    let isLight = (variant == .remoteLight)
    let text = isLight ? "#0F172A" : "#F5F7FA"
    let muted = isLight ? "rgba(15,23,42,0.65)" : "rgba(232,238,248,0.65)"
    let subtle = isLight ? "rgba(15,23,42,0.46)" : "rgba(232,238,248,0.44)"
    let cardBg = isLight ? "#FFFFFF" : "#131822"
    let ctrlBg = isLight ? "rgba(15,23,42,0.075)" : "rgba(255,255,255,0.11)"
    let hairline = isLight ? "rgba(15,23,42,0.09)" : "rgba(255,255,255,0.085)"
    let cardBorder = isLight ? "rgba(15,23,42,0.08)" : "rgba(255,255,255,0.08)"
    let emeraldText = isLight ? "#047857" : "#10B981"

    let badgeHTML: String
    switch variant {
    case .onboardingQR:
        badgeHTML = #"<span class="pill pill-muted" style="font-size:12px;padding:5px 11px;">\#(t("Not Paired"))</span>"#
    default:
        let pillCls = isLight ? "pill-green-light" : "pill-green"
        badgeHTML = #"<span class="pill \#(pillCls)" style="font-size:12px;padding:5px 11px;">\#(t("Connected"))</span>"#
    }

    let header = """
    <div style="display:flex;align-items:center;justify-content:space-between;padding:10px 18px 12px;">
      <div style="display:flex;align-items:center;gap:10px;">
        <img src="\(iosIconURI)" style="width:28px;height:28px;border-radius:7px;display:block;" />
        <span style="font-size:19px;font-weight:700;color:\(text);">AirLatch</span>
      </div>
      \(badgeHTML)
    </div>
    """

    let bodyHTML: String
    switch variant {
    case .onboardingQR:
        let actionBtnFont = locale.isCJK ? "12.5px" : "13px"
        bodyHTML = """
        <div style="padding:4px 16px 14px;display:flex;flex-direction:column;gap:12px;">
          <!-- Card 1: Pair with Your Mac -->
          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:22px;padding:20px 18px;display:flex;flex-direction:column;align-items:center;text-align:center;gap:13px;">
            <div style="position:relative;width:88px;height:88px;display:flex;align-items:center;justify-content:center;">
              <div style="position:absolute;inset:0;border-radius:50%;background:radial-gradient(circle, rgba(16,185,129,0.28) 0%, rgba(16,185,129,0.06) 55%, transparent 72%);"></div>
              <div style="position:absolute;inset:9px;border-radius:50%;border:1.5px solid rgba(16,185,129,0.38);"></div>
              <img src="\(iosIconURI)" style="width:58px;height:58px;border-radius:14px;position:relative;box-shadow:0 12px 26px rgba(16,185,129,0.26);" />
            </div>

            <div style="display:flex;flex-direction:column;gap:5px;">
              <div style="font-size:18px;font-weight:700;color:\(text);">\(t("Pair with Your Mac"))</div>
              <div style="font-size:\(locale.isCJK ? "12px" : "12.5px");line-height:1.4;color:\(muted);text-wrap:balance;">\(t("Local encrypted Bluetooth proximity — zero cloud servers, instant lock & unlock."))</div>
            </div>

            <div style="width:100%;display:flex;flex-direction:column;gap:8px;margin-top:2px;">
              <div style="width:100%;padding:11.5px 12px;border-radius:13px;background:#10B981;color:#042F2E;font-size:13.5px;font-weight:700;display:flex;align-items:center;justify-content:center;gap:7px;">
                \(sfIconQR(color: "#042F2E", size: 16))
                <span>\(t("Scan Mac QR Code"))</span>
              </div>
              <div style="width:100%;padding:11.5px 12px;border-radius:13px;background:\(ctrlBg);color:\(text);font-size:13.5px;font-weight:600;display:flex;align-items:center;justify-content:center;gap:7px;">
                \(sfIconClipboard(color: text, size: 15))
                <span>\(t("Paste Pairing Link"))</span>
              </div>
            </div>
          </div>

          <!-- Card 2: Need the Mac App? -->
          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:20px;padding:15px 16px;display:flex;flex-direction:column;gap:10px;">
            <div style="display:flex;align-items:center;gap:10px;">
              <div style="width:34px;height:34px;border-radius:10px;background:\(ctrlBg);display:flex;align-items:center;justify-content:center;flex-shrink:0;">
                \(sfIconLaptop(color: text, size: 17))
              </div>
              <div style="min-width:0;">
                <div style="font-size:14px;font-weight:600;color:\(text);">\(t("Need the Mac App?"))</div>
                <div style="font-size:11.5px;color:\(muted);margin-top:1px;">\(t("Free & open source · macOS 14+"))</div>
              </div>
            </div>

            <div style="font-size:\(locale.isCJK ? "11.5px" : "12px");line-height:1.4;color:\(muted);text-wrap:pretty;">
              \(t("Open this link on your Mac to install AirLatch, then go to Settings → Devices to scan the pairing QR code."))
            </div>

            <div style="display:flex;align-items:center;gap:8px;padding:8px 12px;border-radius:10px;background:\(ctrlBg);border:1px solid \(hairline);">
              \(sfIconGlobe(color: emeraldText, size: 13))
              <span class="mono" style="font-size:12.5px;font-weight:600;color:\(text);">airlatch.sthfun.app</span>
            </div>

            <div style="display:grid;grid-template-columns:1fr 1fr;gap:8px;">
              <div style="padding:9px 10px;border-radius:11px;background:\(ctrlBg);color:\(text);font-size:\(actionBtnFont);font-weight:600;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap;">
                \(sfIconCopy(color: text, size: 14))
                <span>\(t("Copy Link"))</span>
              </div>
              <div style="padding:9px 10px;border-radius:11px;background:\(ctrlBg);color:\(text);font-size:\(actionBtnFont);font-weight:600;display:flex;align-items:center;justify-content:center;gap:6px;white-space:nowrap;">
                \(sfIconShare(color: text, size: 14))
                <span>\(t("Send to Mac"))</span>
              </div>
            </div>
          </div>

          <!-- Card 3: Manual Pairing Link -->
          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;padding:13px 16px;display:flex;flex-direction:column;gap:9px;">
            <div style="font-size:11px;font-weight:600;letter-spacing:0.5px;color:\(muted);">\(t("MANUAL PAIRING LINK"))</div>
            <div style="display:flex;gap:8px;align-items:center;">
              <div class="mono" style="flex:1;min-width:0;padding:9px 12px;border-radius:10px;background:\(ctrlBg);border:1px solid \(hairline);font-size:12px;color:\(muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">airlatch://pair?v=1&amp;data=eyJr...</div>
              <div style="padding:9px 14px;border-radius:10px;background:#10B981;color:#042F2E;font-size:13px;font-weight:700;white-space:nowrap;flex-shrink:0;">\(t("Pair"))</div>
            </div>
          </div>
        </div>
        """

    case .mode3Confirm:
        let faceIDLabel = iosCatalog.text("Face ID", locale: locale)
        let promptText = htmlEscape(iosCatalog.format("You're back near your desk. Tap Unlock to authenticate with %@.", arg: faceIDLabel, locale: locale))
        let reqEveryTime = htmlEscape(iosCatalog.format("Require %@ Every Time", arg: faceIDLabel, locale: locale))
        let btnCols = locale.isCJK ? "0.78fr 1.42fr" : "1fr 1.25fr"
        let btnFont = locale.isCJK ? "12.5px" : "13.5px"

        bodyHTML = """
        <div style="padding:4px 16px 14px;display:flex;flex-direction:column;gap:10px;">
          <div style="background:\(cardBg);border:1.5px solid rgba(245,158,11,0.52);border-radius:22px;padding:16px;box-shadow:0 0 42px rgba(245,158,11,0.18);display:flex;flex-direction:column;gap:11px;">
            <div style="display:flex;align-items:center;justify-content:space-between;">
              <span style="font-size:11.5px;font-weight:700;letter-spacing:0.5px;color:#F59E0B;">\(t("UNLOCK REQUEST"))</span>
              <span class="pill pill-amber" style="font-size:11.5px;padding:3px 9px;">14s</span>
            </div>
            <div style="display:flex;flex-direction:column;align-items:center;text-align:center;gap:7px;padding:2px 0;">
              <div style="width:48px;height:48px;border-radius:14px;background:rgba(245,158,11,0.18);display:flex;align-items:center;justify-content:center;">
                \(sfIconLaptop(color: "#F59E0B", size: 24))
              </div>
              <div style="font-size:16px;font-weight:700;color:\(text);">MacBook Pro</div>
              <div style="font-size:12px;line-height:1.4;color:\(muted);">\(promptText)</div>
            </div>
            <div style="display:grid;grid-template-columns:\(btnCols);gap:9px;">
              <div style="padding:10.5px 8px;border-radius:12px;background:\(ctrlBg);text-align:center;font-size:\(btnFont);font-weight:600;color:\(text);white-space:nowrap;">\(t("Ignore"))</div>
              <div style="padding:10.5px 10px;border-radius:12px;background:#10B981;color:#042F2E;display:flex;align-items:center;justify-content:center;gap:6px;font-size:\(btnFont);font-weight:700;white-space:nowrap;">
                \(sfIconFaceID(color: "#042F2E", size: 15))
                <span>\(t("Unlock Mac"))</span>
              </div>
            </div>
          </div>

          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;padding:13px 15px;display:flex;align-items:center;gap:12px;background-image:radial-gradient(circle at top, rgba(16,185,129,0.18), transparent 70%);">
            <div style="width:40px;height:40px;border-radius:12px;background:\(ctrlBg);display:flex;align-items:center;justify-content:center;flex-shrink:0;">
              \(sfIconLaptop(color: text, size: 19))
            </div>
            <div style="flex:1;min-width:0;">
              <div style="font-size:14.5px;font-weight:600;color:\(text);">MacBook Pro</div>
              <div style="font-size:12px;color:\(muted);margin-top:2px;">1.1 m · \(t("Confirm"))</div>
            </div>
            <span class="pill pill-amber" style="font-size:11.5px;padding:4px 9px;">\(t("Locked"))</span>
          </div>

          <div style="display:grid;grid-template-columns:1fr 1fr;gap:10px;">
            <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:17px;padding:12px 14px;display:flex;flex-direction:column;gap:8px;">
              <div style="width:32px;height:32px;border-radius:10px;background:rgba(245,158,11,0.18);display:flex;align-items:center;justify-content:center;">\(sfIconLock(color: "#F59E0B", size: 15))</div>
              <div style="font-size:13px;font-weight:600;color:\(text);">\(t("Lock Now"))</div>
            </div>
            <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:17px;padding:12px 14px;display:flex;flex-direction:column;gap:8px;">
              <div style="width:32px;height:32px;border-radius:10px;background:rgba(16,185,129,0.18);display:flex;align-items:center;justify-content:center;">\(sfIconUnlock(color: "#10B981", size: 15))</div>
              <div style="font-size:13px;font-weight:600;color:\(text);">\(t("Unlock Mac"))</div>
            </div>
          </div>

          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:17px;padding:12px 16px;display:flex;align-items:center;justify-content:space-between;gap:8px;">
            <span style="font-size:12.5px;font-weight:600;color:\(text);">\(t("Pause Auto-Lock for 30 Minutes"))</span>
            <span style="font-size:12px;font-weight:500;color:\(muted);white-space:nowrap;flex-shrink:0;">\(t("Snooze"))</span>
          </div>

          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;overflow:hidden;">
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:11px 16px;">
              <span style="font-size:13px;font-weight:600;color:\(text);">\(t("Keep Active in Background"))</span>
              <div class="switch-on"></div>
            </div>
            <div style="height:1px;background:\(hairline);"></div>
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:11px 16px;">
              <span style="font-size:13px;font-weight:600;color:\(text);">\(reqEveryTime)</span>
              <div class="switch-on"></div>
            </div>
          </div>
        </div>
        """

    case .pairedDark, .remoteLight, .privacySecurity:
        let faceIDLabel = iosCatalog.text("Face ID", locale: locale)
        let reqEveryTime = htmlEscape(iosCatalog.format("Require %@ Every Time", arg: faceIDLabel, locale: locale))
        let isLocked = (variant == .remoteLight)
        let isPrivacy = (variant == .privacySecurity)
        let aura = isLocked ? "rgba(245,158,11,0.22)" : "rgba(16,185,129,0.24)"
        let heroSub = isLocked ? "4.1 m · \(t("Lock Only"))" : "1.2 m · \(t("Confirm"))"
        let statusPill = isLocked
            ? #"<span class="pill pill-amber-light" style="font-size:12px;padding:4px 10px;">\#(t("Locked"))</span>"#
            : #"<span class="pill pill-green" style="font-size:12px;padding:4px 10px;">\#(t("Unlocked"))</span>"#
        let pauseLeft = isLocked ? t("Resume Auto-Lock") : t("Pause Auto-Lock for 30 Minutes")
        let pauseLeftColor = isLocked ? emeraldText : text
        let pauseRight = isLocked ? t("Active") : t("Snooze")

        let bottomSecurityChips = isPrivacy ? """
          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;padding:14px 15px;display:flex;flex-direction:column;gap:10px;">
            <div style="display:flex;align-items:center;justify-content:space-between;">
              <span style="font-size:11.5px;font-weight:700;letter-spacing:0.5px;color:\(muted);">\(p("CRYPTOGRAPHY & PRIVACY"))</span>
              \(sfIconShield(color: "#10B981", size: 16))
            </div>
            <div style="display:flex;flex-wrap:wrap;gap:7px;">
              <span class="pill pill-green" style="font-size:11.5px;padding:4px 9px;">HMAC-SHA256</span>
              <span class="pill pill-green" style="font-size:11.5px;padding:4px 9px;">ChaCha20-Poly1305</span>
              <span class="pill pill-sky" style="font-size:11.5px;padding:4px 9px;">\(p("Device-Only Keychain"))</span>
              <span class="pill pill-muted" style="font-size:11.5px;padding:4px 9px;">\(p("Zero Telemetry"))</span>
            </div>
            <div style="height:1px;background:\(hairline);"></div>
            <div style="display:flex;flex-direction:column;gap:8px;font-size:12px;">
              <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
                <span style="color:\(muted);">\(p("Keychain Sync"))</span>
                <span style="font-weight:600;color:\(text);white-space:nowrap;">\(p("Disabled (This Device Only)"))</span>
              </div>
              <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
                <span style="color:\(muted);">\(p("Session Verification"))</span>
                <span style="font-weight:600;color:\(text);white-space:nowrap;">\(p("Nonce + Timestamp Replay Guard"))</span>
              </div>
              <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;">
                <span style="color:\(muted);">\(p("Cloud Servers & Analytics"))</span>
                <span style="font-weight:600;color:#10B981;white-space:nowrap;">\(p("0 Network Requests"))</span>
              </div>
            </div>
          </div>

          <div style="text-align:center;font-size:12.5px;font-weight:600;color:#F43F5E;padding:2px 0 0;">\(t("Unpair Mac"))</div>
          <div style="text-align:center;font-size:11px;line-height:1.38;color:\(subtle);padding:0 10px;text-wrap:balance;">\(t("Keep AirLatch open in the background (don't swipe it away) so your Mac detects you automatically."))</div>
        """ : """
          <div style="text-align:center;font-size:13px;font-weight:600;color:#F43F5E;padding:4px 0;">\(t("Unpair Mac"))</div>
          <div style="text-align:center;font-size:11.5px;line-height:1.4;color:\(subtle);padding:0 12px;text-wrap:balance;">\(t("Keep AirLatch open in the background (don't swipe it away) so your Mac detects you automatically."))</div>
        """

        let tilesOrFocus = isPrivacy ? """
          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:18px;padding:13px 16px;display:flex;align-items:center;justify-content:space-between;gap:8px;">
            <span style="font-size:13px;font-weight:600;color:\(pauseLeftColor);">\(pauseLeft)</span>
            <span style="font-size:12px;font-weight:500;color:\(muted);white-space:nowrap;flex-shrink:0;">\(pauseRight)</span>
          </div>
        """ : """
          <div style="display:grid;grid-template-columns:1fr 1fr;gap:12px;">
            <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;padding:15px 16px;display:flex;flex-direction:column;gap:11px;">
              <div style="width:36px;height:36px;border-radius:11px;background:rgba(245,158,11,0.18);display:flex;align-items:center;justify-content:center;">\(sfIconLock(color: "#F59E0B", size: 17))</div>
              <div style="font-size:13.5px;font-weight:600;color:\(text);">\(t("Lock Now"))</div>
            </div>
            <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;padding:15px 16px;display:flex;flex-direction:column;gap:11px;">
              <div style="width:36px;height:36px;border-radius:11px;background:rgba(16,185,129,0.18);display:flex;align-items:center;justify-content:center;">\(sfIconUnlock(color: "#10B981", size: 17))</div>
              <div style="font-size:13.5px;font-weight:600;color:\(text);">\(t("Unlock Mac"))</div>
            </div>
          </div>

          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:19px;padding:14px 16px;display:flex;align-items:center;justify-content:space-between;gap:8px;">
            <span style="font-size:13px;font-weight:600;color:\(pauseLeftColor);">\(pauseLeft)</span>
            <span style="font-size:12px;font-weight:500;color:\(muted);white-space:nowrap;flex-shrink:0;">\(pauseRight)</span>
          </div>
        """

        let stackGap = isPrivacy ? "10px" : "13px"
        let prefPad = isPrivacy ? "11.5px 16px" : "13.5px 16px"

        bodyHTML = """
        <div style="padding:4px 16px 14px;display:flex;flex-direction:column;gap:\(stackGap);">
          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:21px;padding:\(isPrivacy ? "14px 16px" : "16px");display:flex;align-items:center;gap:12px;background-image:radial-gradient(circle at top, \(aura), transparent 72%);">
            <div style="width:46px;height:46px;border-radius:14px;background:\(ctrlBg);display:flex;align-items:center;justify-content:center;flex-shrink:0;">
              \(sfIconLaptop(color: text, size: 22))
            </div>
            <div style="flex:1;min-width:0;">
              <div style="font-size:15.5px;font-weight:600;color:\(text);">MacBook Pro</div>
              <div style="font-size:12.5px;color:\(muted);margin-top:2px;">\(heroSub)</div>
            </div>
            \(statusPill)
          </div>

          \(tilesOrFocus)

          <div style="background:\(cardBg);border:1px solid \(cardBorder);border-radius:20px;overflow:hidden;">
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:\(prefPad);">
              <span style="font-size:13px;font-weight:600;color:\(text);">\(t("Keep Active in Background"))</span>
              <div class="switch-on"></div>
            </div>
            <div style="height:1px;background:\(hairline);"></div>
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:\(prefPad);">
              <span style="font-size:13px;font-weight:600;color:\(text);">\(reqEveryTime)</span>
              <div class="switch-on"></div>
            </div>
            <div style="height:1px;background:\(hairline);"></div>
            <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:\(prefPad);">
              <span style="font-size:13px;font-weight:600;color:\(text);">\(t("Notify When Mac Auto-Locks"))</span>
              <div class="switch-on"></div>
            </div>
          </div>

          \(bottomSecurityChips)
        </div>
        """
    }

    return """
    <div style="flex:1;display:flex;flex-direction:column;">
      \(header)
      \(bodyHTML)
    </div>
    """
}

// MARK: - Scene Builders

func makeHeroShowcaseHTML(
    macIconURI: String,
    iosIconURI: String,
    iosCatalog: StringCatalog,
    posterCatalog: StringCatalog
) -> String {
    let menuBar = macMenuBarPopoverHTML(macIconURI: macIconURI, widthPx: 416, showExtraDevice: true)
    let hud = macCountdownHUDHTML(widthPx: 468)
    let phone = iphoneFrameHTML(
        frameWidth: 468,
        frameHeight: 988,
        isLightScreen: false,
        scale: 1.15,
        screenHTML: iosScreenHTML(
            iosIconURI: iosIconURI,
            variant: .pairedDark,
            locale: .enUS,
            iosCatalog: iosCatalog,
            posterCatalog: posterCatalog
        )
    )

    return """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8" />
      <style>
        \(baseCSS)
        body {
          background:
            radial-gradient(960px 680px at 26% 36%, rgba(16,185,129,0.16), transparent 65%),
            radial-gradient(880px 680px at 78% 54%, rgba(56,189,248,0.12), transparent 65%),
            linear-gradient(145deg, #0B1018 0%, #070A0F 55%, #06090E 100%);
          color: #F5F7FA;
          position: relative;
        }
        .grid-bg {
          position: absolute; inset: 0;
          background-image:
            linear-gradient(rgba(255,255,255,0.024) 1px, transparent 1px),
            linear-gradient(90deg, rgba(255,255,255,0.024) 1px, transparent 1px);
          background-size: 64px 64px;
        }
      </style>
    </head>
    <body>
      <div class="grid-bg"></div>

      <!-- Subtle macOS Menu Bar Strip Anchored Above Popover -->
      <div style="position:absolute;top:56px;left:165px;width:476px;height:42px;border-radius:12px;background:rgba(24,28,36,0.82);border:1px solid rgba(255,255,255,0.11);display:flex;align-items:center;justify-content:space-between;padding:0 16px;font-size:13.5px;color:rgba(245,247,250,0.80);box-shadow:0 12px 30px rgba(0,0,0,0.35);">
        <span style="font-weight:600;color:rgba(245,247,250,0.68);">Finder · MacBook Pro</span>
        <div style="display:flex;align-items:center;gap:15px;">
          <div style="display:flex;align-items:center;gap:7px;padding:4px 11px;border-radius:7px;background:rgba(16,185,129,0.20);border:1px solid rgba(16,185,129,0.34);color:#34D399;font-weight:600;">
            \(sfIconLock(color: "#34D399", size: 13))
            <span class="mono">1.2 m</span>
          </div>
          <span>92%</span>
          <span>9:41 AM</span>
        </div>
      </div>

      <!-- Left Stage: macOS Popover + Floating Countdown HUD -->
      <div style="position:absolute;left:195px;top:126px;">
        \(menuBar)
      </div>

      <div style="position:absolute;left:140px;top:856px;">
        \(hud)
      </div>

      <!-- Encrypted BLE Link Bridge Centered Between Mac Popover (x=611) & iPhone (x=1456) -->
      <svg style="position:absolute;left:624px;top:370px;" width="818" height="320" viewBox="0 0 818 320" fill="none">
        <defs>
          <linearGradient id="bleArc" x1="0" y1="0" x2="1" y2="0">
            <stop offset="0%" stop-color="#10B981" stop-opacity="0.88" />
            <stop offset="50%" stop-color="#38BDF8" stop-opacity="0.95" />
            <stop offset="100%" stop-color="#10B981" stop-opacity="0.88" />
          </linearGradient>
        </defs>
        <path d="M20 145 C 260 32, 558 32, 798 155" stroke="url(#bleArc)" stroke-width="3" stroke-dasharray="8 8" />
        <path d="M20 175 C 265 256, 555 256, 798 185" stroke="rgba(16,185,129,0.24)" stroke-width="2" />
        <circle cx="20" cy="145" r="6" fill="#10B981" />
        <circle cx="798" cy="155" r="6" fill="#10B981" />
      </svg>

      <div style="position:absolute;left:1033px;top:416px;transform:translateX(-50%);padding:12px 20px;border-radius:16px;background:rgba(19,24,34,0.94);border:1px solid rgba(56,189,248,0.38);box-shadow:0 20px 50px rgba(0,0,0,0.48);display:flex;align-items:center;gap:12px;white-space:nowrap;">
        <span style="width:10px;height:10px;border-radius:50%;background:#10B981;box-shadow:0 0 12px #10B981;"></span>
        <div>
          <div style="font-size:13.5px;font-weight:700;color:#F5F7FA;">Bluetooth LE Proximity · 1.2 m</div>
          <div class="mono" style="font-size:11.5px;color:#38BDF8;margin-top:2px;">HMAC-SHA256 · ChaCha20-Poly1305</div>
        </div>
      </div>

      <!-- Right Stage: Titanium iPhone Companion -->
      <div style="position:absolute;right:156px;top:116px;">
        \(phone)
      </div>

      <!-- Crisp Studio Caption Pill -->
      <div style="position:absolute;left:50%;bottom:44px;transform:translateX(-50%);padding:11px 22px;border-radius:999px;background:rgba(19,24,34,0.84);border:1px solid rgba(255,255,255,0.10);display:flex;align-items:center;gap:16px;font-size:14px;color:rgba(232,238,248,0.78);white-space:nowrap;">
        <span style="color:#10B981;font-weight:700;">AirLatch</span>
        <span style="opacity:0.35;">·</span>
        <span>Zero-Cloud Local Proximity</span>
        <span style="opacity:0.35;">·</span>
        <span>Kalman RSSI + Hysteresis</span>
        <span style="opacity:0.35;">·</span>
        <span>macOS 14+ &amp; iOS 17+</span>
      </div>
    </body>
    </html>
    """
}

func makeSocialPreviewHTML(macIconURI: String) -> String {
    return """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8" />
      <style>
        \(baseCSS)
        body {
          background:
            radial-gradient(720px 520px at 80% 35%, rgba(16,185,129,0.18), transparent 65%),
            radial-gradient(560px 440px at 66% 78%, rgba(245,158,11,0.12), transparent 62%),
            linear-gradient(135deg, #0B1018 0%, #070A0F 100%);
          color: #F5F7FA;
          display: flex;
          align-items: center;
          padding: 0 72px;
          gap: 44px;
        }
      </style>
    </head>
    <body>
      <div style="flex:1.15;display:flex;flex-direction:column;gap:22px;">
        <div style="display:flex;align-items:center;gap:18px;">
          <img src="\(macIconURI)" style="width:74px;height:74px;border-radius:18px;box-shadow:0 16px 36px rgba(0,0,0,0.45);" />
          <div>
            <div style="font-size:15px;font-weight:700;letter-spacing:0.6px;color:#10B981;text-transform:uppercase;">macOS &amp; iOS</div>
            <div style="font-size:44px;font-weight:800;letter-spacing:-0.03em;line-height:1.05;">AirLatch</div>
          </div>
        </div>

        <h1 style="font-size:42px;font-weight:750;line-height:1.12;letter-spacing:-0.03em;">
          Walk away to lock.<br/>Walk back to unlock.
        </h1>

        <p style="font-size:20px;line-height:1.45;color:rgba(232,238,248,0.72);max-width:560px;">
          Zero-cloud Bluetooth LE proximity for Mac with Kalman RSSI filtering and local Keychain encryption.
        </p>

        <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap;">
          <span class="pill pill-green" style="font-size:14px;padding:7px 14px;">Zero-Cloud BLE</span>
          <span class="pill pill-sky" style="font-size:14px;padding:7px 14px;">ChaCha20-Poly1305</span>
          <span class="pill pill-muted" style="font-size:14px;padding:7px 14px;">airlatch.sthfun.app</span>
        </div>
      </div>

      <div style="flex:0.95;position:relative;height:520px;">
        <!-- Back Card: Popover Snapshot -->
        <div style="position:absolute;right:18px;top:24px;width:360px;padding:20px;border-radius:22px;background:rgba(27,30,37,0.96);border:1px solid rgba(255,255,255,0.14);box-shadow:0 30px 70px rgba(0,0,0,0.6);">
          <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:16px;">
            <div style="display:flex;align-items:center;gap:9px;">
              <span style="width:10px;height:10px;border-radius:50%;background:#10B981;box-shadow:0 0 10px #10B981;"></span>
              <span style="font-size:16px;font-weight:600;">iPhone 16 Pro</span>
            </div>
            <span class="pill pill-green">Connected</span>
          </div>
          <div style="display:flex;align-items:baseline;justify-content:space-between;margin-bottom:14px;">
            <span style="font-size:32px;font-weight:750;letter-spacing:-0.02em;">1.2 m <span style="font-size:15px;font-weight:500;color:rgba(232,238,248,0.64);">away</span></span>
            <span style="font-size:13.5px;color:rgba(232,238,248,0.64);">Lock 3.5 m</span>
          </div>
          <div style="height:6px;border-radius:999px;background:rgba(255,255,255,0.12);overflow:hidden;">
            <div style="width:36%;height:100%;background:linear-gradient(90deg,#10B981,#34D399);"></div>
          </div>
        </div>

        <!-- Front Card: Face ID Approval -->
        <div style="position:absolute;left:0;bottom:32px;width:390px;padding:24px;border-radius:24px;background:rgba(19,24,34,0.98);border:1.5px solid rgba(245,158,11,0.52);box-shadow:0 32px 80px rgba(0,0,0,0.68), 0 0 44px rgba(245,158,11,0.16);display:flex;flex-direction:column;gap:14px;">
          <div style="display:flex;align-items:center;justify-content:space-between;">
            <span style="font-size:12.5px;font-weight:700;letter-spacing:0.6px;color:#F59E0B;">UNLOCK REQUEST</span>
            <span class="pill pill-amber">14s</span>
          </div>
          <div style="display:flex;align-items:center;gap:14px;">
            <div style="width:48px;height:48px;border-radius:14px;background:rgba(245,158,11,0.18);display:flex;align-items:center;justify-content:center;flex-shrink:0;">
              \(sfIconLaptop(color: "#F59E0B", size: 24))
            </div>
            <div>
              <div style="font-size:17px;font-weight:700;">MacBook Pro</div>
              <div style="font-size:13.5px;color:rgba(232,238,248,0.68);">Tap Unlock with Face ID</div>
            </div>
          </div>
          <div style="display:grid;grid-template-columns:1fr 1.3fr;gap:10px;margin-top:4px;">
            <div style="padding:11px;border-radius:11px;background:rgba(255,255,255,0.10);text-align:center;font-size:14px;font-weight:600;">Ignore</div>
            <div style="padding:11px;border-radius:11px;background:#10B981;color:#042F2E;display:flex;align-items:center;justify-content:center;gap:7px;font-size:14px;font-weight:700;">
              \(sfIconFaceID(color: "#042F2E", size: 17))
              <span>Unlock Mac</span>
            </div>
          </div>
        </div>
      </div>
    </body>
    </html>
    """
}

func makeMacOverviewHTML(macIconURI: String) -> String {
    let menuBar = macMenuBarPopoverHTML(macIconURI: macIconURI, widthPx: 360, showExtraDevice: true)
    let hud = macCountdownHUDHTML(widthPx: 430)

    let settingsWindow = """
    <div style="width:860px;height:660px;border-radius:22px;overflow:hidden;border:1px solid rgba(255,255,255,0.14);box-shadow:0 34px 90px rgba(0,0,0,0.65);display:flex;background:rgba(27,30,37,0.96);color:#F5F7FA;">
      <!-- Sidebar -->
      <div style="width:225px;background:rgba(19,22,27,0.95);border-right:1px solid rgba(255,255,255,0.08);padding:18px 15px;display:flex;flex-direction:column;gap:16px;">
        <div style="display:flex;gap:8px;padding-left:4px;">
          <span style="width:12px;height:12px;border-radius:50%;background:#FF5F57;"></span>
          <span style="width:12px;height:12px;border-radius:50%;background:#FEBC2E;"></span>
          <span style="width:12px;height:12px;border-radius:50%;background:#28C840;"></span>
        </div>
        <div style="display:flex;align-items:center;gap:10px;padding:11px;border-radius:13px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.09);">
          <img src="\(macIconURI)" style="width:32px;height:32px;border-radius:7px;" />
          <div>
            <div style="font-size:13.5px;font-weight:600;">AirLatch</div>
            <div style="font-size:11.5px;color:rgba(232,238,248,0.64);">Connected · 1.2 m</div>
          </div>
        </div>
        <div style="display:flex;flex-direction:column;gap:5px;font-size:13.5px;font-weight:500;">
          <div style="padding:9px 12px;border-radius:9px;color:rgba(232,238,248,0.64);">General</div>
          <div style="padding:9px 12px;border-radius:9px;color:rgba(232,238,248,0.64);">Devices</div>
          <div style="padding:9px 12px;border-radius:9px;background:rgba(255,255,255,0.11);color:#F5F7FA;font-weight:600;">Auto-Lock</div>
          <div style="padding:9px 12px;border-radius:9px;color:rgba(232,238,248,0.64);">Security</div>
          <div style="padding:9px 12px;border-radius:9px;color:rgba(232,238,248,0.64);">About</div>
        </div>
      </div>

      <!-- Detail Pane -->
      <div style="flex:1;display:flex;flex-direction:column;padding:24px 28px;gap:16px;">
        <div style="font-size:18px;font-weight:600;">Auto-Lock</div>
        <div style="height:1px;background:rgba(255,255,255,0.085);"></div>

        <!-- Distance Bar Card -->
        <div style="padding:16px;border-radius:15px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.10);display:flex;flex-direction:column;gap:13px;">
          <div style="display:flex;align-items:baseline;justify-content:space-between;">
            <span style="font-size:14px;font-weight:600;">Current: 1.2 m</span>
            <span style="font-size:13px;color:rgba(232,238,248,0.64);">Return 2.5 m · Lock 3.5 m</span>
          </div>
          <div style="position:relative;height:14px;border-radius:999px;background:rgba(255,255,255,0.10);overflow:hidden;">
            <div style="width:18%;height:100%;background:linear-gradient(90deg,#10B981,#34D399);border-radius:999px;"></div>
            <div style="position:absolute;left:34%;top:0;bottom:0;width:2px;background:#38BDF8;"></div>
            <div style="position:absolute;left:46%;top:0;bottom:0;width:2px;background:#F59E0B;"></div>
          </div>
          <div style="display:flex;align-items:center;gap:8px;flex-wrap:wrap;">
            <span style="padding:6px 11px;border-radius:8px;background:rgba(255,255,255,0.10);font-size:12px;">Close · 2 m</span>
            <span style="padding:6px 11px;border-radius:8px;background:#10B981;color:#042F2E;font-size:12px;font-weight:700;">Standard · 3.5 m</span>
            <span style="padding:6px 11px;border-radius:8px;background:rgba(255,255,255,0.10);font-size:12px;">Far · 6 m</span>
            <span style="margin-left:auto;padding:6px 11px;border-radius:8px;background:rgba(255,255,255,0.10);font-size:12px;">Use Current Spot</span>
          </div>
        </div>

        <!-- Guards Card -->
        <div style="border-radius:15px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.10);overflow:hidden;">
          <div style="display:flex;align-items:center;justify-content:space-between;padding:13px 16px;">
            <div>
              <div style="font-size:13.5px;font-weight:600;">Countdown before locking: 8s</div>
              <div style="font-size:12px;color:rgba(232,238,248,0.62);margin-top:2px;">Shows a quick cancel popup on screen before locking.</div>
            </div>
            <div style="display:flex;gap:6px;">
              <span style="padding:4px 11px;border-radius:7px;background:rgba(255,255,255,0.11);font-weight:700;">-</span>
              <span style="padding:4px 11px;border-radius:7px;background:rgba(255,255,255,0.11);font-weight:700;">+</span>
            </div>
          </div>
          <div style="height:1px;background:rgba(255,255,255,0.085);"></div>
          <div style="display:flex;align-items:center;justify-content:space-between;padding:13px 16px;">
            <div>
              <div style="font-size:13.5px;font-weight:600;">Don't lock during calls or meetings</div>
              <div style="font-size:12px;color:rgba(232,238,248,0.62);margin-top:2px;">Keeps screen awake while microphone or camera is active</div>
            </div>
            <div class="switch-on"></div>
          </div>
          <div style="height:1px;background:rgba(255,255,255,0.085);"></div>
          <div style="display:flex;align-items:center;justify-content:space-between;padding:13px 16px;">
            <div>
              <div style="font-size:13.5px;font-weight:600;">Don't lock while typing or moving mouse</div>
              <div style="font-size:12px;color:rgba(232,238,248,0.62);margin-top:2px;">Assumes you are actively using this Mac</div>
            </div>
            <div class="switch-on"></div>
          </div>
        </div>

        <!-- Safe Wi-Fi & Two-Point Calibration Card -->
        <div style="padding:15px 16px;border-radius:15px;background:rgba(255,255,255,0.055);border:1px solid rgba(255,255,255,0.10);display:flex;align-items:center;justify-content:space-between;">
          <div>
            <div style="font-size:13.5px;font-weight:600;">Safe Wi-Fi &amp; Two-Point Calibration</div>
            <div style="font-size:12px;color:rgba(232,238,248,0.62);margin-top:2px;">1 m (-58 dBm) + 3 m (-74 dBm) slope verified</div>
          </div>
          <span class="pill pill-sky">Home-WiFi-5G</span>
        </div>
      </div>
    </div>
    """

    let modesCard = """
    <div style="width:430px;padding:24px;border-radius:20px;background:rgba(19,24,34,0.92);border:1px solid rgba(255,255,255,0.12);box-shadow:0 26px 70px rgba(0,0,0,0.55);display:flex;flex-direction:column;gap:16px;">
      <div style="font-size:12px;font-weight:700;letter-spacing:0.6px;color:#10B981;">PROGRESSIVE SECURITY MODES</div>
      <div style="padding:14px 16px;border-radius:13px;background:rgba(255,255,255,0.05);border:1px solid rgba(255,255,255,0.08);">
        <div style="display:flex;align-items:center;justify-content:space-between;">
          <span style="font-size:15px;font-weight:700;">1. Lock Only</span>
          <span class="pill pill-green" style="font-size:11.5px;padding:3px 9px;">Default</span>
        </div>
        <div style="font-size:12.5px;color:rgba(232,238,248,0.68);margin-top:5px;">Zero stored login credentials. Locks automatically when stepping away.</div>
      </div>
      <div style="padding:14px 16px;border-radius:13px;background:rgba(255,255,255,0.05);border:1px solid rgba(255,255,255,0.08);">
        <div style="display:flex;align-items:center;justify-content:space-between;">
          <span style="font-size:15px;font-weight:700;">2. Auto Unlock</span>
          <span class="pill pill-sky" style="font-size:11.5px;padding:3px 9px;">Hands-Free</span>
        </div>
        <div style="font-size:12.5px;color:rgba(232,238,248,0.68);margin-top:5px;">Keychain Data Protection entry with OpenDirectory validation and retry breaker.</div>
      </div>
      <div style="padding:14px 16px;border-radius:13px;background:rgba(255,255,255,0.05);border:1px solid rgba(255,255,255,0.08);">
        <div style="display:flex;align-items:center;justify-content:space-between;">
          <span style="font-size:15px;font-weight:700;">3. Confirm on iPhone</span>
          <span class="pill pill-amber" style="font-size:11.5px;padding:3px 9px;">Face ID</span>
        </div>
        <div style="font-size:12.5px;color:rgba(232,238,248,0.68);margin-top:5px;">Encrypted return notification approved locally via Face ID or Touch ID.</div>
      </div>
    </div>
    """

    return """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8" />
      <style>
        \(baseCSS)
        body {
          background:
            radial-gradient(880px 580px at 18% 45%, rgba(16,185,129,0.14), transparent 65%),
            radial-gradient(760px 520px at 82% 45%, rgba(245,158,11,0.10), transparent 65%),
            linear-gradient(155deg, #0B1018 0%, #070A0F 100%);
          color: #F5F7FA;
          display: flex;
          flex-direction: column;
          justify-content: center;
          padding: 46px 64px;
          gap: 34px;
        }
      </style>
    </head>
    <body>
      <div style="display:flex;align-items:center;justify-content:space-between;">
        <div style="display:flex;align-items:center;gap:14px;">
          <img src="\(macIconURI)" style="width:42px;height:42px;border-radius:10px;" />
          <div>
            <div style="font-size:22px;font-weight:700;letter-spacing:-0.02em;">AirLatch for macOS</div>
            <div style="font-size:14.5px;color:rgba(232,238,248,0.68);">Menu Bar Control · 5-Tab Settings · Non-Activating Countdown HUD</div>
          </div>
        </div>
        <div style="display:flex;gap:10px;">
          <span class="pill pill-green">Swift 6 Strict Concurrency</span>
          <span class="pill pill-sky">macOS 14+</span>
        </div>
      </div>

      <div style="display:flex;align-items:flex-start;justify-content:center;gap:32px;">
        <div style="padding-top:16px;">\(menuBar)</div>
        <div>\(settingsWindow)</div>
        <div style="display:flex;flex-direction:column;gap:28px;padding-top:12px;">
          \(hud)
          \(modesCard)
        </div>
      </div>
    </body>
    </html>
    """
}

func makeAppStorePosterHTML(
    iosIconURI: String,
    poster: PosterDefinition,
    locale: PosterLocale,
    iosCatalog: StringCatalog,
    posterCatalog: StringCatalog,
    canvasWidth: Int
) -> String {
    let factor = Double(canvasWidth) / 1320.0
    let padTop = Int(round((locale.isCJK ? 136.0 : 132.0) * factor))
    let padSide = Int(round(92.0 * factor))
    let padBottom = Int(round(84.0 * factor))
    let kickerSize = Int(round(28.0 * factor))
    let h1Size = Int(round((locale.isCJK ? 86.0 : 100.0) * factor))
    let h1LineHeight = locale.isCJK ? "1.18" : "1.06"
    let h1Tracking = locale.isCJK ? "-0.015em" : "-0.036em"
    let subSize = Int(round((locale.isCJK ? 32.0 : 38.0) * factor))
    let subLineHeight = locale.isCJK ? "1.48" : "1.42"
    let kickerTransform = locale.isCJK ? "none" : "uppercase"
    let kickerTracking = locale.isCJK ? "3px" : "2.4px"
    let copyGap = Int(round(26.0 * factor))
    let copyMaxW = Int(round((locale.isCJK ? 1140.0 : 1120.0) * factor))
    let subMaxW = Int(round((locale.isCJK ? 1080.0 : 990.0) * factor))

    let kicker = posterCatalog.text(poster.kicker, locale: locale)
    let headlineLine1 = posterCatalog.text(poster.headlineLine1, locale: locale)
    let headlineLine2 = posterCatalog.text(poster.headlineLine2, locale: locale)
    let subtitle = posterCatalog.text(poster.subtitle, locale: locale)

    let phone = iphoneFrameHTML(
        frameWidth: Int(round(1020.0 * factor)),
        frameHeight: Int(round(2080.0 * factor)),
        isLightScreen: (poster.variant == .remoteLight),
        scale: 2.38 * factor,
        screenHTML: iosScreenHTML(
            iosIconURI: iosIconURI,
            variant: poster.variant,
            locale: locale,
            iosCatalog: iosCatalog,
            posterCatalog: posterCatalog
        )
    )

    return """
    <!doctype html>
    <html lang="\(locale.htmlLang)">
    <head>
      <meta charset="utf-8" />
      <style>
        \(baseCSS)
        body {
          font-family: \(locale.fontFamily);
          background:
            radial-gradient(960px 840px at 50% 18%, \(poster.accentGlow), transparent 64%),
            radial-gradient(880px 760px at 50% 84%, rgba(16,185,129,0.12), transparent 65%),
            linear-gradient(180deg, #0D1420 0%, #070A0F 58%, #05070B 100%);
          color: #F5F7FA;
          display: flex;
          flex-direction: column;
          align-items: center;
          padding: \(padTop)px \(padSide)px \(padBottom)px;
        }
      </style>
    </head>
    <body>
      <div style="text-align:center;display:flex;flex-direction:column;align-items:center;gap:\(copyGap)px;max-width:\(copyMaxW)px;">
        <div style="font-size:\(kickerSize)px;font-weight:700;letter-spacing:\(kickerTracking);text-transform:\(kickerTransform);color:\(poster.kickerColor);">\(htmlEscape(kicker))</div>
        <h1 style="font-size:\(h1Size)px;font-weight:800;line-height:\(h1LineHeight);letter-spacing:\(h1Tracking);color:#F8FAFC;">
          \(htmlEscape(headlineLine1))<br/>\(htmlEscape(headlineLine2))
        </h1>
        <p style="font-size:\(subSize)px;line-height:\(subLineHeight);color:rgba(232,238,248,0.74);max-width:\(subMaxW)px;text-wrap:balance;">
          \(htmlEscape(subtitle))
        </p>
      </div>

      <div style="margin-top:auto;">
        \(phone)
      </div>
    </body>
    </html>
    """
}

struct PosterDefinition {
    let filename: String
    let kicker: String
    let kickerColor: String
    let headlineLine1: String
    let headlineLine2: String
    let subtitle: String
    let accentGlow: String
    let variant: IOSScreenVariant
}

// MARK: - Main Entrypoint

@MainActor
func run() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    let screenshotsOnly = CommandLine.arguments.contains("--screenshots-only")
    let repoRoot = resolveRepoRoot()
    let macIconURL = repoRoot.appendingPathComponent("Apps/AirLatchMac/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png")
    let iosIconURL = repoRoot.appendingPathComponent("Apps/AirLatchiOS/Assets.xcassets/AppIcon.appiconset/icon_1024.png")

    let iosCatalog = try StringCatalog(fileURL: repoRoot.appendingPathComponent("Apps/AirLatchiOS/Localizable.xcstrings"))
    let posterCatalog = try StringCatalog(fileURL: repoRoot.appendingPathComponent("packaging/appstore/screenshot-copy.xcstrings"))

    let macIconURI = try base64DataURI(for: macIconURL)
    let iosIconURI = try base64DataURI(for: iosIconURL)

    let docsDir = repoRoot.appendingPathComponent("docs/assets")
    let appStoreBaseDir = repoRoot.appendingPathComponent("packaging/appstore/screenshots")

    let posters: [PosterDefinition] = [
        PosterDefinition(
            filename: "01-proximity-dashboard.png",
            kicker: "Bluetooth Proximity",
            kickerColor: "#10B981",
            headlineLine1: "Walk away to lock.",
            headlineLine2: "Return to unlock.",
            subtitle: "Automatic Bluetooth LE proximity for your Mac — 100% local, zero cloud.",
            accentGlow: "rgba(16,185,129,0.24)",
            variant: .pairedDark
        ),
        PosterDefinition(
            filename: "02-face-id-approval.png",
            kicker: "Face ID Approval",
            kickerColor: "#F59E0B",
            headlineLine1: "Approve unlocks",
            headlineLine2: "with Face ID.",
            subtitle: "Confirm return-to-desk unlock requests right on your iPhone with a single tap.",
            accentGlow: "rgba(245,158,11,0.22)",
            variant: .mode3Confirm
        ),
        PosterDefinition(
            filename: "03-remote-control.png",
            kicker: "Remote Control & Snooze",
            kickerColor: "#38BDF8",
            headlineLine1: "Instant remote lock",
            headlineLine2: "& 30-min snooze.",
            subtitle: "Lock or unlock your Mac from across the room, or pause auto-lock during talks.",
            accentGlow: "rgba(56,189,248,0.22)",
            variant: .remoteLight
        ),
        PosterDefinition(
            filename: "04-instant-qr-pairing.png",
            kicker: "Instant Setup",
            kickerColor: "#10B981",
            headlineLine1: "Pair in seconds",
            headlineLine2: "with a local QR code.",
            subtitle: "Install the free Mac app and scan the local QR code — no accounts ever.",
            accentGlow: "rgba(16,185,129,0.22)",
            variant: .onboardingQR
        ),
        PosterDefinition(
            filename: "05-zero-cloud-privacy.png",
            kicker: "Zero Cloud Privacy",
            kickerColor: "#38BDF8",
            headlineLine1: "Zero cloud servers.",
            headlineLine2: "Encrypted locally.",
            subtitle: "HMAC-SHA256 handshake, ChaCha20-Poly1305 frames, and device-only Keychain.",
            accentGlow: "rgba(56,189,248,0.24)",
            variant: .privacySecurity
        ),
    ]

    let posterTargets: [(folder: String, width: Int, height: Int)] = [
        ("iphone-6.9", 1320, 2868),
        ("iphone-6.3", 1206, 2622),
    ]

    var specs: [RenderSpec] = []
    if !screenshotsOnly {
        specs.append(contentsOf: [
            RenderSpec(
                outputPath: docsDir.appendingPathComponent("hero-showcase.png").path,
                width: 2080,
                height: 1260,
                html: makeHeroShowcaseHTML(
                    macIconURI: macIconURI,
                    iosIconURI: iosIconURI,
                    iosCatalog: iosCatalog,
                    posterCatalog: posterCatalog
                )
            ),
            RenderSpec(
                outputPath: docsDir.appendingPathComponent("social-preview.png").path,
                width: 1280,
                height: 640,
                html: makeSocialPreviewHTML(macIconURI: macIconURI)
            ),
            RenderSpec(
                outputPath: docsDir.appendingPathComponent("macos-overview.png").path,
                width: 1920,
                height: 1080,
                html: makeMacOverviewHTML(macIconURI: macIconURI)
            ),
        ])
    }

    for locale in PosterLocale.allCases {
        let localeDir = appStoreBaseDir.appendingPathComponent(locale.folderName)
        for target in posterTargets {
            let dir = localeDir.appendingPathComponent(target.folder)
            for poster in posters {
                specs.append(RenderSpec(
                    outputPath: dir.appendingPathComponent(poster.filename).path,
                    width: target.width,
                    height: target.height,
                    html: makeAppStorePosterHTML(
                        iosIconURI: iosIconURI,
                        poster: poster,
                        locale: locale,
                        iosCatalog: iosCatalog,
                        posterCatalog: posterCatalog,
                        canvasWidth: target.width
                    )
                ))
            }
        }
    }

    let renderer = OffscreenRenderer()
    for spec in specs {
        try await renderer.render(spec)
        print("Generated \(spec.outputPath) (\(spec.width)x\(spec.height))")
    }
}

Task { @MainActor in
    do {
        try await run()
        exit(0)
    } catch {
        fputs("Asset generation failed: \(error)\n", stderr)
        exit(1)
    }
}

RunLoop.main.run()
