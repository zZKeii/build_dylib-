import Foundation
import UIKit
import LottieCoreStatic

private final class L4AnimationCache {
    static let shared = L4AnimationCache()

    private let lock = NSLock()
    private var entries: [String: LottieAnimation] = [:]
    private var order: [String] = []
    private let maxEntries = 24

    func animation(forKey key: String) -> LottieAnimation? {
        lock.lock()
        defer { lock.unlock() }
        guard let anim = entries[key] else { return nil }
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
            order.append(key)
        }
        return anim
    }

    func setAnimation(_ anim: LottieAnimation, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries[key] = anim
        if let idx = order.firstIndex(of: key) {
            order.remove(at: idx)
        }
        order.append(key)
        while order.count > maxEntries {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll()
        order.removeAll()
    }
}

private final class L4ContainerView: UIView {
    var animView: LottieAnimationView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        animView?.frame = bounds
    }

    func mountAnimation(_ animation: LottieAnimation) {
        animView?.stop()
        animView?.removeFromSuperview()

        let config = LottieConfiguration(renderingEngine: .automatic)
        let lv = LottieAnimationView(animation: animation, configuration: config)
        lv.frame = bounds
        lv.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        lv.contentMode = .scaleAspectFit
        lv.loopMode = .loop
        lv.backgroundBehavior = .pauseAndRestore
        lv.isUserInteractionEnabled = false
        addSubview(lv)
        animView = lv
    }
}

@_cdecl("L4Bridge_CreateView")
public func L4Bridge_CreateView(_ width: Double, _ height: Double) -> UnsafeMutableRawPointer {
    let w = max(1.0, width)
    let h = max(1.0, height)
    let view = L4ContainerView(frame: CGRect(x: 0.0, y: 0.0, width: w, height: h))
    return Unmanaged.passRetained(view).toOpaque()
}

@_cdecl("L4Bridge_LoadJSON")
public func L4Bridge_LoadJSON(
    _ viewPtr: UnsafeMutableRawPointer,
    _ keyCStr: UnsafePointer<CChar>?,
    _ bytes: UnsafeRawPointer,
    _ length: Int
) -> Int32 {
    guard length > 0 else { return 0 }
    let container = Unmanaged<L4ContainerView>.fromOpaque(viewPtr).takeUnretainedValue()

    let cacheKey: String?
    if let k = keyCStr {
        let s = String(cString: k)
        cacheKey = s.isEmpty ? nil : s
    } else {
        cacheKey = nil
    }

    if let key = cacheKey, let cached = L4AnimationCache.shared.animation(forKey: key) {
        container.mountAnimation(cached)
        return 1
    }

    let data = Data(bytes: bytes, count: length)
    guard let animation = try? JSONDecoder().decode(LottieAnimation.self, from: data) else {
        return 0
    }
    if let key = cacheKey {
        L4AnimationCache.shared.setAnimation(animation, forKey: key)
    }
    container.mountAnimation(animation)
    return 1
}

@_cdecl("L4Bridge_Play")
public func L4Bridge_Play(_ viewPtr: UnsafeMutableRawPointer, _ restart: Int32) {
    let container = Unmanaged<L4ContainerView>.fromOpaque(viewPtr).takeUnretainedValue()
    guard let lv = container.animView else { return }
    if restart != 0 {
        lv.currentProgress = 0.0
    }
    lv.play()
}

@_cdecl("L4Bridge_Pause")
public func L4Bridge_Pause(_ viewPtr: UnsafeMutableRawPointer) {
    let container = Unmanaged<L4ContainerView>.fromOpaque(viewPtr).takeUnretainedValue()
    container.animView?.pause()
}

@_cdecl("L4Bridge_Stop")
public func L4Bridge_Stop(_ viewPtr: UnsafeMutableRawPointer) {
    let container = Unmanaged<L4ContainerView>.fromOpaque(viewPtr).takeUnretainedValue()
    container.animView?.stop()
}

@_cdecl("L4Bridge_IsPlaying")
public func L4Bridge_IsPlaying(_ viewPtr: UnsafeMutableRawPointer) -> Int32 {
    let container = Unmanaged<L4ContainerView>.fromOpaque(viewPtr).takeUnretainedValue()
    return (container.animView?.isAnimationPlaying ?? false) ? 1 : 0
}

@_cdecl("L4Bridge_ClearCache")
public func L4Bridge_ClearCache() {
    L4AnimationCache.shared.clear()
}
