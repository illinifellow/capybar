/// The one menu bar item that holds every instrument side by side, so no other program's icon
/// can stand between them. Each instrument is a segment with its own image and tooltip; a press
/// on a segment opens its menu beneath it, as a status item of its own would, or runs its action.
import AppKit

/// Space left and right of a segment's image, as a status item leaves around its own.
private let SEGMENT_PADDING: CGFloat = 4
/// Gap between neighbouring segments, so their images stand as far apart as separate items do.
private let SEGMENT_SPACING: CGFloat = 8
private let SEGMENT_HIGHLIGHT_RADIUS: CGFloat = 4
private let BAR_AUTOSAVE_NAME = "capybarBar"
private let POSITION_KEY_PREFIX = "NSStatusItem Preferred Position "
private let VISIBLE_KEY_PREFIX = "NSStatusItem Visible "
/// The separate items of earlier versions, rightmost first: the bar takes the remembered place
/// of the first one found, and their keys are removed.
private let FORMER_AUTOSAVE_NAMES = ["capybarMicrophone", "capybarCamera", "capybarPing", "capybarNetwork", "capybarSystem", "capybarClaude"]

/// Where an instrument stands in the bar, left to right.
enum BarPosition: Int, CaseIterable {
    case claude, system, network, ping, microphone
}

/// One instrument's place in the bar: shows its image and, on a press, opens its menu or runs its action.
@MainActor final class BarSegment: NSButton {
    fileprivate let position: BarPosition
    /// The menu a press opens.
    var segmentMenu: NSMenu?
    /// What a press does instead, when the segment has no menu.
    var onPress: (@MainActor () -> Void)?
    /// Called after the image changed, so the bar can lay its segments out again.
    fileprivate var onImageChange: (() -> Void)?

    fileprivate init(position: BarPosition, menu: NSMenu?) {
        self.position = position
        segmentMenu = menu
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleNone
        wantsLayer = true
        layer?.cornerRadius = SEGMENT_HIGHLIGHT_RADIUS
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("BarSegment is built in code only") }

    override var image: NSImage? {
        didSet { onImageChange?() }
    }

    /// Opens the segment's menu right below the menu bar, the segment highlighted while it is
    /// open; without a menu runs `onPress`.
    override func mouseDown(with event: NSEvent) {
        guard let segmentMenu else { return onPress?() ?? () }
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        // The window's origin is the menu bar's lower edge; the menu hangs from there.
        let lowerEdge = convert(NSPoint.zero, from: nil).y
        segmentMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: lowerEdge), in: self)
        layer?.backgroundColor = nil
    }
}

/// The status item and its segments in left-to-right order.
@MainActor private final class Bar {
    let item: NSStatusItem
    private var segments: [BarSegment] = []

    init() {
        Bar.adoptFormerPosition()
        item = NSStatusBar.system.statusItem(withLength: 0)
        item.autosaveName = BAR_AUTOSAVE_NAME
    }

    func add(_ segment: BarSegment) {
        segments.append(segment)
        segments.sort { $0.position.rawValue < $1.position.rawValue }
        segment.onImageChange = { [unowned self] in layout() }
        item.button?.addSubview(segment)
        layout()
    }

    /// Places the segments one after another, each as wide as its image and padding, and makes
    /// the item exactly as wide as they are.
    func layout() {
        guard let button = item.button else { return }
        let height = button.bounds.height > 0 ? button.bounds.height : NSStatusBar.system.thickness
        var x: CGFloat = 0
        for segment in segments {
            let width = (segment.image?.size.width ?? 0) + 2 * SEGMENT_PADDING
            segment.frame = NSRect(x: x, y: 0, width: width, height: height)
            x += width + SEGMENT_SPACING
        }
        item.length = max(x - SEGMENT_SPACING, 0)
    }

    /// Gives the bar the place the user last gave capybar's separate items, the first time the
    /// bar appears, and forgets those items.
    private static func adoptFormerPosition() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: POSITION_KEY_PREFIX + BAR_AUTOSAVE_NAME) == nil,
           let former = FORMER_AUTOSAVE_NAMES.lazy.compactMap({ defaults.object(forKey: POSITION_KEY_PREFIX + $0) }).first {
            defaults.set(former, forKey: POSITION_KEY_PREFIX + BAR_AUTOSAVE_NAME)
        }
        for name in FORMER_AUTOSAVE_NAMES {
            defaults.removeObject(forKey: POSITION_KEY_PREFIX + name)
            defaults.removeObject(forKey: VISIBLE_KEY_PREFIX + name)
        }
    }
}

@MainActor private var bar: Bar?

/// Adds an instrument to the bar at its place.
/// @param position Where it stands. @param menu What a press opens; nil when the instrument sets `onPress` instead.
/// @returns The segment, which the instrument draws on.
@MainActor func addBarSegment(_ position: BarPosition, menu: NSMenu?) -> BarSegment {
    let shared = bar ?? Bar()
    bar = shared
    let segment = BarSegment(position: position, menu: menu)
    shared.add(segment)
    return segment
}
