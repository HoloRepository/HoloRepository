package uk.ac.ucl.holorepository.core.model

/** Which side of the app is shown. A demo choice, not an account: the server has no accounts (as iOS `AppRole`). */
enum class AppRole(val displayName: String) {
    Doctor("Doctor"),
    Patient("Patient"),
}
