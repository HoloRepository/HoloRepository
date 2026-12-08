package uk.ac.ucl.holorepository.core.api

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ServerAddressTest {
    @Test fun acceptsHttpAndHttps() {
        assertEquals("http://10.0.2.2:8000", ServerAddress.parse(ServerAddress.DEFAULT)?.text)
        assertEquals("https://holo.example.org", ServerAddress.parse("https://holo.example.org/")?.text)
    }

    @Test fun addsHttpAndTrims() {
        assertEquals("http://192.168.1.20:8000", ServerAddress.parse("  192.168.1.20:8000  ")?.text)
    }

    @Test fun baseUrlEndsWithSlash() {
        assertEquals("http://10.0.2.2:8000/", ServerAddress.parse("http://10.0.2.2:8000")?.baseUrl)
    }

    @Test fun rejectsOtherAddresses() {
        assertNull(ServerAddress.parse(""))
        assertNull(ServerAddress.parse("   "))
        assertNull(ServerAddress.parse("ftp://10.0.2.2"))
        assertNull(ServerAddress.parse("http://"))
        assertNull(ServerAddress.parse("http://bad host"))
    }
}
