import Foundation

enum HIDMappingParser {
    static func parse(_ data: Data) -> [[String: Any]]? {
        guard
            let text = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }

        if text.hasPrefix("RegistryID") { return parseServiceTable(text) }
        return parseValue(text)
    }

    private static func parseValue(_ text: String) -> [[String: Any]]? {
        if text == "(null)" { return [] }

        var format = PropertyListSerialization.PropertyListFormat.openStep
        guard
            let value = try? PropertyListSerialization.propertyList(
                from: Data(text.utf8), options: [], format: &format),
            let values = value as? [Any],
            values.allSatisfy({ $0 is [String: Any] })
        else { return nil }

        return values.compactMap { $0 as? [String: Any] }
    }

    // macOS 27 prints one row per HID service instead of a single value:
    //
    //   RegistryID  Key                   Value
    //   100000930   UserKeyMapping   (
    //           {
    //           HIDKeyboardModifierMappingDst = 30064771181;
    //           HIDKeyboardModifierMappingSrc = 30064771129;
    //       }
    //   )
    //   100000ccf   UserKeyMapping   (null)
    //
    // A global set reaches every keyboard service, so the value most services
    // share stands for the global one.
    private static func parseServiceTable(_ text: String) -> [[String: Any]]? {
        var values: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst() {
            if let value = serviceRowValue(line) {
                values.append(value)
            } else if !values.isEmpty {
                values[values.count - 1] += "\n" + line
            } else if !line.allSatisfy(\.isWhitespace) {
                return nil
            }
        }

        var groups: [(mappings: [[String: Any]], count: Int)] = []
        for value in values {
            guard let mappings = parseValue(value) else { return nil }
            guard !mappings.isEmpty else { continue }
            if let index = groups.firstIndex(where: {
                ($0.mappings as NSArray).isEqual(to: mappings)
            }) {
                groups[index].count += 1
            } else {
                groups.append((mappings, 1))
            }
        }
        return groups.max { $0.count < $1.count }?.mappings ?? []
    }

    // A service row is "<registry id> <key> <value>" starting at column 0;
    // the value's continuation lines are indented or start with ")".
    private static func serviceRowValue(_ line: Substring) -> String? {
        let id = line.prefix { !$0.isWhitespace }
        guard !id.isEmpty, id.allSatisfy(\.isHexDigit) else { return nil }
        let afterID = line[id.endIndex...].drop { $0.isWhitespace }
        let key = afterID.prefix { !$0.isWhitespace }
        guard !key.isEmpty else { return nil }
        let value = afterID[key.endIndex...].drop { $0.isWhitespace }
        return value.isEmpty ? nil : String(value)
    }
}
