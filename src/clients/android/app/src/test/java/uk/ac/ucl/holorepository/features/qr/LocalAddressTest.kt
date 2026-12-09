package uk.ac.ucl.holorepository.features.qr

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The "only works on this device" warning in Show QR to patient. */
class LocalAddressTest {
    @Test fun localAddresses() {
        listOf("http://10.0.2.2:8000", "http://localhost:8000", "http://127.0.0.1:8000", "LOCALHOST:8000")
            .forEach { assertTrue(it, isLocalOnly(it)) }
    }

    @Test fun networkAddresses() {
        listOf("http://192.168.1.20:8000", "https://holo.example.org", "http://10.0.2.20:8000", "not an address")
            .forEach { assertFalse(it, isLocalOnly(it)) }
    }
}
