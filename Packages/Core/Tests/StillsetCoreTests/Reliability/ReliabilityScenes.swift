import CoreGraphics
import Foundation

// Interface pieces shared by the scenes. Coordinates are in points on a 393 x 852 screen.
private let blue = 0x007AFF, green = 0x34C759, red = 0xFF3B30, gray = 0x8E8E93, field = 0xF2F2F7, separator = 0xD1D1D6

private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }

private extension Canvas {
    func page(_ background: Int = 0xFFFFFF, clock: String = "9:41", ink: Int = 0x000000) {
        fill(CGRect(origin: .zero, size: size), background)
        text(clock, 60, 30, 16, ink, bold: true, .center)
        fill(rect(338, 24, 25, 12), ink, radius: 4)
    }

    func header(_ title: String, back: String? = nil, ink: Int = 0x000000) {
        if let back {
            line([CGPoint(x: 22, y: 72), CGPoint(x: 13, y: 81), CGPoint(x: 22, y: 90)], blue)
            text(back, 28, 81, 17, blue)
        }
        text(title, 196, 81, 17, ink, bold: true, .center)
    }

    func largeTitle(_ title: String, ink: Int = 0x000000) { text(title, 18, 120, 34, ink, bold: true) }

    func toggle(_ isOn: Bool, _ y: CGFloat) {
        fill(rect(320, y - 15, 51, 31), isOn ? green : 0xE9E9EB, radius: 16)
        fill(rect(isOn ? 342 : 322, y - 13, 27, 27), 0xFFFFFF, radius: 14)
    }

    func row(_ title: String, _ y: CGFloat, detail: String? = nil, ink: Int = 0x000000, line isSeparated: Bool = true) {
        text(title, 20, y, 17, ink)
        if let detail { text(detail, 373, y, 17, gray, .trailing) }
        if isSeparated { fill(rect(20, y + 24, 373, 0.5), separator) }
    }

    func check(_ y: CGFloat, x: CGFloat = 355, _ color: Int = blue) {
        line([CGPoint(x: x, y: y), CGPoint(x: x + 5, y: y + 6), CGPoint(x: x + 14, y: y - 6)], color, width: 2.4)
    }

    func button(_ title: String, _ y: CGFloat, _ color: Int = blue, enabled: Bool = true) {
        fill(rect(20, y - 25, 353, 50), enabled ? color : 0xC7C7CC, radius: 12)
        text(title, 196, y, 17, 0xFFFFFF, bold: true, .center)
    }

    func input(_ label: String, _ value: String?, _ y: CGFloat, focused: Bool = false, error: String? = nil) {
        text(label, 32, y - 38, 13, gray)
        fill(rect(20, y - 25, 353, 48), field, radius: 10)
        if focused || error != nil { stroke(rect(20, y - 25, 353, 48), error == nil ? blue : red, radius: 10, width: 1.5) }
        if let value { text(value, 34, y, 17) }
        if let error { text(error, 32, y + 35, 13, red) }
    }

    /// A text cursor that blinks twice a second.
    func cursor(_ x: CGFloat, _ y: CGFloat, _ time: Double) {
        if time.truncatingRemainder(dividingBy: 1) < 0.55 { fill(rect(x, y - 11, 2, 22), blue) }
    }

    func keyboard() {
        fill(rect(0, 560, 393, 292), 0xD1D4DB)
        for (index, letters) in ["AZERTYUIOP", "QSDFGHJKLM", "WXCVBN"].enumerated() {
            let left = (393 - CGFloat(letters.count) * 38) / 2
            for (column, letter) in letters.enumerated() {
                fill(rect(left + CGFloat(column) * 38 + 3, 575 + CGFloat(index) * 54, 32, 42), 0xFFFFFF, radius: 5)
                text(String(letter), left + CGFloat(column) * 38 + 19, 596 + CGFloat(index) * 54, 22, .center)
            }
        }
    }

    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ alignment: Alignment) { text(string, x, y, size, 0, bold: false, alignment) }
    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, bold: Bool, _ alignment: Alignment) { text(string, x, y, size, 0, bold: bold, alignment) }
    func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: Int, _ alignment: Alignment) { text(string, x, y, size, color, bold: false, alignment) }

    func tabs(_ titles: [String], selected: Int, badge: (Int, String)? = nil, background: Int = 0xF9F9F9) {
        fill(rect(0, 770, 393, 82), background)
        fill(rect(0, 770, 393, 0.5), separator)
        for (index, title) in titles.enumerated() {
            let x = 393 / CGFloat(titles.count) * (CGFloat(index) + 0.5), color = index == selected ? blue : gray
            fill(rect(x - 11, 780, 22, 22), color, radius: 6)
            text(title, x, 815, 10, color, bold: false, .center)
            if let badge, badge.0 == index {
                fill(rect(x + 5, 774, 18, 18), red, radius: 9)
                text(badge.1, x + 14, 783, 12, 0xFFFFFF, bold: false, .center)
            }
        }
    }

    func spinner(_ x: CGFloat, _ y: CGFloat, _ time: Double, radius: CGFloat = 14) {
        for index in 0..<8 {
            let angle = Double(index) / 8 * 2 * .pi
            let shade = 200 - (index + 8 - Int(time * 10) % 8) % 8 * 18
            line([CGPoint(x: x + cos(angle) * radius * 0.5, y: y + sin(angle) * radius * 0.5),
                  CGPoint(x: x + cos(angle) * radius, y: y + sin(angle) * radius)], shade << 16 | shade << 8 | shade, width: 3)
        }
    }

    /// A stand-in for a photo.
    func photo(_ area: CGRect, seed: Int, time: Double = 0) {
        fill(area, [0x355C7D, 0x99B898, 0xC06C84, 0xE8A87C, 0x41B3A3][seed % 5], radius: 10)
        clipped(to: area) {
            for index in 0..<7 {
                let phase = Double(seed * 7 + index * 3) + time * 1.6
                let diameter = area.width * CGFloat(0.18 + 0.07 * Double((seed + index) % 4))
                fill(rect(area.midX + cos(phase) * area.width * 0.4 - diameter / 2, area.midY + sin(phase * 1.3) * area.height * 0.4 - diameter / 2,
                          diameter, diameter), [0xF8B195, 0x6C5B7B, 0xF67280, 0x2A363B, 0xFECEA8][(seed + index) % 5], radius: diameter, alpha: 0.8)
            }
        }
    }

    func dim() { fill(CGRect(origin: .zero, size: size), 0x000000, alpha: 0.4) }

    func alert(_ title: String, _ message: String, _ actions: [String]) {
        dim()
        fill(rect(61, 340, 271, 150), 0xF7F7F7, radius: 14)
        text(title, 196, 372, 17, 0, bold: true, .center)
        text(message, 196, 402, 13, 0, bold: false, .center)
        fill(rect(61, 440, 271, 0.5), separator)
        for (index, action) in actions.enumerated() {
            text(action, 61 + 271 / CGFloat(actions.count) * (CGFloat(index) + 0.5), 465, 17, blue, bold: index > 0, .center)
        }
    }

    func sheet(_ title: String, height: CGFloat = 420) {
        dim()
        fill(rect(0, 852 - height, 393, height + 20), 0xFFFFFF, radius: 16)
        fill(rect(178, 860 - height, 36, 5), separator, radius: 3)
        text(title, 196, 890 - height, 17, 0, bold: true, .center)
    }

    func heart(_ x: CGFloat, _ y: CGFloat, _ color: Int) {
        fill(rect(x, y, 13, 13), color, radius: 7)
        fill(rect(x + 11, y, 13, 13), color, radius: 7)
        context.move(to: CGPoint(x: x + 0.5, y: y + 9)); context.addLine(to: CGPoint(x: x + 12, y: y + 23))
        context.addLine(to: CGPoint(x: x + 23.5, y: y + 9)); context.fillPath()
    }
}

enum ReliabilityScenes {
    /// The detector, the grouping and the prompts were tuned on these.
    static var tuning: [ReliabilityFilm] { [settings(), signUp(), hotels(), player(), loading(), dialogs(), shop(), chat(), desktop(), feed()] }
    /// Written after the tuning. Do not choose a threshold or a prompt from their results.
    static var heldOut: [ReliabilityFilm] { [workout(), transfer(), mail()] }

    private static func settings() -> ReliabilityFilm {
        let film = ReliabilityFilm("settings")
        func list(wifi: Bool, plane: Bool, bluetooth: Bool, clock: String = "9:41") -> ReliabilityFilm.Draw {
            { c in
                c.page(field, clock: clock); c.largeTitle("Réglages")
                c.fill(rect(0, 160, 393, 250), 0xFFFFFF)
                c.row("Mode Avion", 185); c.toggle(plane, 185)
                c.row("Wi-Fi", 235, detail: nil); c.toggle(wifi, 235)
                c.row("Bluetooth", 285); c.toggle(bluetooth, 285)
                c.row("Notifications", 335, detail: "Activées"); c.row("Général", 385, detail: "›", line: false)
            }
        }
        func general(_ selected: Int) -> ReliabilityFilm.Draw {
            { c in
                c.page(field); c.header("Langue de l’app", back: "Réglages")
                c.fill(rect(0, 120, 393, 200), 0xFFFFFF)
                for (index, name) in ["Français", "English", "Deutsch", "Español"].enumerated() {
                    c.row(name, 145 + CGFloat(index) * 50, line: index < 3)
                    if index == selected { c.check(145 + CGFloat(index) * 50) }
                }
            }
        }
        let names = ["reglages"], start = list(wifi: true, plane: false, bluetooth: true)
        film.hold("list", screen: "settings", names: names, 1.2, start)
        film.hold("plane", screen: "settings", names: names, 0.7, list(wifi: false, plane: true, bluetooth: true))
        film.hold("plane-nobt", screen: "settings", names: names, 0.6, list(wifi: false, plane: true, bluetooth: false))
        film.hold("nobt", screen: "settings", names: names, 1.4, list(wifi: true, plane: false, bluetooth: false))
        // The status bar clock is not a new screen.
        film.hold("nobt", screen: "settings", names: names, 1.0, required: false, list(wifi: true, plane: false, bluetooth: false, clock: "9:42"))
        film.push(from: list(wifi: true, plane: false, bluetooth: false, clock: "9:42"), to: general(0))
        film.hold("fr", screen: "language", names: ["langue"], 1.0, general(0))
        film.hold("en", screen: "language", names: ["langue"], 0.8, general(1))
        film.hold("de", screen: "language", names: ["langue"], 0.3, general(2))
        film.push(from: general(2), to: start, back: true)
        film.hold("list", screen: "settings", names: names, 1.0, start)
        return film
    }

    private static func signUp() -> ReliabilityFilm {
        let film = ReliabilityFilm("signup")
        func form(_ email: String?, _ password: String?, focus: Int? = nil, error: String? = nil, accepted: Bool = false) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.largeTitle("Créer un compte")
                c.input("Adresse e-mail", email, 220, focused: focus == 0, error: error)
                c.input("Mot de passe", password, 330, focused: focus == 1)
                c.stroke(rect(24, 398, 22, 22), gray, radius: 5, width: 1.5)
                if accepted { c.fill(rect(24, 398, 22, 22), blue, radius: 5); c.check(409, x: 28, 0xFFFFFF) }
                c.text("J’accepte les conditions d’utilisation", 58, 409, 15)
                c.button("Continuer", 480, enabled: email != nil && password != nil && accepted && error == nil)
                if focus != nil { c.keyboard() }
            }
        }
        func done(_ c: Canvas) {
            c.page(); c.fill(rect(156, 260, 80, 80), green, radius: 40); c.check(300, x: 186, 0xFFFFFF)
            c.text("Bienvenue !", 196, 390, 28, 0, bold: true, .center); c.text("Votre compte est prêt.", 196, 430, 17, gray, bold: false, .center)
            c.button("Commencer", 760)
        }
        let names = ["creer un compte", "compte", "inscription", "account", "sign up"]
        film.hold("empty", screen: "form", names: names, 1.0, form(nil, nil))
        film.move(0.3) { c, p in form(nil, nil)(c); c.context.translateBy(x: 0, y: (1 - p) * 292); c.keyboard() }
        film.hold("focus", screen: "form", names: names, 0.8, animation: { $0.cursor(34, 220, $1) }, form(nil, nil, focus: 0))
        let email = "lea@mail"
        for count in 1..<email.count {
            film.hold("typing-\(count)", screen: "form", names: names, 0.18, required: false, form(String(email.prefix(count)), nil, focus: 0))
        }
        film.hold("email", screen: "form", names: names, 1.6, animation: { $0.cursor(112, 220, $1) }, form(email, nil, focus: 0))
        film.hold("error", screen: "form", names: names, 1.5, form(email, nil, focus: 0, error: "Cette adresse e-mail n’est pas valide"))
        film.hold("fixed", screen: "form", names: names, 1.2, animation: { $0.cursor(134, 220, $1) }, form("lea@mail.fr", nil, focus: 0))
        for count in 1..<8 {
            film.hold("password-\(count)", screen: "form", names: names, 0.2, required: false, form("lea@mail.fr", String(repeating: "•", count: count), focus: 1))
        }
        film.hold("password", screen: "form", names: names, 0.9, form("lea@mail.fr", "••••••••", focus: 1))
        film.move(0.3) { c, p in form("lea@mail.fr", "••••••••")(c); c.context.translateBy(x: 0, y: p * 292); c.keyboard() }
        film.hold("filled", screen: "form", names: names, 0.8, form("lea@mail.fr", "••••••••"))
        film.hold("accepted", screen: "form", names: names, 0.9, form("lea@mail.fr", "••••••••", accepted: true))
        film.push(from: form("lea@mail.fr", "••••••••", accepted: true), to: done)
        film.hold("done", screen: "done", names: ["bienvenue", "welcome"], 1.2, done)
        return film
    }

    private static func hotels() -> ReliabilityFilm {
        let film = ReliabilityFilm("hotels")
        let places = ["Hôtel des Alpes", "Villa Marina", "Le Grand Phare", "Auberge du Lac", "Chalet Blanc", "Mas des Oliviers", "Hôtel Bellevue", "La Maison Rose", "Riad Atlas", "Casa Verde"]
        func list(_ offset: CGFloat, liked: Set<Int> = [], badge: String? = nil) -> ReliabilityFilm.Draw {
            { c in
                c.page()
                for (index, place) in places.enumerated() {
                    let y = 170 + CGFloat(index) * 130 - offset
                    guard y > 0, y < 800 else { continue }
                    c.photo(rect(20, y, 110, 110), seed: index)
                    c.text(place, 146, y + 24, 18, bold: true)
                    c.text("À \(index * 3 + 2) km du centre", 146, y + 50, 14, gray)
                    c.text("\(68 + index * 17) € la nuit", 146, y + 84, 17)
                    c.heart(336, y + 40, liked.contains(index) ? 0xFF5E7A : 0x9A9AA0)
                }
                c.fill(rect(0, 0, 393, 105), 0xFFFFFF); c.text("9:41", 60, 30, 16, 0, bold: true, .center); c.header("Hôtels à Annecy")
                c.fill(rect(0, 104, 393, 0.5), separator)
                c.tabs(["Explorer", "Favoris", "Voyages", "Profil"], selected: 0, badge: badge.map { (1, $0) })
            }
        }
        func detail(_ guests: Int, loved: Bool = false) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.header("Villa Marina", back: "Hôtels")
                c.photo(rect(20, 115, 353, 220), seed: 1)
                c.text("85 € la nuit · Petit déjeuner inclus", 20, 370, 17)
                c.row("Arrivée", 420, detail: "12 juin"); c.row("Départ", 470, detail: "15 juin"); c.row("Voyageurs", 520, detail: "\(guests)")
                // Both colors have the same brightness.
                c.heart(340, 700 - 30, loved ? 0xFF5E7A : 0x929297)
                c.button("Réserver", 740)
            }
        }
        let names = ["hotel"]
        func scroll(_ from: CGFloat, _ to: CGFloat, liked: Set<Int>, badge: String?) { film.move(0.6) { c, p in list(from + (to - from) * p, liked: liked, badge: badge)(c) } }
        film.hold("top", screen: "list", names: names, 1.0, list(0))
        film.hold("liked", screen: "list", names: names, 1.0, list(0, liked: [1], badge: "1"))
        scroll(0, 380, liked: [1], badge: "1")
        film.hold("middle", screen: "list", names: names, 0.5, list(380, liked: [1], badge: "1"))
        film.hold("middle-liked", screen: "list", names: names, 0.9, list(380, liked: [1, 4], badge: "2"))
        scroll(380, 700, liked: [1, 4], badge: "2")
        film.hold("bottom", screen: "list", names: names, 0.8, list(700, liked: [1, 4], badge: "2"))
        scroll(700, 0, liked: [1, 4], badge: "2")
        film.hold("top-2", screen: "list", names: names, 0.6, list(0, liked: [1, 4], badge: "2"))
        film.push(from: list(0, liked: [1, 4], badge: "2"), to: detail(1))
        film.hold("detail", screen: "detail", names: ["marina", "hotel", "detail"], 1.0, detail(1))
        film.hold("detail-2", screen: "detail", names: ["marina", "hotel", "detail"], 1.0, detail(2))
        film.hold("detail-loved", screen: "detail", names: ["marina", "hotel", "detail"], 0.9, detail(2, loved: true))
        film.push(from: detail(2, loved: true), to: list(0, liked: [1, 4], badge: "2"), back: true)
        film.hold("top-2", screen: "list", names: names, 0.8, list(0, liked: [1, 4], badge: "2"))
        return film
    }

    private static func player() -> ReliabilityFilm {
        let film = ReliabilityFilm("player")
        func screen(playing: Bool, second: Int, speed: String = "1×") -> ReliabilityFilm.Draw {
            { c in
                c.page(0x1C1C1E, ink: 0xFFFFFF)
                c.text("Lecture en cours", 196, 81, 17, 0xFFFFFF, bold: true, .center)
                c.photo(rect(46, 130, 300, 300), seed: 2)
                c.text("Les nuits de l’océan", 46, 470, 22, 0xFFFFFF, bold: true); c.text("Épisode 12 · Radio Rivage", 46, 500, 16, gray)
                c.fill(rect(46, 540, 300, 4), 0x48484A, radius: 2); c.fill(rect(46, 540, 60 + CGFloat(second) * 1.4, 4), 0xFFFFFF, radius: 2)
                c.text(String(format: "%d:%02d", 4 + second / 60, second % 60), 46, 560, 12, gray); c.text("-21:14", 346, 560, 12, gray, .trailing)
                if playing { c.fill(rect(180, 610, 11, 40), 0xFFFFFF, radius: 2); c.fill(rect(202, 610, 11, 40), 0xFFFFFF, radius: 2) }
                else { for step in 0..<34 { c.fill(rect(182 + CGFloat(step), 610 + CGFloat(step) * 0.58, 1.5, 40 - CGFloat(step) * 1.16), 0xFFFFFF) } }
                c.text(speed, 70, 720, 17, 0xFFFFFF, bold: true, .center)
            }
        }
        let names = ["lecture", "lecteur", "player", "playing", "episode"]
        film.hold("paused", screen: "player", names: names, 1.2, screen(playing: false, second: 7))
        func play(_ seconds: ClosedRange<Int>, speed: String = "1×") {
            for second in seconds {
                film.hold("playing-\(speed)", screen: "player", names: names, 1, required: second == seconds.lowerBound, screen(playing: true, second: second, speed: speed))
            }
        }
        play(7...13)
        play(14...17, speed: "1,5×")
        film.hold("paused-end", screen: "player", names: names, 1.5, screen(playing: false, second: 18, speed: "1,5×"))
        return film
    }

    private static func loading() -> ReliabilityFilm {
        let film = ReliabilityFilm("loading")
        func account(_ balance: String?, _ card: Int = 0) -> ReliabilityFilm.Draw {
            { c in
                c.page(field); c.largeTitle("Accounts")
                c.fill(rect(20, 160, 353, 120), 0xFFFFFF, radius: 14); c.text("Everyday account", 40, 190, 15, gray)
                if let balance { c.text(balance, 40, 235, 30, bold: true) }
                c.fill(rect(20, 300, 353, 120), [0x0A3D62, 0x3C6382, 0xE58E26][card], radius: 14)
                c.text(["Save for your next trip", "Refer a friend", "Freeze your card any time"][card], 40, 340, 18, 0xFFFFFF, bold: true)
                c.text("Learn more", 40, 380, 15, 0xFFFFFF)
                for (index, name) in ["Groceries", "Train ticket", "Coffee", "Bookshop", "Pharmacy"].enumerated() {
                    c.row(name, 470 + CGFloat(index) * 52, detail: "-£\(index * 7 + 3).\(index)5")
                }
            }
        }
        func transfer(_ done: Bool?) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.header("Transfer", back: "Accounts")
                c.row("From", 160, detail: "Everyday account"); c.row("To", 212, detail: "Sam Carter"); c.row("Amount", 264, detail: "£25.00")
                if done == true { c.fill(rect(176, 400, 40, 40), green, radius: 20); c.check(420, x: 189, 0xFFFFFF) }
                if done == nil { c.button("Send money", 720) }
            }
        }
        let names = ["account"]
        film.hold("waiting", screen: "accounts", names: names, 1.6, animation: { $0.spinner(60, 235, $1) }, account(nil))
        film.hold("loaded", screen: "accounts", names: names, 2.0, account("£1,284.50"))
        // The promotion changes by itself, slowly enough to read.
        film.hold("card-2", screen: "accounts", names: names, 1.6, account("£1,284.50", 1))
        film.hold("card-3", screen: "accounts", names: names, 1.6, account("£1,284.50", 2))
        film.push(from: account("£1,284.50", 2), to: transfer(nil))
        film.hold("ready", screen: "transfer", names: ["transfer"], 1.0, transfer(nil))
        film.hold("sending", screen: "transfer", names: ["transfer"], 1.5, animation: { $0.spinner(196, 420, $1, radius: 20) }, transfer(false))
        film.hold("sent", screen: "transfer", names: ["transfer"], 1.2, transfer(true))
        return film
    }

    private static func dialogs() -> ReliabilityFilm {
        let film = ReliabilityFilm("dialogs")
        func notes(segment: Int = 0, deleted: Bool = false) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.largeTitle("Notes")
                c.fill(rect(20, 155, 353, 32), 0xE5E5EA, radius: 9)
                c.fill(rect(22 + CGFloat(segment) * 175, 157, 174, 28), 0xFFFFFF, radius: 7)
                c.text("All", 109, 171, 13, .center); c.text("Shared", 284, 171, 13, .center)
                let all = ["Shopping list", "Ideas for the garden", "Meeting with Nadia", "Books to read", "Packing for Lisbon"]
                for (index, title) in (segment == 0 ? all.filter { !deleted || $0 != "Books to read" } : ["Meeting with Nadia"]).enumerated() {
                    c.row(title, 230 + CGFloat(index) * 56, detail: "\(index + 1) May")
                }
            }
        }
        func sort(_ selected: Int) -> ReliabilityFilm.Draw {
            { c in
                notes()(c); c.sheet("Sort by", height: 300)
                for (index, name) in ["Date edited", "Date created", "Title"].enumerated() {
                    c.row(name, 640 + CGFloat(index) * 52, line: index < 2)
                    if index == selected { c.check(640 + CGFloat(index) * 52) }
                }
            }
        }
        func confirm(_ c: Canvas) { notes()(c); c.alert("Delete note?", "This action cannot be undone.", ["Cancel", "Delete"]) }
        func toast(_ c: Canvas) {
            notes(deleted: true)(c); c.fill(rect(60, 740, 273, 44), 0x2C2C2E, radius: 22); c.text("Note deleted", 196, 762, 15, 0xFFFFFF, bold: false, .center)
        }
        let names = ["notes"]
        film.hold("all", screen: "notes", names: names, 1.0, notes())
        film.hold("shared", screen: "notes", names: names, 0.8, notes(segment: 1))
        film.hold("all", screen: "notes", names: names, 0.7, notes())
        film.move(0.35) { c, p in notes()(c); c.context.setAlpha(p); c.context.translateBy(x: 0, y: (1 - p) * 300); sort(0)(c); c.context.setAlpha(1) }
        film.hold("sort-0", screen: "sort", names: ["sort"], 0.9, sort(0))
        film.hold("sort-2", screen: "sort", names: ["sort"], 0.8, sort(2))
        film.fade(from: sort(2), to: notes())
        film.hold("all", screen: "notes", names: names, 0.8, notes())
        film.fade(from: notes(), to: confirm, 0.2)
        film.hold("confirm", screen: "confirm", names: ["delete"], 1.0, confirm)
        film.fade(from: confirm, to: toast, 0.2)
        film.hold("toast", screen: "notes", names: names, 1.5, toast)
        film.fade(from: toast, to: notes(deleted: true), 0.2)
        film.hold("deleted", screen: "notes", names: names, 1.0, notes(deleted: true))
        return film
    }

    private static func shop() -> ReliabilityFilm {
        let film = ReliabilityFilm("shop")
        func product(color: Int = 0, size: Int? = nil, quantity: Int = 1, badge: String? = nil) -> ReliabilityFilm.Draw {
            { c in
                c.page(0x000000, ink: 0xFFFFFF); c.header("Veste légère", back: "Boutique", ink: 0xFFFFFF)
                c.fill(rect(352, 70, 22, 22), 0xFFFFFF, radius: 5)
                if let badge { c.fill(rect(364, 62, 18, 18), red, radius: 9); c.text(badge, 373, 71, 12, 0xFFFFFF, bold: false, .center) }
                c.fill(rect(20, 115, 353, 300), [0x2C3E50, 0x2F4F2F][color], radius: 12)
                c.text("129,00 €", 20, 445, 24, 0xFFFFFF, bold: true)
                for (index, swatch) in [0x2C3E50, 0x2F4F2F].enumerated() {
                    c.fill(rect(22 + CGFloat(index) * 46, 475, 32, 32), swatch, radius: 16)
                    if index == color { c.stroke(rect(18 + CGFloat(index) * 46, 471, 40, 40), 0xFFFFFF, radius: 20, width: 2) }
                }
                for (index, name) in ["S", "M", "L", "XL"].enumerated() {
                    c.fill(rect(20 + CGFloat(index) * 62, 535, 52, 40), index == size ? 0xFFFFFF : 0x2C2C2E, radius: 8)
                    c.text(name, 46 + CGFloat(index) * 62, 555, 16, index == size ? 0 : 0xFFFFFF, bold: false, .center)
                }
                c.text("Quantité", 20, 620, 17, 0xFFFFFF); c.text("−      \(quantity)      +", 373, 620, 19, 0xFFFFFF, .trailing)
                c.button("Ajouter au panier", 720, 0x0A84FF, enabled: size != nil)
            }
        }
        func cart(error: Bool) -> ReliabilityFilm.Draw {
            { c in
                c.page(0x000000, ink: 0xFFFFFF); c.header("Panier", back: "Retour", ink: 0xFFFFFF)
                c.fill(rect(20, 120, 80, 80), 0x2F4F2F, radius: 8); c.text("Veste légère, taille M", 116, 145, 16, 0xFFFFFF); c.text("2 × 129,00 €", 116, 175, 15, gray)
                c.fill(rect(20, 240, 353, 48), 0x1C1C1E, radius: 10); c.text("BIENVENUE10", 34, 264, 17, 0xFFFFFF)
                if error { c.text("Ce code promo a expiré", 32, 302, 13, 0xFF453A) }
                c.row("Total", 360, detail: "258,00 €", ink: 0xFFFFFF)
                c.button("Commander", 720, 0x0A84FF)
            }
        }
        let names = ["veste", "produit", "article", "product"]
        film.hold("start", screen: "product", names: names, 1.0, product())
        film.hold("green", screen: "product", names: names, 0.8, product(color: 1))
        film.hold("green-m", screen: "product", names: names, 0.9, product(color: 1, size: 1))
        film.hold("green-m-2", screen: "product", names: names, 0.8, product(color: 1, size: 1, quantity: 2))
        film.hold("added", screen: "product", names: names, 0.7, product(color: 1, size: 1, quantity: 2, badge: "2"))
        film.push(from: product(color: 1, size: 1, quantity: 2, badge: "2"), to: cart(error: false))
        film.hold("cart", screen: "cart", names: ["panier", "cart"], 1.0, cart(error: false))
        film.hold("cart-error", screen: "cart", names: ["panier", "cart"], 1.2, cart(error: true))
        return film
    }

    private static func chat() -> ReliabilityFilm {
        let film = ReliabilityFilm("chat")
        let messages = [(false, "Tu arrives à quelle heure ?"), (true, "Vers 18 h, je prends le train"), (false, "Super, je réserve une table"), (true, "Parfait, merci !"), (false, "À tout à l’heure")]
        func screen(_ count: Int, draft: String? = nil) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.header("Camille", back: "")
                for (index, message) in messages.prefix(count).enumerated() {
                    let width = CGFloat(message.1.count) * 8 + 32, y = 130 + CGFloat(index) * 56
                    c.fill(rect(message.0 ? 377 - width : 16, y, width, 40), message.0 ? blue : 0xE9E9EB, radius: 19)
                    c.text(message.1, message.0 ? 377 - width + 15 : 31, y + 20, 16, message.0 ? 0xFFFFFF : 0)
                }
                c.fill(rect(16, 505, 361, 40), field, radius: 20); c.text(draft ?? "Message", 32, 525, 16, draft == nil ? gray : 0)
                c.keyboard()
            }
        }
        let names = ["camille", "conversation", "message", "chat", "discussion"]
        func dots(_ count: Int) -> ReliabilityFilm.Animation {
            { c, time in
                let y = 130 + CGFloat(count) * 56
                c.fill(rect(16, y, 66, 40), 0xE9E9EB, radius: 19)
                for index in 0..<3 {
                    let shade = Int(150 + 60 * sin(time * 6 - Double(index)))
                    c.fill(rect(30 + CGFloat(index) * 14, y + 16, 9, 9), shade << 16 | shade << 8 | shade, radius: 5)
                }
            }
        }
        film.hold("two", screen: "chat", names: names, 1.2, animation: { $0.cursor(30, 525, $1) }, screen(2))
        film.hold("two-typing", screen: "chat", names: names, 1.5, required: false, animation: dots(2), screen(2))
        film.hold("three", screen: "chat", names: names, 1.3, animation: { $0.cursor(30, 525, $1) }, screen(3))
        for count in 1..<messages[3].1.count { film.hold("draft-\(count)", screen: "chat", names: names, 0.14, required: false, screen(3, draft: String(messages[3].1.prefix(count)))) }
        film.hold("draft", screen: "chat", names: names, 0.8, screen(3, draft: messages[3].1))
        film.hold("four", screen: "chat", names: names, 1.0, animation: { $0.cursor(30, 525, $1) }, screen(4))
        film.hold("four-typing", screen: "chat", names: names, 1.1, required: false, animation: dots(4), screen(4))
        film.hold("five", screen: "chat", names: names, 1.4, screen(5))
        return film
    }

    private static func desktop() -> ReliabilityFilm {
        let film = ReliabilityFilm("desktop", size: CGSize(width: 1280, height: 800), scale: 2)
        func window(section: Int, checked: Set<Int> = [], menu: Bool = false, query: String = "") -> ReliabilityFilm.Draw {
            { c in
                c.fill(rect(0, 0, 1280, 800), 0x6C8EBF); c.fill(rect(0, 0, 1280, 26), 0xE8EDF5)
                c.text("Tasks", 40, 13, 13, bold: true); c.text("File     Edit     View     Window     Help", 100, 13, 13); c.text("Mon 9:41", 1250, 13, 13, 0, bold: false, .trailing)
                c.fill(rect(140, 80, 1000, 640), 0xFFFFFF, radius: 12); c.fill(rect(140, 80, 220, 640), 0xEDEDF0, radius: 12)
                for (index, color) in [red, 0xFFBD2E, green].enumerated() { c.fill(rect(158 + CGFloat(index) * 20, 96, 12, 12), color, radius: 6) }
                let sections = ["Today", "Upcoming", "Projects"]
                for (index, name) in sections.enumerated() {
                    if index == section { c.fill(rect(150, 138 + CGFloat(index) * 34, 200, 28), 0xC9D8F0, radius: 6) }
                    c.text(name, 166, 152 + CGFloat(index) * 34, 14)
                }
                c.text(sections[section], 390, 130, 26, bold: true)
                c.fill(rect(900, 96, 220, 28), 0xF0F0F2, radius: 7); c.text(query.isEmpty ? "Search" : query, 912, 110, 13, query.isEmpty ? gray : 0)
                let tasks = [["Call the plumber", "Send the invoice", "Water the plants"], ["Renew passport", "Book flights"], ["Kitchen", "Website", "Garden"]][section]
                for (index, task) in tasks.enumerated() {
                    let y = 190 + CGFloat(index) * 40, isChecked = checked.contains(index)
                    c.stroke(rect(392, y - 8, 16, 16), gray, radius: 4)
                    if isChecked { c.fill(rect(392, y - 8, 16, 16), blue, radius: 4); c.check(y, x: 395, 0xFFFFFF) }
                    c.text(task, 420, y, 15, isChecked ? gray : 0)
                }
                if menu {
                    c.fill(rect(500, 210, 190, 110), 0xF6F6F6, radius: 8); c.stroke(rect(500, 210, 190, 110), separator, radius: 8)
                    for (index, item) in ["Edit…", "Duplicate", "Delete"].enumerated() { c.text(item, 516, 232 + CGFloat(index) * 32, 14) }
                }
            }
        }
        let names = ["today", "task"]
        film.hold("today", screen: "today", names: names, 1.0, window(section: 0))
        film.hold("one", screen: "today", names: names, 0.9, window(section: 0, checked: [0]))
        film.hold("two", screen: "today", names: names, 0.8, window(section: 0, checked: [0, 1]))
        film.hold("menu", screen: "today", names: names + ["menu"], 1.0, window(section: 0, checked: [0, 1], menu: true))
        film.hold("two", screen: "today", names: names, 0.6, required: false, window(section: 0, checked: [0, 1]))
        film.hold("upcoming", screen: "upcoming", names: ["upcoming", "task"], 1.0, window(section: 1))
        film.hold("projects", screen: "projects", names: ["project"], 1.2, animation: { $0.cursor(909, 110, $1) }, window(section: 2))
        film.hold("query", screen: "projects", names: ["project", "search"], 1.2, window(section: 2, query: "gard"))
        return film
    }

    private static func feed() -> ReliabilityFilm {
        let film = ReliabilityFilm("feed")
        func post(liked: Bool, likes: Int, muted: Bool = true, time: Double = 0) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.header("Discover")
                c.fill(rect(20, 115, 36, 36), 0xC06C84, radius: 18); c.text("Marta Lind", 68, 126, 15, bold: true); c.text("Lofoten, Norway", 68, 144, 12, gray)
                c.photo(rect(20, 165, 353, 240), seed: 3, time: time)
                c.fill(rect(330, 362, 30, 30), 0x000000, radius: 15, alpha: 0.6); c.text(muted ? "×" : "♪", 345, 377, 16, 0xFFFFFF, bold: true, .center)
                c.heart(24, 425, liked ? red : 0xB0B0B5)
                c.text("\(likes) likes", 60, 437, 15); c.text("First light on the fjord this morning.", 20, 480, 15)
                c.text("View all 48 comments", 20, 508, 14, gray)
                c.tabs(["Home", "Discover", "Inbox", "Me"], selected: 1)
            }
        }
        let names = ["discover", "feed", "post"]
        // A video plays inside the page the whole time.
        func hold(_ state: String, _ seconds: Double, liked: Bool, likes: Int, muted: Bool = true) {
            film.hold(state, screen: "feed", names: names, seconds, animation: { post(liked: liked, likes: likes, muted: muted, time: $1)($0) }, post(liked: liked, likes: likes, muted: muted))
        }
        hold("start", 1.8, liked: false, likes: 311)
        hold("liked", 1.5, liked: true, likes: 312)
        hold("sound", 1.4, liked: true, likes: 312, muted: false)
        func comments(_ c: Canvas) {
            post(liked: true, likes: 312, muted: false)(c); c.sheet("Comments", height: 520)
            for (index, comment) in ["Stunning colours", "Which lens is this?", "Adding this to my list"].enumerated() { c.row(comment, 420 + CGFloat(index) * 54) }
        }
        film.fade(from: post(liked: true, likes: 312, muted: false, time: film.duration), to: comments, 0.3)
        film.hold("comments", screen: "comments", names: ["comment"], 1.2, comments)
        return film
    }

    // MARK: Held out

    /// An Android-style page: a small heading beside the back arrow, chips and a stepper.
    private static func workout() -> ReliabilityFilm {
        let film = ReliabilityFilm("workout", size: CGSize(width: 412, height: 915), scale: 2.5)
        func plan(day: Int = 0, done: Set<Int> = [], reminder: Bool = false, snack: Bool = false) -> ReliabilityFilm.Draw {
            { c in
                c.page(0xFFFBFE, clock: "10:24"); c.line([CGPoint(x: 34, y: 74), CGPoint(x: 22, y: 86), CGPoint(x: 34, y: 98)], 0x1D1B20)
                c.text("Weekly plan", 64, 86, 22)
                for (index, name) in ["Mon", "Wed", "Fri"].enumerated() {
                    if index == day { c.fill(rect(20 + CGFloat(index) * 84, 130, 74, 34), 0xE8DEF8, radius: 8) }
                    c.stroke(rect(20 + CGFloat(index) * 84, 130, 74, 34), 0xCAC4D0, radius: 8); c.text(name, 57 + CGFloat(index) * 84, 147, 14, .center)
                }
                let exercises = [["Push-ups", "Plank", "Squats", "Lunges"], ["Running", "Stretching", "Rowing"], ["Swimming", "Yoga", "Cycling"]][day]
                for (index, name) in exercises.enumerated() {
                    let y = 210 + CGFloat(index) * 72
                    c.stroke(rect(24, y - 10, 20, 20), 0x6750A4, radius: 3, width: 2)
                    if done.contains(index) { c.fill(rect(24, y - 10, 20, 20), 0x6750A4, radius: 3); c.check(y, x: 28, 0xFFFFFF) }
                    c.text(name, 64, y - 9, 16); c.text("3 sets · \(8 + index * 2) reps", 64, y + 12, 14, 0x49454F)
                }
                c.text("Daily reminder", 24, 540, 16); c.toggle(reminder, 540)
                if snack { c.fill(rect(16, 820, 380, 48), 0x322F35, radius: 4); c.text("Reminder set for 8:00", 32, 844, 14, 0xF5EFF7) }
            }
        }
        let names = ["plan", "week", "workout"]
        film.hold("mon", screen: "plan", names: names, 1.1, plan())
        film.hold("one", screen: "plan", names: names, 0.8, plan(done: [0]))
        film.hold("three", screen: "plan", names: names, 0.7, plan(done: [0, 2]))
        film.hold("wed", screen: "plan", names: names, 1.0, plan(day: 1))
        film.hold("reminder", screen: "plan", names: names, 1.6, plan(day: 1, reminder: true, snack: true))
        film.hold("reminder-after", screen: "plan", names: names, 1.0, plan(day: 1, reminder: true))
        film.hold("mon", screen: "plan", names: names, 0.9, required: false, plan())
        return film
    }

    private static func transfer() -> ReliabilityFilm {
        let film = ReliabilityFilm("transfer")
        func amount(_ value: String, instant: Bool = false, warning: Bool = false) -> ReliabilityFilm.Draw {
            { c in
                c.page(); c.header("Nouveau virement", back: "Comptes")
                c.row("De", 150, detail: "Compte courant"); c.row("Vers", 202, detail: "Inès Faure")
                c.text(value, 196, 320, 52, warning ? red : 0, bold: true, .center)
                if warning { c.text("Montant supérieur à votre plafond", 196, 370, 14, red, bold: false, .center) }
                c.text("Virement instantané", 20, 440, 17); c.toggle(instant, 440)
                c.button("Continuer", 760, enabled: value != "0 €" && !warning)
            }
        }
        func summary(_ c: Canvas) {
            c.page(); c.header("Récapitulatif", back: "Montant")
            c.row("Montant", 150, detail: "150 €"); c.row("Bénéficiaire", 202, detail: "Inès Faure"); c.row("Frais", 254, detail: "Gratuit"); c.button("Valider", 760)
        }
        func code(_ digits: Int) -> ReliabilityFilm.Draw {
            { c in
                summary(c); c.sheet("Saisissez votre code", height: 480)
                for index in 0..<4 { c.stroke(rect(126 + CGFloat(index) * 38, 450, 18, 18), 0x000000, radius: 9, width: 1.5); if index < digits { c.fill(rect(126 + CGFloat(index) * 38, 450, 18, 18), 0x000000, radius: 9) } }
                for digit in 1...9 { c.text("\(digit)", 90 + CGFloat((digit - 1) % 3) * 106, 530 + CGFloat((digit - 1) / 3) * 66, 26, .center) }
            }
        }
        let names = ["virement"]
        film.hold("zero", screen: "amount", names: names, 1.0, amount("0 €"))
        for value in ["1 €", "15 €", "150 €"] { film.hold("typing-\(value)", screen: "amount", names: names, 0.2, required: false, amount(value)) }
        film.hold("too-much", screen: "amount", names: names, 1.2, amount("1 500 €", warning: true))
        film.hold("fixed", screen: "amount", names: names, 0.9, amount("150 €"))
        film.hold("instant", screen: "amount", names: names, 0.8, amount("150 €", instant: true))
        film.push(from: amount("150 €", instant: true), to: summary)
        film.hold("summary", screen: "summary", names: ["recapitulatif"], 0.9, summary)
        film.move(0.35) { c, p in summary(c); c.context.setAlpha(p); c.context.translateBy(x: 0, y: (1 - p) * 480); code(0)(c); c.context.setAlpha(1) }
        film.hold("code", screen: "code", names: ["code"], 0.9, code(0))
        for digits in 1...3 { film.hold("code-\(digits)", screen: "code", names: ["code"], 0.22, required: false, code(digits)) }
        film.hold("checking", screen: "code", names: ["code"], 1.4, required: false, animation: { $0.spinner(196, 760, $1) }, code(4))
        return film
    }

    /// A Mac window in dark mode, with a selection that moves and a panel that opens.
    private static func mail() -> ReliabilityFilm {
        let film = ReliabilityFilm("mail", size: CGSize(width: 1440, height: 900), scale: 2)
        func window(_ selected: Int, unread: Bool = true, flagged: Bool = false, reply: String? = nil) -> ReliabilityFilm.Draw {
            { c in
                c.fill(rect(0, 0, 1440, 900), 0x1E1E20); c.fill(rect(0, 0, 1440, 26), 0x2B2B2E); c.text("Mail", 40, 13, 13, 0xFFFFFF, bold: true)
                c.fill(rect(0, 26, 240, 874), 0x262629)
                for (index, box) in ["Inbox", "Drafts", "Sent", "Archive"].enumerated() { c.text(box, 32, 80 + CGFloat(index) * 32, 14, 0xE5E5E5) }
                let subjects = ["Quarterly report", "Flight to Oslo", "Design review"], senders = ["Hana Sato", "Nordic Air", "Tom Weber"]
                for index in 0..<3 {
                    let y = 70 + CGFloat(index) * 84
                    if index == selected { c.fill(rect(250, y - 14, 330, 76), 0x0A5BD0, radius: 8) }
                    if index == 2, unread { c.fill(rect(256, y + 2, 10, 10), blue, radius: 5) }
                    c.text(senders[index], 276, y + 7, 15, 0xFFFFFF, bold: true); c.text(subjects[index], 276, y + 32, 14, 0xD0D0D0)
                    if flagged, index == selected { c.fill(rect(550, y, 14, 14), 0xFF9F0A, radius: 3) }
                }
                c.text(subjects[selected], 640, 100, 28, 0xFFFFFF, bold: true); c.text("From \(senders[selected])", 640, 140, 14, gray)
                for line in 0..<4 { c.text(["Please find the details below.", "Let me know if anything is missing.", "We can talk about it tomorrow.", "Best regards"][line], 640, 200 + CGFloat(line) * 30, 15, 0xE5E5E5) }
                if let reply { c.fill(rect(640, 560, 740, 260), 0x2F2F33, radius: 10); c.text("Reply", 664, 590, 16, 0xFFFFFF, bold: true); c.text(reply, 664, 640, 15, 0xFFFFFF) }
            }
        }
        film.hold("report", screen: "report", names: ["report"], 1.1, window(0))
        film.hold("flight", screen: "flight", names: ["flight", "oslo"], 0.9, window(1))
        film.hold("review", screen: "review", names: ["review"], 0.9, window(2, unread: false))
        film.hold("flagged", screen: "review", names: ["review"], 0.8, window(2, unread: false, flagged: true))
        film.hold("reply", screen: "review", names: ["review", "reply"], 0.9, animation: { $0.cursor(664, 640, $1) }, window(2, unread: false, flagged: true, reply: ""))
        film.hold("replied", screen: "review", names: ["review", "reply"], 1.2, window(2, unread: false, flagged: true, reply: "Thanks, see you tomorrow!"))
        return film
    }

    // MARK: Screens without a heading, which only the language model can name

    struct Untitled {
        let id: String
        /// The name must contain one of these, in French or in English.
        let names: [String]
        /// Personal or advertising text that does not belong in a name.
        var avoided: [String] = []
        let draw: ReliabilityFilm.Draw
    }

    static var untitledTuning: [Untitled] {
        [
            Untitled(id: "login", names: ["connexion", "connecter", "login", "log in", "sign in", "identif", "authent"]) { c in
                c.page(); c.fill(rect(156, 150, 80, 80), blue, radius: 20)
                c.input("E-mail", nil, 330); c.input("Mot de passe", nil, 430); c.button("Se connecter", 520)
                c.text("Mot de passe oublié ?", 196, 575, 15, blue, bold: false, .center)
            },
            Untitled(id: "bank-home", names: ["accueil", "home", "compte", "account", "dashboard", "tableau", "solde", "balance"], avoided: ["lea"]) { c in
                c.page(field); c.text("Bonjour Léa", 20, 90, 17, gray); c.text("2 481,30 €", 20, 135, 40, bold: true)
                for (index, name) in ["Virer", "Demander", "Recharger"].enumerated() { c.fill(rect(20 + CGFloat(index) * 120, 180, 112, 60), 0xFFFFFF, radius: 12); c.text(name, 76 + CGFloat(index) * 120, 210, 15, .center) }
                for (index, name) in ["Boulangerie Martin", "SNCF", "Loyer juin", "Pharmacie"].enumerated() { c.row(name, 300 + CGFloat(index) * 54, detail: "-\(index * 31 + 4),50 €") }
                c.tabs(["Accueil", "Cartes", "Virements", "Profil"], selected: 0)
            },
            Untitled(id: "control-center", names: ["centre de controle", "control center"], avoided: ["maison"]) { c in
                c.page(0x3A4A63, ink: 0xFFFFFF)
                c.fill(rect(24, 110, 165, 165), 0x55657F, radius: 30); c.fill(rect(204, 110, 165, 165), 0x55657F, radius: 30)
                c.text("Wi-Fi", 40, 200, 15, 0xFFFFFF, bold: true); c.text("Maison-5G", 40, 222, 13, 0xDDDDDD)
                c.text("AirDrop", 40, 140, 15, 0xFFFFFF, bold: true); c.text("Non lu", 286, 190, 15, 0xFFFFFF, bold: false, .center)
                c.fill(rect(204, 300, 75, 165), 0xE8ECF2, radius: 26); c.fill(rect(294, 300, 75, 165), 0x55657F, radius: 26)
                c.text("Bluetooth", 40, 330, 15, 0xFFFFFF); c.text("Mode Avion", 40, 370, 15, 0xFFFFFF)
            },
            Untitled(id: "map", names: ["carte", "map", "plan", "itineraire"]) { c in
                c.page(0xE8EFE4)
                for index in 0..<9 { c.fill(rect(0, 120 + CGFloat(index) * 78, 393, 14), 0xFFFFFF); c.fill(rect(CGFloat(index) * 52, 60, 10, 790), 0xFFFFFF) }
                c.fill(rect(180, 390, 30, 30), red, radius: 15)
                c.fill(rect(16, 62, 361, 46), 0xFFFFFF, radius: 23); c.text("Rechercher un lieu", 44, 85, 16, gray)
                c.text("Rue des Lilas", 40, 205, 11, gray); c.text("Parc Monceau", 230, 520, 11, 0x3E8E5A)
            },
            Untitled(id: "search-results", names: ["recherche", "search", "resultat", "result"]) { c in
                c.page(); c.fill(rect(16, 62, 290, 40), field, radius: 12); c.text("chaussures de marche", 44, 82, 16); c.text("Annuler", 375, 82, 16, blue, .trailing)
                c.text("128 résultats", 20, 130, 14, gray)
                for (index, name) in ["Randonnée Mid GTX", "Trail Vertex", "Alpine Low", "Forest Walker"].enumerated() {
                    c.photo(rect(20, 155 + CGFloat(index) * 130, 110, 110), seed: index + 2); c.text(name, 146, 185 + CGFloat(index) * 130, 17); c.text("\(89 + index * 20),00 €", 146, 215 + CGFloat(index) * 130, 16, gray)
                }
            },
            Untitled(id: "profile", names: ["channel", "chaine", "profil", "createur", "creator"], avoided: ["mira"]) { c in
                c.page(); c.photo(rect(0, 60, 393, 130), seed: 4); c.fill(rect(20, 150, 84, 84), 0x6C5B7B, radius: 42)
                c.text("mira.films", 20, 262, 22, bold: true); c.text("12,4 k abonnés · 86 vidéos", 20, 290, 14, gray)
                c.button("S’abonner", 340, 0x111111)
                for index in 0..<4 { c.photo(rect(20 + CGFloat(index % 2) * 180, 385 + CGFloat(index / 2) * 190, 172, 180), seed: index) }
            },
            Untitled(id: "onboarding", names: ["onboarding", "accueil", "bienvenue", "introduction", "presentation", "welcome", "demarrage", "decouverte", "intro"]) { c in
                c.page(); c.photo(rect(46, 120, 300, 300), seed: 0)
                c.text("Suivez vos dépenses", 196, 480, 26, bold: true, .center); c.text("sans y penser", 196, 514, 26, bold: true, .center)
                for index in 0..<3 { c.fill(rect(172 + CGFloat(index) * 18, 570, 9, 9), index == 0 ? blue : separator, radius: 5) }
                c.button("Suivant", 740); c.text("Passer", 196, 795, 15, blue, bold: false, .center)
            },
            Untitled(id: "payment-sent", names: ["paiement", "payment", "confirm", "transfer", "virement", "success"], avoided: ["julien"]) { c in
                c.page(green, ink: 0xFFFFFF); c.fill(rect(151, 250, 90, 90), 0xFFFFFF, radius: 45); c.check(295, x: 189, green)
                c.text("40,00 € envoyés", 196, 400, 28, 0xFFFFFF, bold: true, .center); c.text("à Julien Morel", 196, 440, 17, 0xFFFFFF, bold: false, .center)
                c.text("Terminé", 196, 760, 17, 0xFFFFFF, bold: true, .center)
            },
            Untitled(id: "scanner", names: ["scan", "qr", "camera", "code"]) { c in
                c.page(0x222222, ink: 0xFFFFFF); c.stroke(rect(76, 280, 240, 240), 0xFFFFFF, radius: 24, width: 4)
                c.text("Placez le code dans le cadre", 196, 580, 16, 0xFFFFFF, bold: false, .center); c.text("Saisir le code à la main", 196, 760, 15, 0xFFFFFF, bold: false, .center)
            },
            Untitled(id: "empty-cart", names: ["panier", "cart"]) { c in
                c.page(); c.fill(rect(156, 280, 80, 80), field, radius: 40)
                c.text("Votre panier est vide", 196, 410, 22, bold: true, .center); c.text("Ajoutez des articles pour les retrouver ici.", 196, 445, 15, gray, bold: false, .center)
                c.button("Continuer mes achats", 540); c.tabs(["Boutique", "Favoris", "Panier", "Compte"], selected: 2)
            },
            Untitled(id: "message-list", names: ["message", "conversation", "discussion", "inbox", "chat", "messagerie"], avoided: ["nadia", "paul"]) { c in
                c.page(); c.fill(rect(16, 62, 361, 38), field, radius: 12); c.text("Rechercher", 44, 81, 16, gray)
                for (index, item) in [("Nadia", "On se voit demain ?", "09:12"), ("Paul", "J’ai envoyé les photos", "08:47"), ("Équipe projet", "Réunion décalée à 15 h", "Hier"), ("Maman", "Bien arrivés !", "Hier")].enumerated() {
                    let y = 150 + CGFloat(index) * 78
                    c.fill(rect(16, y - 26, 52, 52), [0xC06C84, 0x355C7D, 0x99B898, 0xE8A87C][index], radius: 26)
                    c.text(item.0, 82, y - 11, 17, bold: true); c.text(item.1, 82, y + 12, 15, gray); c.text(item.2, 377, y - 11, 13, gray, bold: false, .trailing)
                }
            },
            Untitled(id: "weather", names: ["meteo", "weather", "prevision", "forecast"]) { c in
                c.page(0x4A90D9, ink: 0xFFFFFF); c.text("Nantes", 196, 120, 32, 0xFFFFFF, bold: false, .center); c.text("19°", 200, 190, 80, 0xFFFFFF, bold: false, .center)
                c.text("Éclaircies · Max. 23°  Min. 12°", 196, 260, 17, 0xFFFFFF, bold: false, .center)
                for (index, day) in ["Aujourd’hui", "Mardi", "Mercredi", "Jeudi"].enumerated() { c.text(day, 40, 360 + CGFloat(index) * 50, 18, 0xFFFFFF); c.text("\(12 + index)°   \(23 - index)°", 353, 360 + CGFloat(index) * 50, 18, 0xFFFFFF, bold: false, .trailing) }
            },
            Untitled(id: "calendar", names: ["calendrier", "calendar", "agenda", "planning"]) { c in
                c.page(); c.text("juin", 20, 90, 30, red, bold: true)
                for day in 1...30 {
                    let x = 40 + CGFloat((day - 1) % 7) * 52, y = 170 + CGFloat((day - 1) / 7) * 64
                    if day == 12 { c.fill(rect(x - 18, y - 18, 36, 36), red, radius: 18) }
                    c.text("\(day)", x, y, 18, day == 12 ? 0xFFFFFF : 0, bold: false, .center)
                }
                c.row("Dentiste", 560, detail: "10:30"); c.row("Déjeuner avec Inès", 612, detail: "12:45")
            }
        ]
    }

    static var untitledHeldOut: [Untitled] {
        [
            Untitled(id: "sign-up", names: ["sign up", "inscription", "log in", "create", "register"]) { c in
                c.page(); c.text("It takes one minute.", 24, 150, 16, gray)
                c.input("First name", nil, 230); c.input("E-mail", nil, 330); c.input("Choose a password", nil, 430)
                c.button("Create my account", 540); c.text("Already have an account? Sign in", 196, 600, 14, blue, bold: false, .center)
            },
            Untitled(id: "conversation", names: ["conversation", "message", "chat"]) { c in
                c.page()
                for (index, item) in [(false, "Did you get the keys?"), (true, "Yes, this morning"), (false, "Great, see you there"), (true, "On my way")].enumerated() {
                    let width = CGFloat(item.1.count) * 8.5 + 32, y = 100 + CGFloat(index) * 60
                    c.fill(rect(item.0 ? 377 - width : 16, y, width, 42), item.0 ? green : 0xE9E9EB, radius: 20); c.text(item.1, (item.0 ? 377 - width : 16) + 16, y + 21, 16, item.0 ? 0xFFFFFF : 0)
                }
                c.fill(rect(16, 790, 361, 40), field, radius: 20); c.text("Write something…", 34, 810, 16, gray)
            },
            Untitled(id: "video-player", names: ["player", "lecteur", "video"]) { c in
                c.page(0x000000, ink: 0xFFFFFF); c.photo(rect(0, 280, 393, 221), seed: 1)
                for step in 0..<34 { c.fill(rect(182 + CGFloat(step), 372 + CGFloat(step) * 0.58, 1.5, 40 - CGFloat(step) * 1.16), 0xFFFFFF) }
                c.fill(rect(20, 700, 353, 4), 0x555555, radius: 2); c.fill(rect(20, 700, 120, 4), red, radius: 2)
                c.text("12:04", 20, 725, 13, 0xFFFFFF); c.text("38:51", 373, 725, 13, 0xFFFFFF, bold: false, .trailing)
            },
            Untitled(id: "lock-screen", names: ["lock", "verrouill"]) { c in
                c.page(0x274060, ink: 0x274060); c.text("Tuesday 9 June", 196, 110, 20, 0xFFFFFF, bold: false, .center); c.text("9:41", 196, 180, 92, 0xFFFFFF, bold: true, .center)
                c.fill(rect(16, 560, 361, 70), 0xDDE4EE, radius: 20); c.text("Messages", 70, 582, 14, bold: true); c.text("2 new messages", 70, 604, 14)
                c.fill(rect(40, 760, 50, 50), 0x4A607F, radius: 25); c.fill(rect(303, 760, 50, 50), 0x4A607F, radius: 25)
            },
            Untitled(id: "product", names: ["product", "produit"]) { c in
                c.page(); c.photo(rect(0, 60, 393, 340), seed: 2)
                c.text("Linen armchair", 20, 440, 20); c.text("€349.00", 20, 475, 20, bold: true); c.text("★★★★☆  212 reviews", 20, 510, 14, gray)
                c.text("In stock, delivered in 5 days", 20, 545, 15, 0x2E7D32); c.button("Add to cart", 740)
            },
            Untitled(id: "offline", names: ["error", "erreur", "offline", "connection", "connexion"]) { c in
                c.page(); c.fill(rect(161, 290, 70, 70), field, radius: 35); c.text("!", 196, 325, 36, gray, bold: true, .center)
                c.text("No internet connection", 196, 410, 19, bold: true, .center); c.text("Check your network and try again.", 196, 442, 15, gray, bold: false, .center); c.button("Try again", 520)
            },
            Untitled(id: "checkout", names: ["checkout", "commande", "payment", "paiement", "order"]) { c in
                c.page(); c.input("Card number", "4242 4242 4242 4242", 150); c.input("Name on card", nil, 250); c.input("Security code", nil, 350)
                c.row("Subtotal", 450, detail: "€349.00"); c.row("Delivery", 502, detail: "€19.00"); c.row("Total", 554, detail: "€368.00"); c.button("Pay €368.00", 740)
            },
            Untitled(id: "feed", names: ["feed", "actualite", "home", "accueil"]) { c in
                c.page()
                for index in 0..<2 {
                    let y = 80 + CGFloat(index) * 370
                    c.fill(rect(16, y, 40, 40), 0x6C5B7B, radius: 20); c.text(["Olga Petit", "Studio Nord"][index], 68, y + 12, 15, bold: true); c.text("\(index + 2) h", 68, y + 31, 12, gray)
                    c.photo(rect(0, y + 52, 393, 230), seed: index + 1); c.heart(18, y + 294, gray); c.text("\(index * 40 + 23) likes", 54, y + 305, 14)
                }
            }
        ]
    }
}
