import AppKit
import CoreImage

/// 桌面模式下组件背后只有壁纸：取壁纸上被组件挡住的那一块，轻轻模糊、压暗一点，当背景。
/// 这样和系统桌面小组件一个样子（系统玻璃的模糊太重，看起来是一块糊掉的颜色）。
/// 读不到壁纸（比如动态壁纸）时返回 false，外面退回系统玻璃。
final class WallpaperBackdrop: NSView {
    /// 模糊半径（点）
    /// 默认 9；可以用 `defaults write local.six.WordNote wallpaperBlur <数字>` 调
    var blurPoints: CGFloat { (UserDefaults.standard.object(forKey: "wallpaperBlur") as? Double).map { CGFloat($0) } ?? 9 }
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private var cachedKey: String?
    private var cachedImage: CIImage?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        WidgetShape.round(layer)
        layer?.masksToBounds = true
        layer?.contentsGravity = .resize
        // 细亮边，和系统小组件一样
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(white: 1, alpha: 0.13).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    /// 浅色背景时细边亮一点
    func setLight(_ light: Bool) {
        layer?.borderColor = NSColor(white: 1, alpha: light ? 0.35 : 0.13).cgColor
    }

    /// 设置里选的壁纸副本（存在 WordNote 自己的文件夹里）
    static var savedCopy: URL? {
        let dir = WordStore.folder
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.hasPrefix("wallpaper.") }
    }

    /// 选一张图当壁纸副本
    static func saveCopy(from src: URL) throws {
        if let old = savedCopy { try? FileManager.default.removeItem(at: old) }
        let dst = WordStore.folder.appendingPathComponent("wallpaper." + (src.pathExtension.isEmpty ? "jpg" : src.pathExtension.lowercased()))
        try FileManager.default.copyItem(at: src, to: dst)
    }

    /// 系统壁纸现在读不读得到
    static func systemWallpaperReadable(_ screen: NSScreen? = NSScreen.main) -> Bool {
        guard let s = screen, let u = NSWorkspace.shared.desktopImageURL(for: s) else { return false }
        return FileManager.default.isReadableFile(atPath: u.path)
    }

    /// 按窗口现在在屏幕上的位置重画；成功返回 true
    @discardableResult
    func refresh() -> Bool {
        guard let win = window, let screen = win.screen ?? NSScreen.main else { return false }
        // 系统壁纸文件还在就用它；被删了（系统只留了自己的私有缓存）就用你在设置里选的那张
        var url = NSWorkspace.shared.desktopImageURL(for: screen)
        if url == nil || !FileManager.default.isReadableFile(atPath: url!.path) {
            url = Self.savedCopy
        }
        guard let url else { return false }
        // 同一个文件名换了图（重新选壁纸）也要重新读：按“路径 + 修改时间”判断
        let mtime = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)#\(mtime)"
        if key != cachedKey {
            cachedKey = key
            cachedImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true])
        }
        guard let img = cachedImage, img.extent.width > 0 else { return false }

        // 壁纸怎么铺在屏幕上：默认“填充屏幕”（等比放大、裁掉多出来的）
        let sf = screen.frame
        let ext = img.extent
        let opts = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let clip = (opts[.allowClipping] as? Bool) ?? true
        let scaleX = sf.width / ext.width, scaleY = sf.height / ext.height
        let s = clip ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let shownW = ext.width * s, shownH = ext.height * s
        let shownOrigin = CGPoint(x: sf.minX + (sf.width - shownW) / 2, y: sf.minY + (sf.height - shownH) / 2)

        // 组件在屏幕上的位置 → 壁纸图片里的像素位置（两边都是左下角为原点）
        let wf = win.frame
        let crop = CGRect(x: ext.minX + (wf.minX - shownOrigin.x) / s,
                          y: ext.minY + (wf.minY - shownOrigin.y) / s,
                          width: wf.width / s, height: wf.height / s)
        let radiusPx = blurPoints / s
        let base = img.clampedToExtent()
        let blurred = (radiusPx > 0.01 ? base.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: radiusPx]) : base)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.15])
            .cropped(to: crop)
        // 输出按屏幕实际像素算，清楚一点
        let outScale = (screen.backingScaleFactor * s)
        let out = blurred.transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
            .concatenating(CGAffineTransform(scaleX: outScale, y: outScale)))
        guard let cg = Self.context.createCGImage(out, from: CGRect(x: 0, y: 0, width: wf.width * screen.backingScaleFactor,
                                                                     height: wf.height * screen.backingScaleFactor)) else { return false }
        layer?.contents = cg
        brightest = Self.brightestLuma(cg)
        return true
    }

    /// 组件背后那块壁纸（模糊后）最亮处的亮度，0–1（sRGB 编码值）。读不到壁纸时为 nil
    private(set) var brightest: CGFloat?

    /// 缩成 6×3 格，取最亮的一格：字横跨整块，按最亮的地方保证看得清
    private static func brightestLuma(_ cg: CGImage) -> CGFloat? {
        let w = 6, h = 3
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var best: CGFloat = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let l = (0.2126 * CGFloat(px[i]) + 0.7152 * CGFloat(px[i + 1]) + 0.0722 * CGFloat(px[i + 2])) / 255
            best = max(best, l)
        }
        return best
    }
}
