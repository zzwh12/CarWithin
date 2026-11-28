import Foundation

enum HeadUnitOutput: Int, CaseIterable {
    // Declaration order is the menu order. Raw values are the IDs saved by earlier versions.
    case browser = 0
    case carLife = 1
    case airPlay = 2
    case carbit = 12

    static let preferenceKey = "headUnitOutputV2"

    var title: String {
        switch self {
        case .browser: return CWL("浏览器")
        case .carLife: return "CarLife"
        case .airPlay: return "AirPlay"
        case .carbit: return CWL("亿连直连")
        }
    }

    static func restore(from defaults: UserDefaults) -> Self {
        let saved = defaults.object(forKey: preferenceKey) as? Int
        let output: Self
        if let saved {
            // An early fork used ID 6 for Carbit. Later builds used 6 for Ninebot 7
            // and saved a separate Ninebot 4.3-inch address when writing that choice.
            if saved == 6, defaults.object(forKey: "carbitAddress") != nil,
               defaults.object(forKey: "ninebot43Address") == nil {
                output = .carbit
            } else {
                output = Self(rawValue: saved) ?? .browser
            }
        } else if let previous = defaults.object(forKey: "headUnitOutput") as? Int {
            output = previous == 1 ? .carLife : .browser
        } else {
            output = defaults.bool(forKey: "carLifeEnabled") ? .carLife : .browser
        }
        if saved != output.rawValue {
            defaults.set(output.rawValue, forKey: preferenceKey)
        }
        return output
    }
}
