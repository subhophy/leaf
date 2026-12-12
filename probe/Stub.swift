import Foundation
struct ProjectNames {
    enum Kind { case command }
    struct About { var text = "" }
    var files: [String] = []
    var dict: [String: About] = [:]
    func all(_ k: Kind) -> [String: About] { dict }
}
