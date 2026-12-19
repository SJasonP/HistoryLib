package com.sjasonp.historylib.core.dedup

import org.junit.Assert.assertEquals
import org.junit.Test

class DedupTest {
    @Test
    fun normalizesDefaultPortsFragmentAndTrailingSlash() {
        assertEquals(
            "https://example.com/a?q=1",
            UrlNormalizer.normalize("HTTPS://Example.com:443/a/?q=1#frag"),
        )
    }

    @Test
    fun signatureFloorsToSeconds() {
        val signature = DedupSignature.from("https://example.com/", 1_725_000_000_999_999L, " Safari ")
        assertEquals("https://example.com/", signature.normalizedUrl)
        assertEquals(1_725_000_000L, signature.visitedSecond)
        assertEquals("safari", signature.normalizedBrowser)
    }

    @Test
    fun toleranceBuildsInclusiveRange() {
        val signature = DedupSignature("https://example.com/", 10, "chrome")
        assertEquals(setOf("https://example.com/|9|chrome", "https://example.com/|10|chrome", "https://example.com/|11|chrome"), signature.matchingKeys(1))
    }

    @Test
    fun hostOrDefaultMatchesStandardAndFallbackCases() {
        assertEquals("example.com", UrlNormalizer.hostOrDefault("HTTPS://Example.COM:443/path?a=1#frag"))
        assertEquals("sub.domain.test", UrlNormalizer.hostOrDefault("http://sub.domain.test:8080/hello"))
        assertEquals("example.com", UrlNormalizer.hostOrDefault("https://user:pass@Example.com/secret"))
        assertEquals("[::1]", UrlNormalizer.hostOrDefault("https://[::1]:8443/local"))
        assertEquals("example.com", UrlNormalizer.hostOrDefault("https://example.com"))
        assertEquals("files.example.org", UrlNormalizer.hostOrDefault("ftp://Files.Example.Org/pub"))
        assertEquals("(unknown)", UrlNormalizer.hostOrDefault("not a url"))
        assertEquals("(unknown)", UrlNormalizer.hostOrDefault("   "))
    }
}
