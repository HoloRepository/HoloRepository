package uk.ac.ucl.holorepository

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.ui.Modifier
import uk.ac.ucl.holorepository.ui.theme.HoloRepositoryTheme
import uk.ac.ucl.holorepository.ui.theme.HoloTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            HoloRepositoryTheme {
                Box(Modifier.fillMaxSize().background(HoloTheme.colors.background))
            }
        }
    }
}
