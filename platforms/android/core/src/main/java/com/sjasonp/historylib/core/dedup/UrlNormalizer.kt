package com.sjasonp.historylib.core.dedup

import java.net.URI

/**
 * Single source of truth for URL and browser normalization. Shared by every
 * importer and by post-sync duplicate cleanup; see shared/specs/deduplication.md.
 */
object UrlNormalizer {
    fun normalize(rawUrl: String): String {
        val trimmed = rawUrl.trim()
        return try {
            val uri = URI(trimmed)
            val scheme = uri.scheme?.lowercase() ?: return trimmed.lowercase()
            var host = uri.host?.lowercase() ?: return trimmed.lowercase()
            var port = uri.port
            if (scheme == "http" && port == 80) port = -1
            if (scheme == "https" && port == 443) port = -1

            val authority = if (port > 0) "$host:$port" else host
            var path = uri.rawPath.ifEmpty { "/" }
            if (path != "/" && path.endsWith("/")) {
                path = path.dropLast(1)
            }
            val query = uri.rawQuery?.let { "?$it" } ?: ""
            "$scheme://$authority$path$query"
        } catch (_: Exception) {
            trimmed.lowercase()
        }
    }

    fun normalizeBrowser(rawBrowser: String): String = rawBrowser.trim().lowercase()

    fun hostOrDefault(rawUrl: String): String {
        val trimmed = rawUrl.trim()
        if (trimmed.isEmpty()) return "(unknown)"
        fastLowercasedHost(trimmed)?.let { return it }
        return try {
            URI(trimmed).host?.trim()?.lowercase()?.takeIf { it.isNotBlank() } ?: "(unknown)"
        } catch (_: Exception) {
            "(unknown)"
        }
    }

    private fun fastLowercasedHost(url: String): String? {
        val delim = url.indexOf("://")
        if (delim <= 0) return null
        val isHttp = (delim == 4 && url.regionMatches(0, "http", 0, 4, ignoreCase = true)) ||
            (delim == 5 && url.regionMatches(0, "https", 0, 5, ignoreCase = true))
        if (!isHttp) return null

        val authorityStart = delim + 3
        val len = url.length
        var authorityEnd = authorityStart
        var colonIndex = -1
        while (authorityEnd < len) {
            val ch = url[authorityEnd]
            if (ch == '/' || ch == '?' || ch == '#') break
            if (ch == '@' || ch == '[' || ch == ']' || ch == '%' || ch == '\\' || ch <= ' ' || ch.code >= 0x7F) {
                return null
            }
            if (ch == ':') {
                if (colonIndex != -1) return null
                colonIndex = authorityEnd
            }
            authorityEnd++
        }

        val hostEnd = if (colonIndex != -1) colonIndex else authorityEnd
        if (colonIndex != -1) {
            for (i in colonIndex + 1 until authorityEnd) {
                val c = url[i]
                if (c < '0' || c > '9') return null
            }
        }
        if (hostEnd <= authorityStart) return null

        var hasUpper = false
        for (i in authorityStart until hostEnd) {
            val c = url[i]
            if (c in 'A'..'Z') {
                hasUpper = true
                break
            }
        }
        val host = url.substring(authorityStart, hostEnd)
        return if (hasUpper) host.lowercase(java.util.Locale.ROOT) else host
    }
}
