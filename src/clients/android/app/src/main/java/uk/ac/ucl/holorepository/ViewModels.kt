package uk.ac.ucl.holorepository

import androidx.lifecycle.ViewModelProvider.AndroidViewModelFactory.Companion.APPLICATION_KEY
import androidx.lifecycle.viewmodel.CreationExtras

/** The app, for ViewModel factories (`initializer { … application().container … }`). */
fun CreationExtras.application(): HoloRepositoryApplication = this[APPLICATION_KEY] as HoloRepositoryApplication
