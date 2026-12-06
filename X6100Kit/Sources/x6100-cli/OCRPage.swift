// x6100-cli ocr FOLDER [--own CALL] [--out FILE.html] [--model sstv_ocr.bin] [--cty cty.dat]
//
// The callsigns on the pictures of a folder, read by the 1KO125 firmware's
// networks and rules (SSTVOCRLib, as the iPad app reads them), in a page
// (FOLDER/ocr.html): every picture with its lines found, the suggestions
// and every callsign found. macOS only (ImageIO). A labels.csv in the
// folder (file,callsigns,sender, as for sstv-callsign-ml) is shown too.

import Foundation
import X6100Kit
#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO
#endif

func runOCRPage(_ args: [String]) -> Int32 {
    #if canImport(ImageIO) && canImport(CoreGraphics)
    var folder: String?
    var own: String?
    var out: String?
    var model: String?
    var cty: String?
    var it = args.makeIterator()
    while let a = it.next() {
        switch a {
        case "--own": own = it.next()
        case "--out": out = it.next()
        case "--model": model = it.next()
        case "--cty": cty = it.next()
        default: folder = a
        }
    }
    guard let folder else {
        print("usage: x6100-cli ocr FOLDER [--own CALL] [--out FILE.html] [--model sstv_ocr.bin] [--cty cty.dat]")
        return 2
    }
    let dir = URL(fileURLWithPath: folder, isDirectory: true)
    let res = OCRFiles.resources()
    let modelURL = model.map { URL(fileURLWithPath: $0) } ?? res?.appendingPathComponent("sstv_ocr.bin")
    let ctyURL = cty.map { URL(fileURLWithPath: $0) } ?? res?.appendingPathComponent("cty.dat")
    guard let modelURL, let ctyURL, let reader = SSTVCallsignReader(model: modelURL, cty: ctyURL) else {
        print("cannot load sstv_ocr.bin / cty.dat (Shared/Resources, or --model and --cty)")
        return 1
    }
    let exts: Set<String> = ["png", "jpg", "jpeg", "bmp", "gif", "tif", "tiff"]
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
        .filter { !$0.hasPrefix(".") && exts.contains(($0 as NSString).pathExtension.lowercased()) }
        .sorted()
    guard !names.isEmpty else { print("no pictures in \(dir.path)"); return 1 }
    let labels = OCRFiles.labels(dir.appendingPathComponent("labels.csv"))
    let outURL = out.map { URL(fileURLWithPath: $0) } ?? dir.appendingPathComponent("ocr.html")

    var rows: [OCRPage.Row] = []
    for (i, name) in names.enumerated() {
        let url = dir.appendingPathComponent(name)
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let rgb = OCRFiles.rgb(image),
              let result = reader.read(rgb: rgb, width: image.width, height: image.height, own: own, threads: 2) else {
            print("[\(i + 1)/\(names.count)] \(name): cannot read")
            continue
        }
        print("[\(i + 1)/\(names.count)] \(name): \(result.suggestions.joined(separator: " "))")
        rows.append(OCRPage.Row(name: name, src: OCRFiles.link(url, from: outURL),
                                height320: Int((Double(image.height) * 320 / Double(image.width)).rounded()),
                                size: "\(image.width)×\(image.height)", label: labels[name], result: result))
    }
    do {
        try OCRPage.html(rows: rows, folder: dir.path, own: own).write(to: outURL, atomically: true, encoding: .utf8)
    } catch {
        print("cannot write \(outURL.path): \(error.localizedDescription)")
        return 1
    }
    print("\(rows.count) pictures: \(outURL.path)")
    return 0
    #else
    print("x6100-cli ocr: macOS only")
    return 1
    #endif
}

#if canImport(ImageIO) && canImport(CoreGraphics)
enum OCRFiles {
    /// Shared/Resources of the repository: from the current folder (swift
    /// run in X6100Kit, or the repository) or from this source file.
    static func resources() -> URL? {
        let fm = FileManager.default
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath)
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for base in [cwd.appendingPathComponent("../Shared/Resources"), cwd.appendingPathComponent("Shared/Resources"),
                     source.appendingPathComponent("../../../Shared/Resources")] {
            let u = base.standardized
            if fm.fileExists(atPath: u.appendingPathComponent("sstv_ocr.bin").path) { return u }
        }
        return nil
    }

    /// The image's pixels as RGB, 3 bytes each.
    static func rgb(_ image: CGImage) -> [UInt8]? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ok = rgba.withUnsafeMutableBytes { p -> Bool in
            guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var out = [UInt8](repeating: 0, count: w * h * 3)
        for i in 0..<(w * h) {
            out[i * 3] = rgba[i * 4]
            out[i * 3 + 1] = rgba[i * 4 + 1]
            out[i * 3 + 2] = rgba[i * 4 + 2]
        }
        return out
    }

    /// labels.csv: file → "callsigns · sender".
    static func labels(_ url: URL) -> [String: String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline).dropFirst() {
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            }
            guard let file = f.first, !file.isEmpty else { continue }
            let calls = f.count > 1 ? f[1] : "", sender = f.count > 2 ? f[2] : ""
            out[file] = (calls.isEmpty ? "none readable" : calls) + (sender.isEmpty ? "" : " · sender \(sender)")
        }
        return out
    }

    /// The picture as the page links it: its name when they share the folder.
    static func link(_ picture: URL, from page: URL) -> String {
        if picture.deletingLastPathComponent().standardized.path == page.deletingLastPathComponent().standardized.path {
            return picture.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
                ?? picture.lastPathComponent
        }
        return picture.absoluteString
    }
}

enum OCRPage {
    struct Row {
        var name: String
        var src: String
        var height320: Int
        var size: String
        var label: String?
        var result: SSTVCallsignReader.Result
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func html(rows: [Row], folder: String, own: String?) -> String {
        let found = rows.filter { !$0.result.suggestions.isEmpty }.count
        let ms = rows.isEmpty ? 0 : rows.map(\.result.seconds).reduce(0, +) / Double(rows.count) * 1000
        var s = """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>SSTV callsigns (1KO125 OCR)</title>
        <style>
        :root { color-scheme: light dark; --bg:#f4f4f2; --card:#fff; --ink:#1d1d1f; --mute:#6e6e73; --line:#d9d9d6;
                --acc:#b4530a; --chip:#ececea; }
        @media (prefers-color-scheme: dark) { :root { --bg:#141414; --card:#1e1e1f; --ink:#ececec; --mute:#9a9a9f;
                --line:#333; --acc:#f0913a; --chip:#2c2c2e; } }
        * { box-sizing: border-box; }
        body { margin: 0; background: var(--bg); color: var(--ink); font: 14px/1.4 -apple-system, system-ui, sans-serif; }
        header { position: sticky; top: 0; z-index: 2; background: var(--bg); border-bottom: 1px solid var(--line);
                 padding: 14px 24px; }
        h1 { font-size: 18px; margin: 0 0 6px; }
        .sum { color: var(--mute); display: flex; flex-wrap: wrap; gap: 6px 22px; }
        .sum b { color: var(--ink); font-variant-numeric: tabular-nums; }
        main { padding: 18px 24px 60px; display: grid; gap: 18px; grid-template-columns: repeat(auto-fill, minmax(420px, 1fr)); }
        .pic { background: var(--card); border: 1px solid var(--line); border-radius: 10px; padding: 14px 16px; }
        .pic h2 { font-size: 13px; font-weight: 600; margin: 0 0 4px; font-family: ui-monospace, monospace; word-break: break-all; }
        .meta { color: var(--mute); font-size: 12px; margin-bottom: 8px; }
        .label { font-size: 12px; margin-bottom: 8px; }
        .img { position: relative; width: 100%; }
        .img img { display: block; width: 100%; image-rendering: pixelated; border-radius: 4px; }
        .img svg { position: absolute; inset: 0; width: 100%; height: 100%; }
        rect { fill: none; stroke: var(--acc); stroke-width: 1.2; vector-effect: non-scaling-stroke; }
        .sugg { margin: 10px 0 6px; display: flex; flex-wrap: wrap; gap: 6px; min-height: 30px; }
        .chip { background: var(--chip); border-radius: 6px; padding: 4px 9px; font: 600 15px ui-monospace, monospace; }
        .chip.first { background: var(--acc); color: #fff; }
        .none { color: var(--mute); font-style: italic; }
        details { margin-top: 6px; } summary { cursor: pointer; color: var(--mute); font-size: 12px; }
        table { border-collapse: collapse; margin-top: 6px; font-size: 12px; width: 100%; }
        td { padding: 2px 8px 2px 0; vertical-align: top; }
        td.n { color: var(--mute); text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
        .t { font-family: ui-monospace, monospace; }
        .mute { color: var(--mute); }
        label.f { margin-left: auto; cursor: pointer; }
        body.only .nocall { display: none; }
        </style></head><body>
        <header><h1>SSTV callsigns · 1KO125 OCR</h1>
        <div class="sum">
        <span>\(esc(folder))</span>
        <span>Pictures <b>\(rows.count)</b></span>
        <span>With callsigns <b>\(found)</b></span>
        <span>Time <b>\(String(format: "%.0f ms", ms))</b> a picture</span>
        <span>Own call <b>\(esc(own ?? "-"))</b></span>
        <label class="f"><input type="checkbox" onchange="document.body.classList.toggle('only', this.checked)"> only pictures with callsigns</label>
        </div></header><main>

        """
        for r in rows {
            let res = r.result
            s += "<section class=\"pic\(res.suggestions.isEmpty ? " nocall" : "")\"><h2>\(esc(r.name))</h2>"
            s += "<div class=\"meta\">\(esc(r.size)) · \(String(format: "%.0f ms", res.seconds * 1000))</div>"
            if let l = r.label { s += "<div class=\"label\">Labels: <b class=\"t\">\(esc(l))</b></div>" }
            s += "<div class=\"img\"><img src=\"\(esc(r.src))\" alt=\"\">"
            s += "<svg viewBox=\"0 0 320 \(max(r.height320, 1))\" preserveAspectRatio=\"none\">"
            for l in res.lines {
                s += "<rect x=\"\(l.box.x0)\" y=\"\(l.box.y0)\" width=\"\(max(l.box.x1 - l.box.x0, 1))\" height=\"\(max(l.box.y1 - l.box.y0, 1))\"/>"
            }
            s += "</svg></div><div class=\"sugg\">"
            if res.suggestions.isEmpty { s += "<span class=\"none\">no callsign</span>" }
            for (i, c) in res.suggestions.enumerated() { s += "<span class=\"chip\(i == 0 ? " first" : "")\">\(esc(c))</span>" }
            s += "</div>"
            if !res.callsigns.isEmpty {
                s += "<details open><summary>Every callsign found (\(res.callsigns.count))</summary><table>"
                for c in res.callsigns {
                    let role = c.role == .sender ? "sender" : c.role == .addressee ? "addressee" : ""
                    s += "<tr><td class=\"t\">\(esc(c.call))\(c.isVariant ? " <span class=\"mute\">(variant)</span>" : "")</td>"
                    s += "<td class=\"n\">\(Int((c.confidence * 100).rounded())) %</td><td class=\"mute\">\(role)</td></tr>"
                }
                s += "</table></details>"
            }
            s += "<details><summary>Lines read (\(res.lines.count))</summary><table>"
            for l in res.lines { s += "<tr><td class=\"t\">\(esc(l.text))</td></tr>" }
            s += "</table></details></section>\n"
        }
        s += "</main></body></html>\n"
        return s
    }
}
#endif
