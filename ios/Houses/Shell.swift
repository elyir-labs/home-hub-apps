// SPDX-License-Identifier: Apache-2.0
/*
 What the shell owes the Houses app (docs/apps.md in the hub's repository, "What the shell owes the page"):
 where it opens, what it says about the store it came from, and which links leave for the system browser.
 Kept free of UIKit so the rules can be tested on their own.
 */
import Foundation

enum Shell {
    static let houses = URL(string: "https://houses.elyir.app/")!

    /// The address the app opens. StoreKit names the storefront in three letters; the page wants two, and a
    /// storefront it cannot read counts as not the US (design/store-app/, C), so an unknown one is left off.
    /// `open` is the house a tap on the widget asked for.
    static func start(at base: URL = houses, storefront: String?, open: String? = nil) -> URL {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        var query = parts.queryItems ?? []
        query.append(URLQueryItem(name: "shell", value: "ios"))
        if let store = storefront.flatMap(twoLetters) { query.append(URLQueryItem(name: "store", value: store)) }
        if let open, HouseLink.isID(open) { query.append(URLQueryItem(name: "open", value: open)) }
        parts.queryItems = query
        return parts.url!
    }

    /// Whether a message about the houses came from the Houses app itself: its main frame, on its own host. A house
    /// framed inside it, or a page it navigated to, is never believed.
    static func trusts(mainFrame: Bool, host: String?, home: URL = houses) -> Bool {
        mainFrame && host != nil && host?.lowercased() == home.host?.lowercased()
    }

    /// Only the storefronts the page treats differently need to be told apart; every other one is simply not the US.
    static func twoLetters(_ storefront: String) -> String? {
        let code = storefront.uppercased()
        if code.count == 2 { return code }
        return ["USA": "US"][code]
    }

    /// What this phone has for signing in: faceid, touchid, opticid or none, and whether it is set up.
    struct Unlock: Equatable { let kind: String; let ready: Bool }

    /// The Elyir account's page names a phone's unlock only when the app tells it, because a browser never says
    /// (the hub's design/sign-in-unlock/, A). Every link to it leaves for the browser carrying ?unlock=&unlock_ready=.
    static let accounts: Set<String> = ["account.elyir.com"]

    static func outside(_ url: URL, unlock: Unlock?) -> URL {
        guard let unlock, let host = url.host?.lowercased(), accounts.contains(host),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        var query = (parts.queryItems ?? []).filter { $0.name != "unlock" && $0.name != "unlock_ready" }
        query.append(URLQueryItem(name: "unlock", value: unlock.kind))
        query.append(URLQueryItem(name: "unlock_ready", value: unlock.ready ? "1" : "0"))
        parts.queryItems = query
        return parts.url ?? url
    }

    /// Whether a navigation leaves the app for the system browser. The Houses app and the houses it frames stay;
    /// a page opened toward anywhere else (paying, a help page) goes out, and so does anything that isn't the web.
    static func opensOutside(_ url: URL, mainFrame: Bool, home: URL = houses) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return url.scheme != "about" }
        if !mainFrame { return false }
        return url.host?.lowercased() != home.host?.lowercased() || url.port != home.port
    }
}
