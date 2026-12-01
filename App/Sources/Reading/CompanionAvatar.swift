import SwiftUI
import UIKit

@MainActor
struct CompanionAvatar: View {
    var size: CGFloat
    var state = "idle"
    var wash: Color?
    var bot: BotInfo?
    var photo: UIImage?
    var face: String?? = nil
    var name: String? = nil
    var seal: String? = nil

    private struct RetainedPhoto {
        let id: String
        let generation: UInt64
        let image: UIImage
    }

    @Environment(\.colorScheme) private var colorScheme
    @State private var retainedPhoto: RetainedPhoto?

    private var choice: String? { face ?? bot?.avatar }
    private var color: Color { wash ?? bot.map { Ink.wash(for: $0) } ?? Ink.accentWash }
    private var photoID: String? { choice == "photo" && photo == nil ? bot?.id : nil }

    var body: some View {
        let revision = Avatars.revision
        let isDark = colorScheme == .dark
        let rimGradient = LinearGradient(
            colors: [
                Ink.Artwork.white.opacity(isDark ? 0.18 : 0.72),
                Ink.rule.opacity(isDark ? 0.48 : 0.36),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        let photoGen = photoID.map(Avatars.photoGeneration(for:)) ?? 0
        let livePicture = photo ?? photoID.flatMap(Avatars.cachedImage)
        let knownMissing = photoID.map(Avatars.isKnownMissing) ?? false
        let hasValidRetained = photoID != nil
            && !knownMissing
            && retainedPhoto?.id == photoID
            && retainedPhoto?.generation == photoGen
        let shownPicture: UIImage? = {
            if let livePicture { return livePicture }
            if hasValidRetained { return retainedPhoto?.image }
            return nil
        }()
        let fallbackChar = Self.character(name: name ?? bot?.name, seal: seal ?? bot?.seal)
        Group {
            if let picture = shownPicture {
                Image(uiImage: picture)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay {
                        Circle()
                            .strokeBorder(rimGradient, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            } else if let pack = Self.legacyPack(for: choice) {
                PetStill(
                    size: size,
                    state: state,
                    wash: color,
                    avatar: true,
                    explicitPack: pack,
                    fallbackCharacter: fallbackChar
                )
            } else {
                Text(fallbackChar)
                    .font(Ink.mark(size * 0.52, bold: true))
                    .foregroundStyle(Ink.ink)
                    .frame(width: size, height: size)
                    .background {
                        ZStack {
                            Circle().fill(color)
                            Circle().fill(
                                LinearGradient(
                                    colors: [Ink.Artwork.white.opacity(isDark ? 0.08 : 0.36), .clear],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }
                    }
                    .overlay {
                        Circle()
                            .strokeBorder(rimGradient, lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(photoID ?? "")|g\(photoGen)|\(livePicture == nil ? 0 : 1)|\(revision)") {
            guard let targetID = photoID else {
                retainedPhoto = nil
                return
            }
            if let livePicture {
                retainedPhoto = RetainedPhoto(id: targetID, generation: photoGen, image: livePicture)
                return
            }
            if Avatars.isKnownMissing(targetID) {
                retainedPhoto = nil
                return
            }
            // If this view already holds the current generation's photo (e.g. right after a memory-warning
            // trim of global caches), avoid immediately re-reading disk and refilling the trimmed cache.
            if let existing = retainedPhoto,
               existing.id == targetID,
               existing.generation == photoGen,
               !Avatars.hasTransientFailure(targetID) {
                return
            }
            await Avatars.loadAsync(targetID)
            guard !Task.isCancelled, photoID == targetID else { return }
            let latestGen = Avatars.photoGeneration(for: targetID)
            if let reloaded = Avatars.cachedImage(targetID) {
                retainedPhoto = RetainedPhoto(id: targetID, generation: latestGen, image: reloaded)
            } else if Avatars.isKnownMissing(targetID) {
                retainedPhoto = nil
            }
        }
    }

    static func character(name: String?, seal: String?) -> String {
        let character = seal?.trimmingCharacters(in: .whitespacesAndNewlines).first
            ?? name?.trimmingCharacters(in: .whitespacesAndNewlines).first
        return character.map { String($0) } ?? "·"
    }

    static func legacyPack(for face: String?) -> PetPack? {
        guard let face, face.hasPrefix("pet:") else { return nil }
        let id = String(face.dropFirst(4))
        return PetLibrary.shared.packs.first { $0.id == id }
    }

    static func legacyFrame(for face: String?, state: String = "idle") -> (image: UIImage, pixelArt: Bool)? {
        guard let pack = legacyPack(for: face),
              let name = pack.anim(for: state) ?? pack.anim(for: "idle"),
              let animation = pack.animations[name], let first = animation.frames.first,
              let cell = PetSheets.cell(pack, animation, first.i) else { return nil }
        return (UIImage(cgImage: cell), pack.pixelArt)
    }
}
