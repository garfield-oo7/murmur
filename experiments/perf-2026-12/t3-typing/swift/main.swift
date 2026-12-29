import Foundation
// SwiftPM makes this for the package; nothing here loads a resource.
extension Bundle { static var module: Bundle { .main } }
// Runs the real PieceEditor against a box that lives in another process: one JSON line per call.
func ask(_ o: [String: Any]) -> [String: Any] {
    var d = try! JSONSerialization.data(withJSONObject: o); d.append(10)
    FileHandle.standardOutput.write(d)
    guard let l = readLine(), let r = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any] else { exit(0) }
    return r
}
@MainActor final class Bridge: EditableField {
    func select(_ r: Range<Int>) async -> Bool { ask(["op": "select", "at": r.lowerBound, "n": r.count])["ok"] as! Bool }
    func selection() async -> Range<Int>? { guard let a = ask(["op": "selection"])["r"] as? [Int] else { return nil }; return a[0]..<a[0] + a[1] }
    func text(in r: Range<Int>) async -> String? { ask(["op": "text", "at": r.lowerBound, "n": r.count])["s"] as? String }
    func refusal() async -> String? { ask(["op": "refusal"])["s"] as? String }
    func type(_ c: String) async -> Bool {
        guard ask(["op": "type", "s": c])["ok"] as? Bool == true else { return false }
        try? await Task.sleep(for: .milliseconds(5))
        return true
    }
}
let box = Bridge()
var job = ask(["op": "ready"])
while true {
    let typed = job["typed"] as! String, target = job["target"] as! String
    if job["plan"] != nil {
        job = ask(["op": "plan", "pieces": LiveEdit.pieces(from: typed, to: target).map { [$0.offset, $0.deleted, $0.typing] as [Any] }]); continue
    }
    if let t = job["chunks"] as? String { job = ask(["op": "chunks", "chunks": LiveEdit.chunks(of: t)]); continue }
    let out: String, why: String
    switch await PieceEditor.edit(box, typed: typed, at: job["anchor"] as! Int, to: target) {
    case .done: (out, why) = ("done", "")
    case .untouched: (out, why) = ("untouched", "")
    case .stopped(let r, _): (out, why) = ("stopped", r)
    }
    job = ask(["op": "outcome", "out": out, "why": why])
}
