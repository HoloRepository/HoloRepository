package uk.ac.ucl.holorepository.core.model

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Every form and error case of iOS `ScanLink.parse` (the iOS app has no ScanLink tests to copy, so these follow its
 * code). The id is the real server record in `records.json`.
 */
class ScanLinkTest {
    private val id = "c8a2e42b515041e8a6668fb258a319cc"

    // The app's own links

    @Test fun appLinkWithServer() {
        assertEquals(ScanLink(id, "http://192.168.1.20:8000"),
                     ScanLink.parse("holorepository://record/$id?server=http://192.168.1.20:8000"))
    }

    @Test fun appLinkWithEncodedServer() {
        assertEquals(ScanLink(id, "http://192.168.1.20:8000"),
                     ScanLink.parse("holorepository://record/$id?server=http%3A%2F%2F192.168.1.20%3A8000"))
    }

    @Test fun appLinkWithoutServer() {
        assertEquals(ScanLink(id, null), ScanLink.parse("holorepository://record/$id"))
    }

    @Test fun appLinkIgnoresCaseOfSchemeHostAndQueryName() {
        assertEquals(ScanLink(id, "http://10.0.2.2:8000"),
                     ScanLink.parse("HoloRepository://RECORD/$id?SERVER=http://10.0.2.2:8000"))
    }

    @Test fun appLinkServerWithoutSchemeGetsHttp() {
        assertEquals("http://192.168.1.20:8000",
                     ScanLink.parse("holorepository://record/$id?server=192.168.1.20:8000")?.serverAddress)
    }

    @Test fun appLinkWithUnusableServerKeepsTheRecord() {
        assertEquals(ScanLink(id, null), ScanLink.parse("holorepository://record/$id?server=ftp://192.168.1.20"))
    }

    @Test fun appLinkWithTrailingSlashAndSurroundingSpace() {
        assertEquals(ScanLink(id, null), ScanLink.parse("  holorepository://record/$id/  \n"))
    }

    @Test fun appLinkMustNameARecord() {
        assertNull(ScanLink.parse("holorepository://record"))
        assertNull(ScanLink.parse("holorepository://record/"))
        assertNull(ScanLink.parse("holorepository://scan/$id"))
        assertNull(ScanLink.parse("holorepository://record/abc.def"))
    }

    // http(s) links

    @Test fun httpRecordsPath() {
        assertEquals(ScanLink(id, "http://192.168.1.20:8000"),
                     ScanLink.parse("http://192.168.1.20:8000/records/$id"))
    }

    @Test fun httpsRecordPathWithoutPort() {
        assertEquals(ScanLink(id, "https://holo.example.org"),
                     ScanLink.parse("https://holo.example.org/viewer/record/$id"))
    }

    @Test fun httpRecordAndIdQueryItems() {
        assertEquals(ScanLink(id, "http://192.168.1.20:8000"),
                     ScanLink.parse("http://192.168.1.20:8000/open?record=$id"))
        assertEquals(ScanLink(id, "http://192.168.1.20:8000"),
                     ScanLink.parse("http://192.168.1.20:8000/?ID=$id"))
    }

    @Test fun httpServerQueryItemWins() {
        assertEquals(ScanLink(id, "http://10.0.2.2:8000"),
                     ScanLink.parse("https://holo.example.org/records/$id?server=http://10.0.2.2:8000"))
    }

    @Test fun httpWithoutARecord() {
        assertNull(ScanLink.parse("http://192.168.1.20:8000/records"))
        assertNull(ScanLink.parse("http://192.168.1.20:8000/"))
        assertNull(ScanLink.parse("http://192.168.1.20:8000/records/abc.def"))
    }

    // Bare ids and everything else

    @Test fun bareId() {
        assertEquals(ScanLink(id, null), ScanLink.parse(" $id "))
    }

    @Test fun idLength() {
        assertEquals("a".repeat(128), ScanLink.parse("a".repeat(128))?.recordId)
        assertNull(ScanLink.parse("a".repeat(129)))
    }

    @Test fun notALink() {
        assertNull(ScanLink.parse(""))
        assertNull(ScanLink.parse("   "))
        assertNull(ScanLink.parse("not a link"))
        assertNull(ScanLink.parse("ftp://192.168.1.20/records/$id"))
        assertNull(ScanLink.parse("mailto:doctor@example.org"))
        assertNull(ScanLink.parse("scan-é"))
    }

    // Building

    @Test fun buildsTheIosFormat() {
        assertEquals("holorepository://record/$id?server=http://192.168.1.20:8000",
                     ScanLink.build(id, "http://192.168.1.20:8000"))
        assertEquals("holorepository://record/$id", ScanLink(id, null).build())
    }

    @Test fun roundTrip() {
        for (server in listOf("http://10.0.2.2:8000", "http://192.168.1.20:8000", "https://holo.example.org",
                              "http://holo.example.org/base?x=1&y=2")) {
            val link = ScanLink.parse(ScanLink.build(id, server))
            assertEquals(id, link?.recordId)
            assertEquals(server, link?.serverAddress)
        }
    }
}
