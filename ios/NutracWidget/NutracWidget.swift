import WidgetKit
import SwiftUI
import AppIntents

// MARK: - Antippen = gespeichertes Lebensmittel eintragen

struct AddMealIntent: AppIntent {
    static var title: LocalizedStringResource = "Lebensmittel eintragen"
    static var isDiscoverable: Bool = false

    @Parameter(title: "ID") var mealId: String
    @Parameter(title: "Name") var name: String

    init() {}
    init(mealId: String, name: String) {
        self.mealId = mealId
        self.name = name
    }

    func perform() async throws -> some IntentResult {
        let d = Shared.local
        var msg = "Nicht gespeichert – kein Netz?"
        if let c = Shared.config {
            do {
                let r = try await Shared.rpc("widget_add", [
                    "p_token": c.token,
                    "p_meal": mealId,
                    "p_date": Shared.dayKey(),
                    "p_t": Int64(Date().timeIntervalSince1970 * 1000)
                ])
                if r["ok"] as? Bool == true {
                    msg = "✓ " + name + " · " + Shared.fmt(Shared.number(r["kcal"])) + " kcal"
                } else if (r["error"] as? String) == "token" {
                    msg = "Bitte Nutrac einmal öffnen"
                }
            } catch {}
        } else {
            msg = "Bitte Nutrac öffnen und anmelden"
        }
        d.set(msg, forKey: "flash")
        d.set(Date().timeIntervalSince1970, forKey: "flashAt")
        return .result()
    }
}

// MARK: - Daten

struct NutracEntry: TimelineEntry {
    let date: Date
    let loggedIn: Bool
    let eaten: Double?
    let goal: Double?
    let meals: [SavedMeal]
    let flash: String?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> NutracEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (NutracEntry) -> Void) {
        if context.isPreview { completion(.sample); return }
        Task { completion(await load(withFlash: true)) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NutracEntry>) -> Void) {
        Task {
            let now = Date()
            let e = await load(withFlash: true)
            var entries = [e]
            if e.flash != nil {
                let plain = NutracEntry(date: now.addingTimeInterval(8), loggedIn: e.loggedIn, eaten: e.eaten, goal: e.goal, meals: e.meals, flash: nil)
                entries.append(plain)
            }
            let midnight = Calendar.current.startOfDay(for: now.addingTimeInterval(86400))
            let next = min(now.addingTimeInterval(15 * 60), midnight.addingTimeInterval(5))
            completion(Timeline(entries: entries, policy: .after(next)))
        }
    }

    private func load(withFlash: Bool) async -> NutracEntry {
        let d = Shared.local
        let today = Shared.dayKey()
        var flash: String? = nil
        if withFlash, let f = d.string(forKey: "flash"), Date().timeIntervalSince1970 - d.double(forKey: "flashAt") < 8 {
            flash = f
        }
        // Widget zeigt nur noch die gegessenen Kalorien – kein Ziel, kein "offen"/"drüber"
        let goal: Double? = nil
        guard let c = Shared.config else {
            return NutracEntry(date: Date(), loggedIn: false, eaten: nil, goal: nil, meals: [], flash: flash)
        }
        do {
            let r = try await Shared.rpc("widget_state", ["p_token": c.token, "p_date": today])
            if (r["error"] as? String) == "token" {
                return NutracEntry(date: Date(), loggedIn: false, eaten: nil, goal: nil, meals: [], flash: flash)
            }
            let meals = ((r["meals"] as? [[String: Any]]) ?? []).compactMap(SavedMeal.from)
            let eaten = Shared.number(r["eaten"])
            if let data = try? JSONEncoder().encode(meals) { d.set(data, forKey: "mealsCache") }
            d.set(eaten, forKey: "eatenCache")
            d.set(today, forKey: "eatenDay")
            return NutracEntry(date: Date(), loggedIn: true, eaten: eaten, goal: goal, meals: meals, flash: flash)
        } catch {
            // offline: letzter Stand
            let meals = (d.data(forKey: "mealsCache")).flatMap { try? JSONDecoder().decode([SavedMeal].self, from: $0) } ?? []
            let eaten: Double? = d.string(forKey: "eatenDay") == today ? d.double(forKey: "eatenCache") : 0
            return NutracEntry(date: Date(), loggedIn: true, eaten: eaten, goal: goal, meals: meals, flash: flash)
        }
    }
}

extension NutracEntry {
    static let sample = NutracEntry(date: Date(), loggedIn: true, eaten: 1240, goal: nil, meals: [
        SavedMeal(id: "1", name: "Haferflocken", kcal: 296, amount: 80, unit: "g", pieceName: nil),
        SavedMeal(id: "2", name: "Toast", kcal: 100, amount: 2, unit: "piece", pieceName: "Scheibe"),
        SavedMeal(id: "3", name: "Skyr", kcal: 158, amount: 250, unit: "g", pieceName: nil),
        SavedMeal(id: "4", name: "Banane", kcal: 105, amount: 1, unit: "piece", pieceName: "Stück"),
        SavedMeal(id: "5", name: "Hähnchenbrust", kcal: 165, amount: 150, unit: "g", pieceName: nil),
        SavedMeal(id: "6", name: "Reis", kcal: 534, amount: 150, unit: "g", pieceName: nil)
    ], flash: nil)
}

// MARK: - Ansicht

struct KcalHeader: View {
    let entry: NutracEntry
    let t: Theme
    var compact = false

    var body: some View {
        let eaten = entry.eaten ?? 0
        let goal = entry.goal ?? 0
        let open = goal - eaten
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Shared.fmt(eaten))
                    .font(.system(size: compact ? 26 : 22, weight: .semibold, design: .monospaced))
                    .foregroundStyle(t.fg)
                if goal > 0 {
                    Text("/ " + Shared.fmt(goal))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(t.muted)
                }
                Text("kcal").font(.system(size: 12, design: .monospaced)).foregroundStyle(t.muted)
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            if goal > 0 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(t.track)
                        Capsule().fill(open < 0 ? Color(hex: "#d93f37") : t.wm)
                            .frame(width: max(4, g.size.width * min(1, eaten / goal)))
                    }
                }
                .frame(height: 5)
                Text(Shared.fmt(abs(open)) + (open < 0 ? " drüber" : " offen"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(open < 0 ? Color(hex: "#d93f37") : t.muted)
            }
        }
    }
}

struct MediumHeader: View {
    let entry: NutracEntry
    let t: Theme

    var body: some View {
        let eaten = entry.eaten ?? 0
        let goal = entry.goal ?? 0
        let open = goal - eaten
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                if let f = entry.flash {
                    Text(f).font(.system(size: 12, weight: .semibold)).foregroundStyle(t.fg).lineLimit(1)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(Shared.fmt(eaten)).font(.system(size: 17, weight: .semibold, design: .monospaced)).foregroundStyle(t.fg)
                        Text((goal > 0 ? "/ " + Shared.fmt(goal) + " " : "") + "kcal").font(.system(size: 11, design: .monospaced)).foregroundStyle(t.muted)
                        if goal > 0 {
                            Text("· " + Shared.fmt(abs(open)) + (open < 0 ? " drüber" : " offen"))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(open < 0 ? Color(hex: "#d93f37") : t.muted)
                        }
                    }
                    .lineLimit(1).minimumScaleFactor(0.6)
                }
                Spacer(minLength: 4)
                ManualButton(t: t)
            }
            if goal > 0 {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(t.track)
                        Capsule().fill(open < 0 ? Color(hex: "#d93f37") : t.wm)
                            .frame(width: max(4, g.size.width * min(1, eaten / goal)))
                    }
                }
                .frame(height: 4)
            }
        }
    }
}

struct ManualButton: View {
    let t: Theme
    var body: some View {
        Link(destination: URL(string: "nutrac://manual")!) {
            HStack(spacing: 4) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                Text("Manuell").font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(t.wm))
            .foregroundStyle(t.wmOn)
        }
    }
}

struct MealButton: View {
    let meal: SavedMeal
    let t: Theme
    var body: some View {
        Button(intent: AddMealIntent(mealId: meal.id, name: meal.name)) {
            VStack(alignment: .leading, spacing: 2) {
                Text(meal.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(t.fg)
                    .lineLimit(1)
                Text(Shared.fmt(Double(meal.kcal)) + " kcal · " + meal.amountLabel)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(t.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(t.card))
        }
        .buttonStyle(.plain)
    }
}

struct NutracWidgetView: View {
    @Environment(\.widgetFamily) var family
    let entry: NutracEntry

    var body: some View {
        let t = Theme.current()
        Group {
            if !entry.loggedIn {
                VStack(alignment: .leading, spacing: 6) {
                    Text("nutrac").font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(t.fg)
                    Text("Öffne Nutrac und melde dich an.").font(.system(size: 12)).foregroundStyle(t.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .widgetURL(URL(string: "nutrac://open"))
            } else if family == .systemSmall {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Heute").font(.system(size: 11, weight: .semibold)).foregroundStyle(t.muted)
                    KcalHeader(entry: entry, t: t, compact: true)
                    Spacer(minLength: 0)
                    if let f = entry.flash {
                        Text(f).font(.system(size: 10)).foregroundStyle(t.fg).lineLimit(2)
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                            Text("Manuell").font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(t.wm))
                        .foregroundStyle(t.wmOn)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .widgetURL(URL(string: "nutrac://manual"))
            } else {
                let cols = [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)]
                let count = family == .systemLarge ? 8 : 4
                VStack(alignment: .leading, spacing: family == .systemLarge ? 8 : 6) {
                    if family == .systemLarge {
                        HStack(alignment: .top) {
                            KcalHeader(entry: entry, t: t)
                            Spacer(minLength: 8)
                            ManualButton(t: t)
                        }
                        if let f = entry.flash {
                            Text(f).font(.system(size: 11, weight: .semibold)).foregroundStyle(t.fg).lineLimit(1)
                        }
                    } else {
                        MediumHeader(entry: entry, t: t)
                    }
                    if entry.meals.isEmpty {
                        Text("Noch nichts gespeichert. Leg in Nutrac unter + → Gespeicherte Lebensmittel etwas an.")
                            .font(.system(size: 11)).foregroundStyle(t.muted)
                        Spacer(minLength: 0)
                    } else {
                        LazyVGrid(columns: cols, spacing: 6) {
                            ForEach(entry.meals.prefix(count)) { m in
                                MealButton(meal: m, t: t).frame(height: family == .systemLarge ? 46 : 36)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .containerBackground(for: .widget) { t.bg }
    }
}

// MARK: - Widget

struct NutracWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Shared.widgetKind, provider: Provider()) { entry in
            NutracWidgetView(entry: entry)
        }
        .configurationDisplayName("Nutrac")
        .description("Kalorien von heute. Gespeichertes mit einem Tipp eintragen.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct NutracWidgetBundle: WidgetBundle {
    var body: some Widget {
        NutracWidget()
    }
}
