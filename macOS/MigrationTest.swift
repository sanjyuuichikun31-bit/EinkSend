import Foundation

@main struct MigrationTest {
  static func main() {
    let src: [String: Any] = [
      "readers3": Data([1, 2, 3]), "primary": "a", "targets": ["a", "b"], "auto": false, "days": 30,
      "unknown": true,
    ]
    let result = Migration.merged(["days": 7, "untouched": true], src)
    precondition(
      result["days"] as? Int == 7 && result["unknown"] == nil
        && result["untouched"] as? Bool == true)
    precondition(
      result["targets"] as? [String] == ["a", "b"] && result["primary"] as? String == "a")
    precondition(
      result["auto"] as? Bool == false && result["readers3"] as? Data == Data([1, 2, 3]))
    var cleared = result
    cleared["targets"] = nil
    precondition(Migration.merged(cleared, src)["targets"] == nil)
    print("PASS import and no repeated migration")
  }
}
