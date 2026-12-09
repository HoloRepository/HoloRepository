package uk.ac.ucl.holorepository.core.model

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** A scan the patient opened by QR code or link on this phone (the fields of iOS `OpenedScan`). */
@Serializable
data class OpenedScan(
    @SerialName("recordID") val recordId: String,
    /** The server it was opened from. */
    val serverAddress: String,
    /** The server's name for the record when it was opened, if it had one. */
    val name: String? = null,
    /** When it was opened, in milliseconds since 1970. */
    val openedAt: Long,
) {
    val title: String get() = name?.takeIf { it.isNotBlank() } ?: "Scan ${recordId.take(8)}"
}
