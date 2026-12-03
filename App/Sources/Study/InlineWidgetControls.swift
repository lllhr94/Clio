import Foundation
import Observation

/// Only small, numeric control values cross from the offline widget. No form text or page data is retained.
struct InlineWidgetControl: Codable, Equatable {
    enum Kind: String, Codable {
        case range, checkbox, radio, select, tab
    }

    let key: UInt64
    let kind: Kind
    let value: Double

    static let limit = 32

    private var isValid: Bool {
        guard key <= UInt64(UInt32.max) + UInt64(Self.limit), value.isFinite else { return false }
        switch kind {
        case .range:
            return true
        case .select:
            return (-1...65535).contains(value) && value == value.rounded(.towardZero)
        case .checkbox, .radio, .tab:
            return value == 0 || value == 1
        }
    }

    static func decode(_ json: String) -> [Self]? {
        guard json.utf8.count <= 4096,
              let values = try? JSONDecoder().decode([Self].self, from: Data(json.utf8)),
              values.count <= limit, values.allSatisfy(\.isValid),
              Set(values.map(\.key)).count == values.count else { return nil }
        return values
    }

    /// Installed in a dedicated WebKit content world in the sandbox frame.
    static func script(restoring values: [Self]) -> String {
        let encoded = (try? JSONEncoder().encode(values)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return #"""
        (() => {
            if (window === window.top || location.href !== 'about:srcdoc') return;
            const saved = new Map(\#(encoded).map(control => [control.key, control]));
            const limit = \#(Self.limit);
            const selector = 'input[type=range], input[type=checkbox], input[type=radio], select:not([multiple]), button[type=button][role=tab][data-clio-remember]';

            function slots() {
                const nodes = document.querySelectorAll(selector);
                const used = new Set();
                const controls = [];
                for (let index = 0; index < Math.min(nodes.length, limit); index++) {
                    const node = nodes[index];
                    let key = index;
                    if (node.id && node.id.length <= 128) {
                        let hash = 2166136261;
                        for (let i = 0; i < node.id.length; i++) {
                            hash = Math.imul(hash ^ node.id.charCodeAt(i), 16777619);
                        }
                        const stableKey = limit + (hash >>> 0);
                        if (!used.has(stableKey)) key = stableKey;
                    }
                    used.add(key);
                    const kind = node.tagName === 'BUTTON' ? 'tab' : node.tagName === 'SELECT' ? 'select' : node.type;
                    controls.push({ node, key, kind });
                }
                return controls;
            }

            function read({ node, kind }) {
                switch (kind) {
                    case 'range': return node.valueAsNumber;
                    case 'select': return node.selectedIndex;
                    case 'tab': return node.getAttribute('aria-selected') === 'true' ? 1 : 0;
                    default: return node.checked ? 1 : 0;
                }
            }

            function restore() {
                // A marked tab can create or reveal its inputs, so select it before restoring those inputs.
                for (const control of slots()) {
                    const prior = saved.get(control.key);
                    if (control.kind === 'tab' && prior?.kind === 'tab' && prior.value === 1 && !read(control)) {
                        control.node.click();
                    }
                }
                const changed = [];
                for (const control of slots()) {
                    const { node, key, kind } = control;
                    const prior = saved.get(key);
                    if (!prior || prior.kind !== kind || kind === 'tab' || prior.value === read(control)) continue;
                    switch (kind) {
                        case 'range': node.valueAsNumber = prior.value; break;
                        case 'select':
                            if (prior.value >= node.options.length) continue;
                            node.selectedIndex = prior.value;
                            break;
                        default: node.checked = prior.value === 1;
                    }
                    changed.push(node);
                }
                for (const node of changed) {
                    node.dispatchEvent(new Event('input', { bubbles: true }));
                    node.dispatchEvent(new Event('change', { bubbles: true }));
                }
            }

            let scheduled = false;
            let sent;
            function capture() {
                const values = slots().map(control => ({
                    key: control.key, kind: control.kind, value: read(control)
                })).filter(control => Number.isFinite(control.value));
                const json = JSON.stringify(values);
                if (json === sent) return;
                sent = json;
                window.webkit?.messageHandlers?.clioWidgetControls?.postMessage(json);
            }

            function changed(event) {
                if (!event.isTrusted || !(event.target instanceof Element) || !event.target.closest(selector)) return;
                if (event.type === 'change') {
                    capture();
                } else if (!scheduled) {
                    scheduled = true;
                    requestAnimationFrame(() => { scheduled = false; capture(); });
                }
            }

            function start() {
                if (saved.size) restore();
                for (const event of ['input', 'change', 'click']) document.addEventListener(event, changed);
            }
            if (document.readyState === 'complete') {
                start();
            } else {
                window.addEventListener('load', start, { once: true });
            }
        })();
        """#
    }
}

@MainActor @Observable
final class InlineWidgetControlState {
    @ObservationIgnored private(set) var values: [InlineWidgetControl] = []
    var expanded = false

    func receive(_ json: String) {
        if let snapshot = InlineWidgetControl.decode(json) { values = snapshot }
    }
}

/// Keep only recent replies and widget controls in memory. A live reply's controls move to its saved ID.
@MainActor
final class InlineWidgetControlBook {
    private struct Key: Hashable {
        let position: String
        let source: UInt64
    }

    private typealias ReplyControls = BoundedLRUCache<Key, InlineWidgetControlState>
    private let replies = BoundedLRUCache<String, ReplyControls>(countLimit: 32)

    func controls(for reply: String, position: String, source: UInt64) -> InlineWidgetControlState {
        let row = replies.get(reply) ?? ReplyControls(countLimit: 16)
        replies.set(row, for: reply)
        let key = Key(position: position, source: source)
        if let existing = row.get(key) { return existing }
        let state = InlineWidgetControlState()
        row.set(state, for: key)
        return state
    }

    func commit(generation: Int, to reply: String) {
        let live = "streaming-\(generation)"
        guard let row = replies.get(live) else { return }
        replies.removeAll { $0 == live }
        replies.set(row, for: reply)
    }
}
