import Foundation

func facetTest(_ dir: URL) throws {
    let db = try Store(dir.appendingPathComponent("filters.sqlite"))
    var c = try Clip.make([[textType: Data("docker run hello".utf8)]], app: "com.google.Chrome", device: "Mac Studio")
    c.pin = true
    try db.add(c)
    let terms = Filter(query: "今天 device:\"Mac Studio\" app:Chrome type:文本 docker")
    try check(db.search(terms).first?.id == c.id)
    try check(db.selectionIDs(terms) == [c.id])
    try check(db.search(Filter(query: "app:Safari docker")).isEmpty)
    try check(db.search(Filter(query: "device:Studio", smart: .command)).count == 1)
    try check(db.search(Filter(smart: .pinned)).count == 1)
    try check(db.search(Filter(remoteOnly: "Mac Studio")).isEmpty)
    try check(db.search(Filter(query: "type:image")).isEmpty)
    try check(SearchTerms("https://example.org").text == "https://example.org")
    try db.add(testItem("#f85"))
    try db.add(testItem("{\"example\":123}"))
    try check(db.search(Filter(smart: .color)).count == 1)
    try check(db.search(Filter(smart: .json)).count == 1)
    print("query tokens, device, smart groups and select-all OK")
}
