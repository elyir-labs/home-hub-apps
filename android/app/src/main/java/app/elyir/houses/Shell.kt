// SPDX-License-Identifier: Apache-2.0
/*
 What the shell owes the Houses app (docs/apps.md in the hub's repository, "What the shell owes the page"):
 where it opens, what it says about the store it came from, and which links leave for the system browser.
 Kept free of Android so the rules can be tested on their own, and the same rules as ios/Houses/Shell.swift.
 */
package app.elyir.houses

import java.net.URI
import java.net.URISyntaxException

object Shell {
    const val HOUSES = "https://houses.elyir.app/"

    /**
     * The address the app opens. A storefront it cannot read counts as not the US (design/store-app/, C), so it is left
     * off. `open` is the house a tap on the widget asked for.
     */
    fun start(base: String = HOUSES, storefront: String?, open: String? = null): String {
        val fragment = base.substringAfter('#', "")
        val address = base.substringBefore('#')
        val query = listOfNotNull(
            address.substringAfter('?', "").takeIf { it.isNotEmpty() },
            "shell=android",
            storefront?.let(::twoLetters)?.let { "store=$it" },
            open?.takeIf(HouseLink::isID)?.let { "open=$it" },
        ).joinToString("&")
        return address.substringBefore('?') + "?" + query + (if (fragment.isEmpty()) "" else "#$fragment")
    }

    /**
     * Whether a message about the houses came from the Houses app itself: its main frame, on its own host. A house
     * framed inside it, or a page it navigated to, is never believed.
     */
    fun trusts(mainFrame: Boolean, host: String?, home: String = HOUSES): Boolean =
        mainFrame && host != null && host.lowercase() == parse(home)?.host?.lowercase()

    /** The scheme, host and port the web view may hear the Houses app from. */
    fun origin(home: String = HOUSES): String {
        val at = parse(home) ?: return home
        return "${at.scheme}://${at.host}" + (if (at.port == -1) "" else ":${at.port}")
    }

    /** Play names the country in two letters already; the three-letter form is kept so both shells read the same. */
    fun twoLetters(storefront: String): String? {
        val code = storefront.uppercase()
        if (code.length == 2) return code
        return mapOf("USA" to "US")[code]
    }

    /** What this phone has for signing in: fingerprint or none, and whether it is set up. */
    data class Unlock(val kind: String, val ready: Boolean)

    /**
     * The Elyir account's page names a phone's unlock only when the app tells it, because a browser never says (the
     * hub's design/sign-in-unlock/, A). Every link to it leaves for the browser carrying ?unlock=&unlock_ready=.
     */
    val ACCOUNTS = setOf("account.elyir.com")

    fun outside(url: String, unlock: Unlock?): String {
        val to = parse(url) ?: return url
        if (unlock == null || to.host?.lowercase() !in ACCOUNTS) return url
        val (head, fragment) = url.split('#', limit = 2).let { it[0] to it.getOrNull(1) }
        val (path, query) = head.split('?', limit = 2).let { it[0] to it.getOrNull(1) }
        val kept = query.orEmpty().split('&').filter { it.isNotEmpty() && it.substringBefore('=') !in setOf("unlock", "unlock_ready") }
        val all = kept + "unlock=${unlock.kind}" + "unlock_ready=${if (unlock.ready) 1 else 0}"
        return "$path?${all.joinToString("&")}" + (fragment?.let { "#$it" } ?: "")
    }

    /**
     * Whether a navigation leaves the app for the system browser. The Houses app and the houses it frames stay;
     * a page opened toward anywhere else (paying, a help page) goes out, and so does anything that isn't the web.
     */
    fun opensOutside(url: String, mainFrame: Boolean, home: String = HOUSES): Boolean {
        val to = parse(url) ?: return mainFrame
        val scheme = to.scheme?.lowercase()
        if (scheme != "https" && scheme != "http") return scheme != "about"
        if (!mainFrame) return false
        val at = parse(home) ?: return true
        return to.host?.lowercase() != at.host?.lowercase() || to.port != at.port
    }

    private fun parse(url: String): URI? = try { URI(url) } catch (_: URISyntaxException) { null }
}
