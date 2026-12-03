// Offline eraser benchmark (macOS): runs the app's TextEraser + TextInpainter on pages dumped by
// `-ManakoBench` (Documents/bench/<lang>-p<n>.png + .json) and writes <stem>-erased.png + <stem>-out.json.
//   swiftc -O Tools/EraserBench/main.swift Sources/Translation/TextEraser.swift Sources/Translation/TextInpainter.swift -o /tmp/eraserbench
//   /tmp/eraserbench <bench dir> <out dir> <MangaInpainter.mlmodelc>
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count >= 4 else { print("usage: eraserbench <bench dir> <out dir> <model.mlmodelc>"); exit(2) }
let inDir = URL(fileURLWithPath: args[1]), outDir = URL(fileURLWithPath: args[2])
TextInpainter.modelURLOverride = URL(fileURLWithPath: args[3])
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func load(_ u: URL) -> CGImage? {
    guard let s = CGImageSourceCreateWithURL(u as CFURL, nil), let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
    // Same pixel format the app analyses (8-bit RGB, no alpha).
    guard let c = CGContext(data: nil, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    c.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
    return c.makeImage()
}

let files = (try FileManager.default.contentsOfDirectory(at: inDir, includingPropertiesForKeys: nil))
    .filter { $0.pathExtension == "json" && $0.lastPathComponent.contains("-p") }.sorted { $0.path < $1.path }
var totals = [0, 0, 0, 0], inpaintMs: [Double] = []
for jf in files {
    let stem = jf.deletingPathExtension().lastPathComponent
    guard let img = load(inDir.appendingPathComponent(stem + ".png")),
          let boxes = try JSONSerialization.jsonObject(with: Data(contentsOf: jf)) as? [[String: Any]] else { continue }
    guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
    let H = CGFloat(img.height)
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
    func paint(_ p: CGImage, _ r: CGRect) { ctx.draw(p, in: CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height)) }
    var report: [[String: Any]] = [], jobs: [TextInpainter.Job] = [], rects: [Int: CGRect] = [:]
    for b in boxes where (b["skipped"] as? Bool) != true {
        func d(_ k: String) -> CGFloat { CGFloat((b[k] as? Double) ?? 0) }
        let id = (b["id"] as? Int) ?? 0, box = CGRect(x: d("x"), y: d("y"), width: d("w"), height: d("h"))
        rects[id] = box
        let plate = (b["kind"] as? Int) == 1 ? CGRect(x: d("px"), y: d("py"), width: d("pw"), height: d("ph")) : nil
        let r = TextEraser.erase(img, box: box, plate: plate)
        if let p = r.patch {
            paint(p, r.rect); totals[r.tier.rawValue - 1] += 1
            report.append(["id": id, "tier": r.tier.rawValue, "residual": r.residualInk, "mask": r.maskFraction])
        } else { jobs.append(.init(id: id, box: box)) }
    }
    let t = Date()
    let done = TextInpainter.shared.inpaint(img, jobs: jobs)
    if !jobs.isEmpty { inpaintMs.append(Date().timeIntervalSince(t) * 1000) }
    for j in jobs {
        if let o = done[j.id] {
            paint(o.patch, o.rect); totals[3] += 1
            report.append(["id": j.id, "tier": 4, "onArt": o.busy, "bg": o.background])
        } else { totals[2] += 1; report.append(["id": j.id, "tier": 3]) }
    }
    if let out = ctx.makeImage(), let dst = CGImageDestinationCreateWithURL(outDir.appendingPathComponent(stem + "-erased.png") as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(dst, out, nil); CGImageDestinationFinalize(dst)
    }
    try JSONSerialization.data(withJSONObject: report).write(to: outDir.appendingPathComponent(stem + "-out.json"))
}
print("flat=\(totals[0]) smooth=\(totals[1]) plate=\(totals[2]) inpainted=\(totals[3]) inpaint ms/page=\(inpaintMs.map { Int($0) })")
