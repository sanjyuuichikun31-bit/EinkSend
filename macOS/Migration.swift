import Foundation

enum Migration {
  static let current = "local.einkmate.connect"
  static let previous = "local.einksend.preview"
  static let keys = [
    "readers3", "primary", "targets", "auto", "remember", "offline", "retry", "restore",
    "notifications", "sound", "drag", "finder", "policy", "days", "keys",
  ]
  static let marker = "einkSendMigrated301"
  static func merged(_ destination: [String: Any], _ prior: [String: Any]) -> [String: Any] {
    guard destination[marker] == nil else { return destination }
    var result = destination
    for key in keys where result[key] == nil { result[key] = prior[key] }
    result[marker] = true
    return result
  }
  static func run() {
    let defaults = UserDefaults.standard
    let dest = defaults.persistentDomain(forName: current) ?? [:]
    guard dest[marker] == nil else { return }
    let old = defaults.persistentDomain(forName: previous) ?? [:]
    let values = merged(dest, old)
    for key in keys where dest[key] == nil && values[key] != nil {
      defaults.set(values[key], forKey: key)
    }
    defaults.set(true, forKey: marker)
  }
}
