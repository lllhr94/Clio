import Foundation

func rejects(_ label: String, _ work: () throws -> Void) {
    do { try work(); fatalError(label) } catch { print("PASS", label) }
}
func callback(_ query: String, _ saved: String? = nil) throws -> String {
    try OAuthContract.callback(target: "/auth/callback?" + query, state: "abc", registered: saved).client
}
let valid = try callback("state=abc&code=a&client_id=issued")
precondition(valid == "issued")
let returning = try callback("state=abc&code=a", "saved")
precondition(returning == "saved")
rejects("cancel") { _ = try callback("state=abc&error=access_denied") }
rejects("state") { _ = try callback("state=other&code=a&client_id=issued") }
rejects("duplicate") { _ = try callback("state=abc&state=abc&code=a&client_id=issued") }
rejects("wrong client") { _ = try callback("state=abc&code=a&client_id=other", "saved") }
rejects("missing client") { _ = try callback("state=abc&code=a") }
rejects("dynamic client") { _ = try callback("state=abc&code=a&client_id=dynamic_agent_client") }
rejects("path") { _ = try OAuthContract.callback(target: "/callback?state=abc", state: "abc", registered: nil) }
let catalog = try JSONDecoder().decode(OAuthContract.Catalog.self, from: Data("""
{"models":[{"slug":"b","display_name":"B","visibility":"list"},{"slug":"x","display_name":"X","visibility":"hidden"},{"slug":"a","display_name":"A","visibility":"list"}]}
""".utf8))
precondition(catalog.visible.map(\.slug) == ["b", "a"])
let body = try JSONSerialization.jsonObject(with: OAuthContract.body(model: "b", text: "你好")) as! [String: Any]
precondition(Set(body.keys) == ["model","store","stream","input"] && body["stream"] as? Bool == true && body["store"] as? Bool == false)
precondition((body["input"] as? [[String:String]]) == [["role":"user","content":"你好"]])
var stream = OAuthContract.Stream()
_ = try stream.line(#"data: {"type":"response.output_text.delta","delta":"你好"}"#)
let delta = try stream.line("")
precondition(delta == "你好")
rejects("truncated after delta") { try stream.finish() }
for type in ["response.incomplete", "response.failed", "error"] {
    var failure = OAuthContract.Stream()
    _ = try failure.line("data: {\"type\":\"\(type)\"}")
    rejects(type) { _ = try failure.line("") }
}
_ = try stream.line(#"data: {"type":"response.completed"}"#)
_ = try stream.line("")
try stream.finish()
print("PASS registration, returning sign-in, model order, request body, delta and completion")
