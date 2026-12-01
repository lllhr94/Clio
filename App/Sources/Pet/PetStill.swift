import Darwin
import ImageIO
import Observation
import SwiftUI
import UIKit

/// The pet held still: one state's first visible frame, for portraits, empty pages and illustrations.
/// It is always the pet picked in 宠物设置 (小克 unless you picked another), whether or not it stands on the composer.
@MainActor
struct PetStill: View {
    var size: CGFloat
    /// The pet's state to show: idle, thinking, working, notification, attention, error, sleeping …
    var state = "idle"
    /// The ground behind a portrait.
    var wash: Color?
    /// A portrait: the pet a little smaller, on a round ground.
    var avatar = false
    var explicitPack: PetPack? = nil
    /// Optional character monogram shown while a cold large pet sheet decodes so top-bar avatar frames never appear empty.
    var fallbackCharacter: String? = nil

    private struct RetainedFrame {
        let packID: String
        let contentGen: UInt64
        let image: CGImage
        let ratio: CGFloat
        let pixelArt: Bool
    }

    @Environment(\.displayScale) private var displayScale
    @State private var retainedFrame: RetainedFrame?

    var body: some View { drawn }

    private var pack: PetPack? { explicitPack ?? PetLibrary.shared.pack }

    private var drawn: some View {
        let _ = PetSheets.revision
        let inner = avatar ? size * 0.78 : size
        return content(inner)
            .frame(width: inner, height: inner)
            .frame(width: size, height: size)
            .background {
                if avatar { Circle().fill(wash ?? Ink.accentWash) }
            }
            .accessibilityHidden(true)
    }

    /// Selects the first visible decoded cell from the animation (skipping fully transparent lead frames in custom packs).
    private func resolveLiveCell(
        pack: PetPack,
        animation: PetPack.Anim,
        targetPixels: Int?
    ) -> (image: CGImage, frameIndex: Int)? {
        var seen: Set<Int> = []
        var checked = 0
        for frame in animation.frames {
            guard !seen.contains(frame.i) else { continue }
            seen.insert(frame.i)
            checked += 1
            if let candidate = PetSheets.cell(
                pack,
                animation,
                frame.i,
                maxPixelSize: targetPixels,
                forPlayback: false,
                deferLargeSheet: true
            ) {
                if PetSheets.hasVisiblePixels(candidate) {
                    return (candidate, frame.i)
                }
            } else {
                // Sheet is currently decoding in background; do not fan out multiple background decodes.
                return nil
            }
            if checked >= 6 { break }
        }
        return nil
    }

    @ViewBuilder
    private func content(_ inner: CGFloat) -> some View {
        if let pack,
           let name = pack.anim(for: state) ?? pack.anim(for: "idle"),
           let animation = pack.animations[name],
           let first = animation.frames.first {
            let contentGen = PetSheets.contentGeneration(for: pack.id)
            let targetPixels: Int? = avatar ? max(64, Int((inner * max(1, displayScale)).rounded(.up))) : nil
            let liveMatch = resolveLiveCell(pack: pack, animation: animation, targetPixels: targetPixels)
            let liveRatio = animation.box.h > 0 ? CGFloat(animation.box.w / animation.box.h) : 1
            let liveFrame = liveMatch.map {
                RetainedFrame(
                    packID: pack.id,
                    contentGen: contentGen,
                    image: $0.image,
                    ratio: liveRatio,
                    pixelArt: pack.pixelArt
                )
            }
            let fallbackFrame: RetainedFrame? = {
                if let retainedFrame, retainedFrame.packID == pack.id, retainedFrame.contentGen == contentGen {
                    return retainedFrame
                }
                if let cached = PetSheets.fallbackStill(for: pack.id) {
                    return RetainedFrame(
                        packID: pack.id,
                        contentGen: contentGen,
                        image: cached.image,
                        ratio: cached.ratio,
                        pixelArt: pack.pixelArt
                    )
                }
                return nil
            }()
            let shown = liveFrame ?? fallbackFrame
            Group {
                if let shown {
                    Image(decorative: shown.image, scale: 1)
                        .resizable()
                        .interpolation(shown.pixelArt ? .none : .high)
                        .aspectRatio(
                            shown.ratio.isFinite && shown.ratio > 0 ? shown.ratio : nil,
                            contentMode: .fit
                        )
                } else if PetSheets.isDecodingLargeSheet(pack, animation) {
                    if avatar, let fallbackCharacter, !fallbackCharacter.isEmpty {
                        Text(fallbackCharacter)
                            .font(Ink.mark(size * 0.48, bold: true))
                            .foregroundStyle(Ink.inkSoft)
                    } else {
                        Color.clear
                    }
                } else {
                    Image(systemName: "person.crop.circle")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(Ink.inkFaint)
                        .padding(inner * 0.12)
                }
            }
            .task(id: "\(pack.id)|g\(contentGen)|\(name)|\(liveMatch?.frameIndex ?? first.i)|\(liveMatch != nil ? 1 : 0)|\(PetSheets.revision)") {
                if let liveFrame {
                    retainedFrame = liveFrame
                } else if let retainedFrame, retainedFrame.packID != pack.id || retainedFrame.contentGen != contentGen {
                    self.retainedFrame = nil
                }
            }
        } else {
            // Only if no pack can be read at all.
            Image(systemName: "person.crop.circle")
                .resizable()
                .scaledToFit()
                .foregroundStyle(Ink.inkFaint)
                .padding(inner * 0.12)
        }
    }
}


/// Companions' photos, kept on this phone only (never in the repository, never sent anywhere): a square JPEG each.
@MainActor @Observable
fileprivate final class AvatarsSignal {
    var revision: UInt64 = 0
}

enum Avatars {
    private struct PinnedAvatar {
        let image: UIImage
        var lastUsed: UInt64
    }

    @MainActor private static let signal = AvatarsSignal()
    @MainActor static var revision: UInt64 { signal.revision }

    private static let maxPinnedAvatars = 16
    private static let maxMemoryPressurePinnedAvatars = 4

    private static let cache = NSCache<NSString, UIImage>()
    private static let folder: URL = Disk.root.appendingPathComponent("avatars", isDirectory: true)
    private static let lock = NSLock()
    /// Bounded strong LRU retention so iOS backgrounding or mild NSCache purging never blanks out
    /// visible companion avatars in the top bar. All mutations to `pinned`, `cache`, `missingIDs`,
    /// `transientFailureIDs`, `inFlightIDs`, `generations`, and `activePinnedLimit` hold `lock`.
    nonisolated(unsafe) private static var pinned: [String: PinnedAvatar] = [:]
    nonisolated(unsafe) private static var activePinnedLimit: Int = maxPinnedAvatars
    nonisolated(unsafe) private static var accessTick: UInt64 = 0
    nonisolated(unsafe) private static var missingIDs: Set<String> = []
    nonisolated(unsafe) private static var transientFailureIDs: Set<String> = []
    nonisolated(unsafe) private static var inFlightIDs: Set<String> = []
    nonisolated(unsafe) private static var generations: [String: UInt64] = [:]

    private static let observersInstalled: Bool = {
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { _ in
            Avatars.trimForMemoryPressure()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            Avatars.handleForegroundOrDataAvailable()
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil,
            queue: .main
        ) { _ in
            Avatars.handleForegroundOrDataAvailable()
        }
        return true
    }()

    static func url(_ id: String) -> URL {
        folder.appendingPathComponent("\(id).jpg")
    }

    private static func ensureFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func storePinnedLocked(_ image: UIImage, for id: String) {
        accessTick &+= 1
        pinned[id] = PinnedAvatar(image: image, lastUsed: accessTick)
        trimPinnedLocked(limit: activePinnedLimit)
    }

    private static func trimPinnedLocked(limit: Int) {
        let safeLimit = max(0, limit)
        while pinned.count > safeLimit {
            guard let oldest = pinned.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key else { break }
            pinned.removeValue(forKey: oldest)
        }
    }

    static func photoGeneration(for id: String) -> UInt64 {
        lock.withLock { generations[id, default: 0] }
    }

    static func hasTransientFailure(_ id: String) -> Bool {
        lock.withLock { transientFailureIDs.contains(id) }
    }

    static func handleForegroundOrDataAvailable() {
        let shouldRetry: Bool = lock.withLock {
            activePinnedLimit = maxPinnedAvatars
            guard !transientFailureIDs.isEmpty else { return false }
            transientFailureIDs.removeAll()
            return true
        }
        if shouldRetry {
            bumpRevision()
        }
    }

    static func trimForMemoryPressure(limit: Int = maxMemoryPressurePinnedAvatars) {
        let safeLimit = max(0, min(maxPinnedAvatars, limit))
        let evictedAny: Bool = lock.withLock {
            activePinnedLimit = safeLimit
            let before = pinned.count
            trimPinnedLocked(limit: safeLimit)
            cache.removeAllObjects()
            return pinned.count < before
        }
        if evictedAny {
            bumpRevision()
        }
    }

    /// Test hook simulating iOS purging `NSCache` on backgrounding without touching strong LRU retention.
    static func evictSecondaryCacheForTesting() {
        lock.withLock {
            cache.removeAllObjects()
        }
    }

    /// Test hook verifying error classification without creating unreadable directories.
    nonisolated static func isFileNotFoundError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileReadNoSuchFileError {
            return true
        }
        if ns.domain == NSPOSIXErrorDomain && Int32(ns.code) == ENOENT {
            return true
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isFileNotFoundError(underlying)
        }
        return false
    }

    static func cachedImage(_ id: String) -> UIImage? {
        _ = observersInstalled
        return lock.withLock {
            guard !missingIDs.contains(id) else { return nil }
            if var entry = pinned[id] {
                accessTick &+= 1
                entry.lastUsed = accessTick
                pinned[id] = entry
                return entry.image
            }
            if let hit = cache.object(forKey: id as NSString) {
                storePinnedLocked(hit, for: id)
                return hit
            }
            return nil
        }
    }

    static func isKnownMissing(_ id: String) -> Bool {
        lock.withLock { missingIDs.contains(id) }
    }

    /// Decodes an avatar image into a materialized, EXIF-normalized, non-purgeable `CGImage`-backed `UIImage`
    /// so iOS GPU surface reclamation never renders a blank avatar frame.
    nonisolated private static func decodeAvatarImage(from data: Data, maxPixelSize: Int = 512) -> UIImage? {
        let limit = max(64, maxPixelSize)
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: limit,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                return UIImage(cgImage: cgImage)
            }
        }
        guard let raw = UIImage(data: data) else { return nil }
        let width = max(1, min(CGFloat(limit), raw.size.width))
        let height = max(1, min(CGFloat(limit), raw.size.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            raw.draw(in: CGRect(origin: .zero, size: CGSize(width: width, height: height)))
        }
    }

    static func image(_ id: String) -> UIImage? {
        if let hit = cachedImage(id) { return hit }
        let expectedGen: UInt64? = lock.withLock {
            if missingIDs.contains(id) { return nil }
            return generations[id, default: 0]
        }
        guard let expectedGen else { return nil }
        let fileURL = url(id)
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            lock.withLock {
                guard generations[id, default: 0] == expectedGen else { return }
                if isFileNotFoundError(error) {
                    missingIDs.insert(id)
                    transientFailureIDs.remove(id)
                } else {
                    transientFailureIDs.insert(id)
                }
            }
            return nil
        }
        guard let decoded = decodeAvatarImage(from: data) else {
            return nil
        }
        return lock.withLock {
            guard generations[id, default: 0] == expectedGen else {
                // Generation changed while decoding (save/forget raced); never return or cache stale bytes.
                return missingIDs.contains(id) ? nil : pinned[id]?.image
            }
            missingIDs.remove(id)
            transientFailureIDs.remove(id)
            storePinnedLocked(decoded, for: id)
            cache.setObject(decoded, forKey: id as NSString)
            return decoded
        }
    }

    static func loadAsync(_ id: String) async {
        if cachedImage(id) != nil { return }
        let expectedGen: UInt64? = lock.withLock {
            if missingIDs.contains(id) || inFlightIDs.contains(id) { return nil }
            inFlightIDs.insert(id)
            return generations[id, default: 0]
        }
        guard let expectedGen else { return }
        let fileURL = url(id)
        let outcome: (image: UIImage?, missing: Bool, transientFailure: Bool) = await Task.detached(priority: .userInitiated) {
            do {
                let data = try Data(contentsOf: fileURL)
                let decoded = decodeAvatarImage(from: data)
                return (decoded, false, decoded == nil)
            } catch {
                if isFileNotFoundError(error) {
                    return (nil, true, false)
                }
                return (nil, false, true)
            }
        }.value
        let committed: Bool = lock.withLock {
            inFlightIDs.remove(id)
            guard generations[id, default: 0] == expectedGen else { return false }
            if let image = outcome.image {
                missingIDs.remove(id)
                transientFailureIDs.remove(id)
                storePinnedLocked(image, for: id)
                cache.setObject(image, forKey: id as NSString)
                return true
            }
            if outcome.missing {
                missingIDs.insert(id)
                transientFailureIDs.remove(id)
                return true
            }
            if outcome.transientFailure {
                transientFailureIDs.insert(id)
            }
            return false
        }
        if committed {
            await MainActor.run { signal.revision &+= 1 }
        }
    }

    /// Cut to a square from the middle, 512 points across, and kept.
    /// Returns `true` only when the JPEG actually succeeded in persisting to disk.
    @discardableResult
    static func save(_ picture: UIImage, for id: String) -> Bool {
        _ = observersInstalled
        let side = min(picture.size.width, picture.size.height)
        guard side > 0 else { return false }
        let target = CGSize(width: 512, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let square = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            let scale = 512 / side
            let drawn = CGSize(width: picture.size.width * scale, height: picture.size.height * scale)
            picture.draw(in: CGRect(x: (512 - drawn.width) / 2, y: (512 - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        guard let jpegData = square.jpegData(compressionQuality: 0.85) else { return false }
        do {
            try ensureFolder()
            try jpegData.write(to: url(id), options: .atomic)
        } catch {
            return false
        }
        let materialized = decodeAvatarImage(from: jpegData) ?? square
        lock.withLock {
            activePinnedLimit = maxPinnedAvatars
            generations[id, default: 0] &+= 1
            missingIDs.remove(id)
            transientFailureIDs.remove(id)
            storePinnedLocked(materialized, for: id)
            cache.setObject(materialized, forKey: id as NSString)
        }
        bumpRevision()
        return true
    }

    static func forget(_ id: String) {
        try? FileManager.default.removeItem(at: url(id))
        lock.withLock {
            generations[id, default: 0] &+= 1
            pinned.removeValue(forKey: id)
            cache.removeObject(forKey: id as NSString)
            transientFailureIDs.remove(id)
            missingIDs.insert(id)
        }
        bumpRevision()
    }

    private static func bumpRevision() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { signal.revision &+= 1 }
        } else {
            Task { @MainActor in signal.revision &+= 1 }
        }
    }
}
