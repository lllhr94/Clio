import AgentKit
import ImageIO
import SwiftUI
import UIKit

@MainActor
private enum ChatAvatarTapBounce {
    static func play(on view: UIView) {
        Haptics.light()
        guard !UIAccessibility.isReduceMotionEnabled && !Theme.shared.reduceVisualEffects else { return }
        view.layer.removeAllAnimations()
        view.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        UIView.animate(
            withDuration: 0.36,
            delay: 0,
            usingSpringWithDamping: 0.45,
            initialSpringVelocity: 0.85,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            view.transform = .identity
        }
    }
}

/// Pure UIKit rendering of a companion portrait.
@MainActor
final class ChatPetAvatarView: UIView {
    private let bounceView = UIView()
    private let bgLayer = CALayer()
    private let sheenLayer = CAGradientLayer()
    private let rimLayer = CAShapeLayer()
    private let imageView = UIImageView()
    private let fallbackView = UILabel()
    private lazy var tapGesture = UITapGestureRecognizer(target: self, action: #selector(handleAvatarTap))

    var isTapBounceEnabled = false {
        didSet {
            isUserInteractionEnabled = isTapBounceEnabled
            tapGesture.isEnabled = isTapBounceEnabled
        }
    }

    private var isAvatarCircle = true
    private var currentWash: Color?
    private var lastConfiguredSignature = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        isUserInteractionEnabled = false
        bounceView.isUserInteractionEnabled = false
        addSubview(bounceView)

        bounceView.layer.addSublayer(bgLayer)
        sheenLayer.startPoint = CGPoint(x: 0.5, y: 0)
        sheenLayer.endPoint = CGPoint(x: 0.5, y: 1)
        bounceView.layer.addSublayer(sheenLayer)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        bounceView.addSubview(imageView)

        fallbackView.textAlignment = .center
        fallbackView.adjustsFontSizeToFitWidth = true
        fallbackView.isHidden = true
        bounceView.addSubview(fallbackView)

        rimLayer.fillColor = nil
        rimLayer.lineWidth = 0.75
        bounceView.layer.addSublayer(rimLayer)

        tapGesture.isEnabled = false
        addGestureRecognizer(tapGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatPetAvatarView, _) in
            view.lastConfiguredSignature = ""
            view.refreshColors()
        }
    }

    @objc private func handleAvatarTap() {
        ChatAvatarTapBounce.play(on: bounceView)
    }

    func resetBounce() {
        bounceView.layer.removeAllAnimations()
        bounceView.transform = .identity
    }

    func configure(bot: BotInfo?, state: String = "idle", wash: Color? = nil, avatar: Bool = true) {
        let resolvedWash = UIColor(wash ?? bot.map { Ink.wash(for: $0) } ?? Ink.accentWash).resolvedColor(with: traitCollection)
        let washSig = wash != nil ? washColorSignature(resolvedWash) : ""
        let photoPicture: UIImage?
        let photoToken: Int
        if avatar, let bot, bot.avatar == "photo", let picture = Avatars.image(bot.id) {
            photoPicture = picture
            photoToken = ObjectIdentifier(picture).hashValue
        } else {
            photoPicture = nil
            photoToken = 0
        }
        let pack = photoPicture == nil ? CompanionAvatar.legacyPack(for: bot?.avatar) : nil
        let seal = CompanionAvatar.character(name: bot?.name, seal: bot?.seal)
        let theme = Theme.shared
        let signature = "\(bot?.id ?? "")|\(bot?.avatar ?? "")|\(state)|\(avatar ? 1 : 0)|\(seal)|\(pack?.dir.path ?? "")|\(washSig)|\(theme.key)|\(theme.white)|\(theme.oled)|\(traitCollection.userInterfaceStyle.rawValue)|\(photoToken)"
        if signature == lastConfiguredSignature {
            return
        }

        isAvatarCircle = avatar
        currentWash = wash ?? bot.map { Ink.wash(for: $0) }

        if let picture = photoPicture {
            lastConfiguredSignature = signature
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bgLayer.isHidden = true
            sheenLayer.isHidden = true
            rimLayer.isHidden = false
            CATransaction.commit()
            imageView.isHidden = false
            fallbackView.isHidden = true
            imageView.contentMode = .scaleAspectFill
            imageView.image = picture
            imageView.layer.magnificationFilter = .linear
            refreshColors(resolvedWash: resolvedWash)
            setNeedsLayout()
            return
        }

        if let pack,
           let animName = pack.anim(for: state) ?? pack.anim(for: "idle"),
           let anim = pack.animations[animName],
           let first = anim.frames.first,
           let cell = PetSheets.cell(pack, anim, first.i) {
            lastConfiguredSignature = signature
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bgLayer.isHidden = !avatar
            sheenLayer.isHidden = true
            rimLayer.isHidden = !avatar
            CATransaction.commit()
            imageView.isHidden = false
            fallbackView.isHidden = true
            imageView.contentMode = .scaleAspectFit
            imageView.image = UIImage(cgImage: cell)
            imageView.layer.magnificationFilter = pack.pixelArt ? .nearest : .linear
        } else {
            lastConfiguredSignature = pack == nil ? signature : ""
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bgLayer.isHidden = !avatar
            sheenLayer.isHidden = !avatar
            rimLayer.isHidden = !avatar
            CATransaction.commit()
            imageView.image = nil
            imageView.isHidden = true
            fallbackView.text = seal
            fallbackView.isHidden = false
        }
        refreshColors(resolvedWash: resolvedWash)
        setNeedsLayout()
    }

    private func washColorSignature(_ color: UIColor) -> String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return "\(Int((r * 255).rounded())),\(Int((g * 255).rounded())),\(Int((b * 255).rounded())),\(Int((a * 255).rounded()))"
        }
        return "\(color.cgColor.hashValue)"
    }

    private func refreshColors(resolvedWash: UIColor? = nil) {
        let color = (resolvedWash ?? UIColor(currentWash ?? Ink.accentWash).resolvedColor(with: traitCollection)).cgColor
        let isDark = traitCollection.userInterfaceStyle == .dark
        let ruleColor = UIColor(Ink.rule).resolvedColor(with: traitCollection)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.backgroundColor = color
        sheenLayer.colors = [
            UIColor.white.withAlphaComponent(isDark ? 0.08 : 0.36).cgColor,
            UIColor.clear.cgColor,
        ]
        rimLayer.strokeColor = ruleColor.withAlphaComponent(isDark ? 0.48 : 0.45).cgColor
        CATransaction.commit()
        fallbackView.textColor = UIColor(Ink.ink)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bounceView.bounds = bounds
        bounceView.center = CGPoint(x: bounds.midX, y: bounds.midY)

        let side = min(bounds.width, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bgLayer.frame = bounds
        bgLayer.cornerRadius = side * 0.5
        sheenLayer.frame = bounds
        sheenLayer.cornerRadius = side * 0.5
        rimLayer.frame = bounds
        rimLayer.path = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.375, dy: 0.375)).cgPath
        CATransaction.commit()

        if bgLayer.isHidden && isAvatarCircle {
            imageView.frame = bounds
            imageView.layer.cornerRadius = side * 0.5
        } else {
            let inner = isAvatarCircle ? side * 0.78 : side
            let inset = (side - inner) * 0.5
            imageView.frame = CGRect(x: inset, y: inset, width: inner, height: inner)
            imageView.layer.cornerRadius = 0
            fallbackView.font = Ink.uiFace(side * 0.52, bold: true, face: Pref.mark)
            fallbackView.frame = bounds
        }
    }
}

/// Pure UIKit user avatar: renders a photo, legacy pet, or crisp "我" circular badge, with spring micro-bounce on tap.
@MainActor
final class ChatMeAvatarView: UIView {
    private let bounceView = UIView()
    private let button = UIButton(type: .custom)
    private let circleLayer = CAGradientLayer()
    private let charLabel = UILabel()
    private let photoView = UIImageView()
    private var lastRenderedSignature = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        bounceView.isUserInteractionEnabled = false
        addSubview(bounceView)

        circleLayer.startPoint = CGPoint(x: 0.5, y: 0)
        circleLayer.endPoint = CGPoint(x: 0.5, y: 1)
        bounceView.layer.addSublayer(circleLayer)

        charLabel.text = "我"
        charLabel.textAlignment = .center
        charLabel.isUserInteractionEnabled = false
        bounceView.addSubview(charLabel)

        photoView.contentMode = .scaleAspectFill
        photoView.clipsToBounds = true
        photoView.isUserInteractionEnabled = false
        bounceView.addSubview(photoView)

        button.accessibilityLabel = "我的头像"
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            ChatAvatarTapBounce.play(on: self.bounceView)
        }, for: .touchUpInside)
        addSubview(button)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatMeAvatarView, _) in
            view.refreshDisplay()
        }
        refreshDisplay()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { refreshDisplay() }
    }

    func resetBounce() {
        bounceView.layer.removeAllAnimations()
        bounceView.transform = .identity
    }

    func refreshDisplay() {
        let face = UserDefaults.standard.string(forKey: "me.avatar") ?? ""
        let photoPicture: UIImage?
        let photoID: Int
        if face == "photo", let img = Avatars.image("me") {
            photoPicture = img
            photoID = ObjectIdentifier(img).hashValue
        } else {
            photoPicture = nil
            photoID = 0
        }
        let pet = CompanionAvatar.legacyFrame(for: face)
        let petPath = CompanionAvatar.legacyPack(for: face)?.dir.path ?? ""
        let theme = Theme.shared
        let signature = "\(face)|\(petPath)|\(photoID)|\(traitCollection.userInterfaceStyle.rawValue)|\(theme.key)|\(theme.white)|\(theme.oled)"
        guard signature != lastRenderedSignature else { return }
        lastRenderedSignature = signature

        if let photo = photoPicture ?? pet?.image {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            circleLayer.isHidden = true
            CATransaction.commit()
            charLabel.isHidden = true
            photoView.isHidden = false
            photoView.contentMode = pet == nil ? .scaleAspectFill : .scaleAspectFit
            photoView.layer.magnificationFilter = pet?.pixelArt == true ? .nearest : .linear
            photoView.image = photo
        } else {
            charLabel.isHidden = false
            photoView.isHidden = true
            photoView.image = nil
            let accent = UIColor(Ink.accent).resolvedColor(with: traitCollection)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            circleLayer.isHidden = false
            circleLayer.colors = [accent.cgColor, accent.withAlphaComponent(0.84).cgColor]
            CATransaction.commit()
            charLabel.textColor = UIColor(Ink.paper)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        bounceView.bounds = bounds
        bounceView.center = CGPoint(x: bounds.midX, y: bounds.midY)

        let side = min(bounds.width, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        circleLayer.frame = bounds
        circleLayer.cornerRadius = side * 0.5
        CATransaction.commit()
        charLabel.font = UIFont.systemFont(ofSize: side * 0.45, weight: .semibold)
        charLabel.frame = bounds
        photoView.frame = bounds
        photoView.layer.cornerRadius = side * 0.5
        button.frame = bounds
    }
}

/// Pure UIKit thumbnail loader matching `RemotePhoto` with `NSCache` and tap callback.
@MainActor
final class ChatRemotePhotoView: UIView {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    nonisolated private static func decodeThumbnail(from data: Data, maxPixelSize: Int) -> (image: UIImage, cost: Int)? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) {
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOptions as CFDictionary) {
                let raw = UIImage(cgImage: cgImage)
                let prepared = raw.preparingForDisplay() ?? raw
                let cost = max(1, cgImage.bytesPerRow * cgImage.height)
                return (prepared, cost)
            }
        }
        guard let fallback = UIImage(data: data) else { return nil }
        let prepared = fallback.preparingForDisplay() ?? fallback
        let cost: Int
        if let cg = prepared.cgImage {
            cost = max(1, cg.bytesPerRow * cg.height)
        } else {
            cost = max(1, data.count)
        }
        return (prepared, cost)
    }

    var onPrepareTouch: ((String) -> Void)?
    var onCancelTouch: ((String) -> Void)?
    var onTap: ((String) -> Void)?
    var currentImage: UIImage? { imageView.image }

    func frameInWindow() -> CGRect? {
        guard window != nil, bounds.width > 0, bounds.height > 0 else { return nil }
        return convert(bounds, to: nil)
    }

    private let imageView = UIImageView()
    private let placeholderIcon = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let tapButton = UIButton(type: .custom)

    private var currentAttachmentID = ""
    private var loadTask: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        clipsToBounds = true
        layer.cornerCurve = .continuous

        imageView.contentMode = .scaleAspectFill
        addSubview(imageView)

        placeholderIcon.image = UIImage(systemName: "photo")
        placeholderIcon.contentMode = .scaleAspectFit
        placeholderIcon.isHidden = true
        addSubview(placeholderIcon)

        spinner.hidesWhenStopped = true
        addSubview(spinner)

        tapButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.currentAttachmentID.isEmpty else { return }
            self.onPrepareTouch?(self.currentAttachmentID)
        }, for: .touchDown)
        tapButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.currentAttachmentID.isEmpty else { return }
            self.onCancelTouch?(self.currentAttachmentID)
        }, for: [.touchUpOutside, .touchCancel])
        tapButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.currentAttachmentID.isEmpty else { return }
            Haptics.tick(0.5)
            self.onTap?(self.currentAttachmentID)
        }, for: .touchUpInside)
        addSubview(tapButton)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatRemotePhotoView, _) in
            view.refreshColors()
        }
        refreshColors()
    }

    func configure(chat: ChatModel, attachmentID: String) {
        guard currentAttachmentID != attachmentID else { return }
        loadTask?.cancel()
        currentAttachmentID = attachmentID
        layer.cornerRadius = Ink.Radius.small
        refreshColors()

        let scale = max(1, window?.screen.scale ?? (traitCollection.displayScale > 0 ? traitCollection.displayScale : 3))
        let targetMaxPixel = max(1, Int((72 * scale).rounded()))
        let key = "small-\(attachmentID)-\(targetMaxPixel)" as NSString
        if let hit = Self.cache.object(forKey: key) {
            imageView.image = hit
            placeholderIcon.isHidden = true
            spinner.stopAnimating()
            return
        }

        imageView.image = nil
        placeholderIcon.isHidden = true
        spinner.startAnimating()
        loadTask = Task { [weak self] in
            let data = await chat.photo(attachmentID, preview: true)
            guard !Task.isCancelled else { return }
            let decoded: (image: UIImage, cost: Int)? = await Task.detached(priority: .userInitiated) {
                guard let data, !Task.isCancelled else { return nil }
                return Self.decodeThumbnail(from: data, maxPixelSize: targetMaxPixel)
            }.value
            guard !Task.isCancelled, let self, self.currentAttachmentID == attachmentID else { return }
            self.spinner.stopAnimating()
            if let decoded {
                Self.cache.setObject(decoded.image, forKey: key, cost: decoded.cost)
                self.imageView.image = decoded.image
            } else {
                self.placeholderIcon.isHidden = false
            }
        }
    }

    func resetForReuse() {
        loadTask?.cancel()
        loadTask = nil
        currentAttachmentID = ""
        imageView.image = nil
        placeholderIcon.isHidden = true
        spinner.stopAnimating()
        onPrepareTouch = nil
        onCancelTouch = nil
        onTap = nil
    }

    private func refreshColors() {
        backgroundColor = UIColor(Ink.paperRaised).withAlphaComponent(0.7)
        placeholderIcon.tintColor = UIColor(Ink.inkSoft)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = Ink.Radius.small
        imageView.frame = bounds
        tapButton.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        let iconSide: CGFloat = 24
        placeholderIcon.frame = CGRect(
            x: (bounds.width - iconSide) * 0.5,
            y: (bounds.height - iconSide) * 0.5,
            width: iconSide,
            height: iconSide
        )
    }
}

/// Pure UIKit capsule pill for `SourcesRow`, presenting `SourcesSheet` via `hostViewController`.
@MainActor
final class ChatSourcesPillView: UIView {
    weak var hostViewController: UIViewController?
    var onOpenURL: ((URL) -> Void)?

    private let button = UIButton(type: .custom)
    private let label = UILabel()
    private let chevron = UIImageView()
    private var badgeContainers: [UIView] = []
    private var badgeImages: [UIImageView] = []
    private var badgeLetters: [UILabel] = []

    private var urls: [URL] = []
    private var titles: [URL: String] = [:]
    private var iconTasks: [Task<Void, Never>] = []
    private var detentObserver: SourcesDetentObserver?

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        layer.cornerCurve = .continuous
        layer.borderWidth = 0.5

        for _ in 0..<3 {
            let container = UIView()
            container.clipsToBounds = true
            container.layer.borderWidth = 1.5
            let img = UIImageView()
            img.contentMode = .scaleAspectFit
            img.isHidden = true
            let letter = UILabel()
            letter.textAlignment = .center
            container.addSubview(img)
            container.addSubview(letter)
            addSubview(container)
            badgeContainers.append(container)
            badgeImages.append(img)
            badgeLetters.append(letter)
        }

        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)

        chevron.image = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: Ink.Size.micro, weight: .semibold))
        chevron.contentMode = .scaleAspectFit
        addSubview(chevron)

        button.addAction(UIAction { [weak self] _ in
            self?.presentSourcesSheet()
        }, for: .touchUpInside)
        addSubview(button)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatSourcesPillView, _) in
            view.refreshColors()
        }
        refreshColors()
    }

    func configure(urls: [URL], titles: [URL: String]) {
        let same = self.urls == urls && self.titles == titles
        self.urls = urls
        self.titles = titles
        guard !same else {
            refreshColors()
            return
        }

        iconTasks.forEach { $0.cancel() }
        iconTasks.removeAll(keepingCapacity: true)

        var seen: Set<String> = []
        let sites = urls.filter { seen.insert(SourcesRow.site($0)).inserted }
        let shownSites = Array(sites.prefix(3))

        for index in 0..<3 {
            let container = badgeContainers[index]
            let imgView = badgeImages[index]
            let letter = badgeLetters[index]
            if index < shownSites.count {
                let site = SourcesRow.site(shownSites[index])
                container.isHidden = false
                imgView.isHidden = true
                imgView.image = nil
                letter.isHidden = false
                letter.text = String(site.first ?? "?").uppercased()
                let task = Task { [weak self] in
                    let fetched = await BrandIcons.shared.icon(for: site)
                    guard !Task.isCancelled, let self, index < self.badgeImages.count else { return }
                    if let fetched {
                        self.badgeImages[index].image = fetched
                        self.badgeImages[index].isHidden = false
                        self.badgeLetters[index].isHidden = true
                        self.refreshColors()
                    }
                }
                iconTasks.append(task)
            } else {
                container.isHidden = true
            }
        }

        label.font = UIFont.systemFont(ofSize: Ink.Size.micro, weight: .medium)
        label.text = "\(urls.count) 个来源"
        accessibilityLabel = "\(urls.count) 个来源，点开看"
        refreshColors()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        superview?.setNeedsLayout()
        superview?.superview?.setNeedsLayout()
    }

    func resetForReuse() {
        iconTasks.forEach { $0.cancel() }
        iconTasks.removeAll(keepingCapacity: true)
        urls = []
        titles = [:]
        onOpenURL = nil
        detentObserver = nil
    }

    private func presentSourcesSheet() {
        guard !urls.isEmpty, let host = hostViewController else { return }
        Haptics.light()
        let onOpen = onOpenURL
        let weakHostBox = WeakViewControllerBox()
        let observer = SourcesDetentObserver { [weak self] in
            self?.detentObserver = nil
        }
        detentObserver = observer
        let sheet = SourcesHostedSheet(detent: observer, urls: urls, titles: titles) { [weak self] url in
            let presented = weakHostBox.vc
            self?.detentObserver = nil
            if let presented {
                presented.dismiss(animated: true) {
                    onOpen?(url)
                }
            } else {
                onOpen?(url)
            }
        }
        let vc = UIHostingController(rootView: sheet)
        vc.view.backgroundColor = .clear
        weakHostBox.vc = vc
        if let presentation = vc.sheetPresentationController {
            presentation.detents = [.medium(), .large()]
            presentation.selectedDetentIdentifier = .medium
            presentation.prefersGrabberVisible = true
            presentation.delegate = observer
        }
        host.present(vc, animated: true)
    }

    private var lastColorSignature = ""

    private func refreshColors() {
        let theme = Theme.shared
        let badgeMask = (0..<3).map { badgeImages[$0].isHidden ? "1" : "0" }.joined()
        let sig = "\(traitCollection.userInterfaceStyle.rawValue)|\(theme.key)|\(theme.white)|\(theme.oled)|\(badgeMask)"
        guard sig != lastColorSignature else { return }
        lastColorSignature = sig

        backgroundColor = UIColor(Ink.paperRaised)
        layer.borderColor = UIColor(Ink.rule).resolvedColor(with: traitCollection).withAlphaComponent(0.85).cgColor
        label.textColor = UIColor(Ink.inkSoft)
        chevron.tintColor = UIColor(Ink.inkFaint)
        let borderCG = UIColor(Ink.paperRaised).resolvedColor(with: traitCollection).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in 0..<3 {
            let container = badgeContainers[index]
            container.backgroundColor = badgeImages[index].isHidden ? UIColor(Ink.inkSoft) : UIColor(Ink.Artwork.white)
            container.layer.borderColor = borderCG
            badgeLetters[index].textColor = UIColor(Ink.Artwork.white)
        }
        CATransaction.commit()
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let iconSize = 16 * UIScale.factor
        let visibleCount = badgeContainers.filter { !$0.isHidden }.count
        let iconsWidth = visibleCount > 0 ? (iconSize + CGFloat(visibleCount - 1) * max(4, iconSize - 5)) : 0
        let labelFit = label.sizeThatFits(CGSize(width: size.width, height: ChatCellMetrics.sourcesPillHeight))
        let totalW = (6 * UIScale.factor)
            + iconsWidth
            + (visibleCount > 0 ? Ink.Space.s : 0)
            + ceil(labelFit.width)
            + Ink.Space.s
            + 10
            + (10 * UIScale.factor)
        let maxAllowed = min(size.width, 190 * UIScale.factor)
        return CGSize(width: min(maxAllowed, ceil(totalW)), height: ChatCellMetrics.sourcesPillHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        layer.cornerRadius = h * 0.5
        button.frame = bounds

        let iconSize = 16 * UIScale.factor
        var x = 6 * UIScale.factor
        let visibleIndices = badgeContainers.indices.filter { !badgeContainers[$0].isHidden }
        for (order, idx) in visibleIndices.enumerated() {
            let container = badgeContainers[idx]
            container.frame = CGRect(x: x, y: (h - iconSize) * 0.5, width: iconSize, height: iconSize)
            container.layer.cornerRadius = iconSize * 0.5
            container.layer.zPosition = CGFloat(10 - order)
            badgeImages[idx].frame = container.bounds.insetBy(dx: iconSize * 0.14, dy: iconSize * 0.14)
            badgeLetters[idx].frame = container.bounds
            badgeLetters[idx].font = UIFont.systemFont(ofSize: iconSize * 0.44, weight: .bold)
            if order < visibleIndices.count - 1 {
                x += max(4, iconSize - 5)
            } else {
                x += iconSize
            }
        }
        if !visibleIndices.isEmpty { x += Ink.Space.s }

        let chevronW: CGFloat = 9
        let rightPad = 10 * UIScale.factor
        let labelMaxW = max(20, bounds.width - x - Ink.Space.s - chevronW - rightPad)
        let labelFit = label.sizeThatFits(CGSize(width: labelMaxW, height: h))
        label.frame = CGRect(x: x, y: 0, width: min(labelMaxW, ceil(labelFit.width)), height: h)
        chevron.frame = CGRect(x: bounds.width - rightPad - chevronW, y: (h - 10) * 0.5, width: chevronW, height: 10)
    }
}

/// Pure UIKit footer row under assistant replies (copy, retry, ⋯ menu, stats, and PetPerch clearance tracking).
@MainActor
final class ChatBotFooterView: UIView {
    var onCopy: (() -> Void)?
    var publicKeyForCopy: (() -> String?)?
    var onSelectText: (() -> Void)?
    var onRedo: (() -> Void)?
    var onSpeak: (() -> Void)?
    var onQuote: (() -> Void)?
    var onSaveNote: (() -> Void)?
    var onLongNote: (() -> Void)?
    var onShare: (() -> Void)?
    var onFork: (() -> Void)?
    var onMultiSelect: (() -> Void)?
    var onDelete: (() -> Void)?

    private let actionsCluster = UIView()
    private let copyButton = UIButton(type: .system)
    private let retryButton = UIButton(type: .system)
    private let moreButton = UIButton(type: .system)
    private let statsLabel = UILabel()

    private var showsSelectText = true
    private var showsRetry = false
    private var showsStats = false
    private var isRoom = false
    private var isSpeaking = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        addSubview(actionsCluster)

        configureIconButton(copyButton, symbol: "doc.on.doc", label: "复制") { [weak self] in
            self?.onCopy?()
        }
        configureIconButton(retryButton, symbol: "arrow.clockwise", label: "重来一次") { [weak self] in
            Haptics.light()
            self?.onRedo?()
        }
        configureIconButton(moreButton, symbol: "ellipsis", label: "更多", action: nil)
        moreButton.showsMenuAsPrimaryAction = true
        moreButton.menu = UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] completion in
                let items = MainActor.assumeIsolated {
                    self?.makeMoreMenuElements() ?? []
                }
                completion(items)
            }
        ])

        actionsCluster.addSubview(copyButton)
        actionsCluster.addSubview(retryButton)
        actionsCluster.addSubview(moreButton)

        statsLabel.font = UIFont.monospacedDigitSystemFont(ofSize: Ink.Size.micro, weight: .regular)
        statsLabel.textAlignment = .right
        statsLabel.adjustsFontSizeToFitWidth = true
        statsLabel.minimumScaleFactor = 0.8
        addSubview(statsLabel)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: ChatBotFooterView, _) in
            view.refreshColors()
        }
        refreshColors()
    }

    private func configureIconButton(_ button: UIButton, symbol: String, label: String, action: (() -> Void)?) {
        let cfg = UIImage.SymbolConfiguration(pointSize: Ink.Size.small, weight: .regular)
        button.setImage(UIImage(systemName: symbol, withConfiguration: cfg), for: .normal)
        button.accessibilityLabel = label
        if let action {
            button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        }
    }

    private var lastConfigSignature = ""
    private var lastColorSignature = ""

    func configure(row: ChatListRowItem, showsSelectText: Bool = true) {
        let newest = row.isLatestBot && row.isLastLine
        let signature = "\(row.line.id)|\(newest)|\(row.showStats)|\(row.isRoom)|\(row.isSpeakingThisLine)|\(row.line.seconds ?? -1)|\(row.line.tokens ?? -1)|\(showsSelectText)|\(UIScale.factor)"
        if signature != lastConfigSignature {
            lastConfigSignature = signature
            self.showsSelectText = showsSelectText
            showsRetry = newest
            showsStats = newest && row.showStats
            isRoom = row.isRoom
            isSpeaking = row.isSpeakingThisLine

            retryButton.isHidden = !showsRetry
            statsLabel.isHidden = !showsStats
            if showsStats {
                statsLabel.font = UIFont.monospacedDigitSystemFont(ofSize: Ink.Size.micro, weight: .regular)
                statsLabel.text = ChatPage.numbers(row.line)
            } else {
                statsLabel.text = nil
            }
            setNeedsLayout()
        }
        refreshColors()
    }

    private func makeMoreMenuElements() -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if let key = publicKeyForCopy?() {
            items.append(UIAction(title: L.t("chat.copySSHPublicKey"), image: UIImage(systemName: "key")) { _ in
                ClipboardFeedback.copy(key, stripInvisible: false)
            })
        }
        if showsSelectText {
            items.append(UIAction(
                title: L.t("chat.selectText"),
                image: UIImage(systemName: "text.cursor") ?? UIImage(systemName: "doc.plaintext")
            ) { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil else { return }
                    self.onSelectText?()
                }
            })
        }
        items.append(contentsOf: [
            UIAction(
                title: isSpeaking ? "停止朗读" : "朗读",
                image: UIImage(systemName: isSpeaking ? "stop.circle" : "speaker.wave.2")
            ) { [weak self] _ in self?.onSpeak?() },
            UIAction(
                title: "引用追问",
                image: UIImage(systemName: "text.quote")
            ) { [weak self] _ in self?.onQuote?() },
            UIAction(
                title: L.t("saveNote.title"),
                image: UIImage(systemName: "square.and.arrow.down.on.square")
            ) { [weak self] _ in self?.onSaveNote?() },
            UIAction(
                title: Words.t("做成长图"),
                image: UIImage(systemName: "photo.on.rectangle")
            ) { [weak self] _ in self?.onLongNote?() },
            UIAction(
                title: "分享",
                image: UIImage(systemName: "square.and.arrow.up")
            ) { [weak self] _ in self?.onShare?() },
        ])
        if !isRoom {
            items.append(UIAction(
                title: Words.t("从这里另起一叶"),
                image: UIImage(systemName: "arrow.triangle.branch")
            ) { [weak self] _ in self?.onFork?() })
        }
        items.append(UIAction(
            title: L.t("chat.multiSelect"),
            image: UIImage(systemName: "checklist")
        ) { [weak self] _ in self?.onMultiSelect?() })
        items.append(UIAction(
            title: L.t("actions.delete"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive
        ) { [weak self] _ in self?.onDelete?() })
        return items
    }

    func actionsRectInWindow() -> CGRect {
        guard window != nil else { return .null }
        return actionsCluster.convert(actionsCluster.bounds, to: nil)
    }

    func resetForReuse() {
        showsSelectText = true
        showsRetry = false
        showsStats = false
        isRoom = false
        isSpeaking = false
        lastConfigSignature = ""
        onCopy = nil
        publicKeyForCopy = nil
        onSelectText = nil
        onRedo = nil
        onSpeak = nil
        onQuote = nil
        onSaveNote = nil
        onLongNote = nil
        onShare = nil
        onFork = nil
        onMultiSelect = nil
        onDelete = nil
    }

    private func refreshColors() {
        let theme = Theme.shared
        let colorSig = "\(traitCollection.userInterfaceStyle.rawValue)|\(theme.key)|\(theme.white)|\(theme.oled)"
        guard colorSig != lastColorSignature else { return }
        lastColorSignature = colorSig

        let faint = UIColor(Ink.inkFaint)
        copyButton.tintColor = faint
        retryButton.tintColor = faint
        moreButton.tintColor = faint
        statsLabel.textColor = faint.withAlphaComponent(0.85)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let btnSize: CGFloat = 28
        let gap = Ink.Space.xs
        let leadOffset: CGFloat = -5

        var x: CGFloat = 0
        copyButton.frame = CGRect(x: x, y: (h - btnSize) * 0.5, width: btnSize, height: btnSize)
        x += btnSize + gap
        if showsRetry {
            retryButton.frame = CGRect(x: x, y: (h - btnSize) * 0.5, width: btnSize, height: btnSize)
            x += btnSize + gap
        }
        moreButton.frame = CGRect(x: x, y: (h - btnSize) * 0.5, width: btnSize, height: btnSize)
        x += btnSize

        actionsCluster.frame = CGRect(x: leadOffset, y: 0, width: x, height: h)

        if showsStats {
            let statsX = actionsCluster.frame.maxX + Ink.Space.s
            let statsW = max(0, bounds.width - statsX)
            statsLabel.frame = CGRect(x: statsX, y: 0, width: statsW, height: h)
        }
    }
}

private final class WeakViewControllerBox {
    weak var vc: UIViewController?
}

@MainActor
private final class SourcesDetentObserver: NSObject, UISheetPresentationControllerDelegate, ObservableObject {
    @Published var isFull = false
    private let onDismiss: () -> Void

    init(onDismiss: @escaping () -> Void) {
        self.onDismiss = onDismiss
    }

    func sheetPresentationControllerDidChangeSelectedDetentIdentifier(_ sheetPresentationController: UISheetPresentationController) {
        isFull = sheetPresentationController.selectedDetentIdentifier == .large
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        onDismiss()
    }
}

private struct SourcesHostedSheet: View {
    @ObservedObject var detent: SourcesDetentObserver
    let urls: [URL]
    let titles: [URL: String]
    let open: (URL) -> Void

    var body: some View {
        SourcesSheet(urls: urls, titles: titles, open: open)
            .background { DetentPaperSurface(isFull: detent.isFull) }
    }
}
