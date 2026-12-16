// Developer tool, not part of the app: prints how big an app's accessibility tree is and where
// the elements are, which is what XCUITest has to snapshot. Needs the Accessibility permission.
//   Kit/scripts/axdump.sh <pid> [min-share-percent]
import Cocoa

guard CommandLine.arguments.count > 1, let pid = pid_t(CommandLine.arguments[1]) else {
    print("usage: axdump <pid> [min-share-percent]"); exit(2)
}
let minShare = Double(CommandLine.arguments.dropFirst(2).first ?? "") ?? 5
guard AXIsProcessTrusted() else {
    print("not trusted: grant Accessibility to \(CommandLine.arguments[0]) (or to the app running this shell)"); exit(1)
}
let limit = 300_000
let started = Date()

final class Node {
    let role: String, label: String
    var children: [Node] = []
    var size = 1
    init(role: String, label: String) { self.role = role; self.label = label }
}

func attr(_ e: AXUIElement, _ a: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
}

var total = 0
var maxDepth = 0
func build(_ e: AXUIElement, _ depth: Int) -> Node {
    total += 1
    maxDepth = max(maxDepth, depth)
    let id = attr(e, "AXIdentifier") as? String ?? ""
    let title = (attr(e, kAXTitleAttribute) as? String) ?? (attr(e, kAXDescriptionAttribute) as? String) ?? ""
    let node = Node(role: attr(e, kAXRoleAttribute) as? String ?? "?", label: [id, title].filter { !$0.isEmpty }.joined(separator: " ").prefix(50).description)
    guard total < limit, depth < 400 else { return node }
    for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
        let c = build(child, depth + 1)
        node.children.append(c)
        node.size += c.size
    }
    return node
}

let app = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(app, 10)
let root = build(app, 0)
print("\(total) elements, depth \(maxDepth), \(String(format: "%.1f", Date().timeIntervalSince(started)))s\(total >= limit ? " (stopped at limit)" : "")")

// Each subtree holding at least minShare% of all elements, so the path to a blow-up is visible.
func show(_ n: Node, _ depth: Int) {
    let share = Double(n.size) / Double(total) * 100
    guard share >= minShare || depth <= 1 else { return }
    let roles = Dictionary(grouping: n.children, by: \.role).mapValues(\.count).sorted { $0.value > $1.value }.prefix(3).map { "\($0.key)×\($0.value)" }
    print(String(repeating: "  ", count: depth) + "\(n.role) '\(n.label)' \(n.size) (\(Int(share))%) kids: \(n.children.count) \(roles.joined(separator: " "))")
    for c in n.children.sorted(by: { $0.size > $1.size }) { show(c, depth + 1) }
}
show(root, 0)
