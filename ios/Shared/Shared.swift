import Foundation
import SwiftUI

/// Gemeinsamer Speicher von App und Widget (geteilter Schlüsselbund).
enum Shared {
    static let widgetKind = "NutracWidget"
    /// nur für das jeweilige Programm (App oder Widget)
    static var local: UserDefaults { .standard }

    private static var accessGroup: String {
        let prefix = (Bundle.main.object(forInfoDictionaryKey: "TeamPrefix") as? String) ?? ""
        return prefix + "de.benvoemel.nutrac.shared"
    }

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "nutrac",
         kSecAttrAccount as String: "shared",
         kSecAttrAccessGroup as String: accessGroup]
    }

    /// Gemeinsame Werte: token, url, key, goal, wm, dark
    static var store: [String: Any] {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return o
    }

    static func save(_ o: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: o) else { return }
        let q = query()
        let upd: [String: Any] = [kSecValueData as String: data,
                                  kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(q as CFDictionary, upd as CFDictionary) == errSecItemNotFound {
            var add = q
            upd.forEach { add[$0.key] = $0.value }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    struct Config {
        let token: String
        let url: String
        let key: String
    }

    static var config: Config? {
        let d = store
        guard let t = d["token"] as? String, !t.isEmpty,
              let u = d["url"] as? String, !u.isEmpty,
              let k = d["key"] as? String, !k.isEmpty else { return nil }
        return Config(token: t, url: u, key: k)
    }

    static func dayKey(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Ruft eine Datenbank-Funktion (Supabase RPC) auf.
    static func rpc(_ name: String, _ body: [String: Any]) async throws -> [String: Any] {
        guard let c = config, let url = URL(string: c.url + "/rest/v1/rpc/" + name) else {
            throw URLError(.userAuthenticationRequired)
        }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(c.key, forHTTPHeaderField: "apikey")
        req.setValue("Bearer " + c.key, forHTTPHeaderField: "Authorization")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    static func number(_ v: Any?) -> Double {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return 0
    }

    static func fmt(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "de_DE")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? String(Int(v.rounded()))
    }
}

struct SavedMeal: Codable, Hashable, Identifiable {
    let id: String
    let name: String
    let kcal: Int
    let amount: Double
    let unit: String
    let pieceName: String?

    var amountLabel: String {
        if unit == "piece" {
            let n = amount > 0 ? amount : 1
            let s = n == n.rounded() ? String(Int(n)) : String(format: "%.1f", n).replacingOccurrences(of: ".", with: ",")
            return s + "× " + ((pieceName?.isEmpty == false) ? pieceName! : "Stück")
        }
        return Shared.fmt(amount > 0 ? amount : 100) + " g"
    }

    static func from(_ o: [String: Any]) -> SavedMeal? {
        guard let id = o["id"] as? String else { return nil }
        return SavedMeal(id: id,
                         name: (o["name"] as? String) ?? "Lebensmittel",
                         kcal: Int(Shared.number(o["kcal"])),
                         amount: Shared.number(o["amount"]),
                         unit: (o["unit"] as? String) ?? "g",
                         pieceName: o["pieceName"] as? String)
    }
}

extension Color {
    init(hex: String, fallback: Color = .gray) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let v = UInt64(s, radix: 16) else { self = fallback; return }
        self = Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// Die beiden Farb-Designs der App.
struct Theme {
    let bg, card, fg, muted, track, wm, wmOn: Color

    static func current() -> Theme {
        let d = Shared.store
        let dark = (d["dark"] as? Bool) ?? false
        let wmHex = (d["wm"] as? String) ?? ""
        let wm = wmHex.isEmpty ? (dark ? Color(hex: "#ececec") : Color(hex: "#1d1d1d")) : Color(hex: wmHex)
        let light = ["#ffffff", "#f4f4f4", "#f2c230", "#ececec"].contains(wmHex.lowercased()) || (wmHex.isEmpty && dark)
        let wmOn = light ? Color(hex: "#151515") : Color(hex: "#f4f4f4")
        return dark
            ? Theme(bg: Color(hex: "#131313"), card: Color(hex: "#1d1d1d"), fg: Color(hex: "#ececec"), muted: Color(hex: "#a6a6a6"), track: Color(hex: "#2e2e2e"), wm: wm, wmOn: wmOn)
            : Theme(bg: Color(hex: "#8b8b8b"), card: Color(hex: "#959595"), fg: Color(hex: "#1d1d1d"), muted: Color(hex: "#3f3f3f"), track: Color(hex: "#7a7a7a"), wm: wm, wmOn: wmOn)
    }
}
