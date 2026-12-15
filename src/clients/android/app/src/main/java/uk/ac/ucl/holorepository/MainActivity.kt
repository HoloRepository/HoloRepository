package uk.ac.ucl.holorepository

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import uk.ac.ucl.holorepository.core.model.ScanLink
import uk.ac.ucl.holorepository.features.qr.LinksViewModel

/**
 * The only activity. It also receives holorepository:// links (as iOS `onOpenURL`): `singleTop`, so a link opened
 * while the app is showing arrives in [onNewIntent] instead of starting a second copy.
 */
class MainActivity : ComponentActivity() {
    /** The same instance `AppRoot` uses. */
    private val links: LinksViewModel by viewModels { LinksViewModel.Factory }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        // Only the first time: after rotation or process restore the link has already been handled.
        if (savedInstanceState == null) openLink(intent)
        setContent { AppRoot(links = links) }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        openLink(intent)
    }

    private fun openLink(intent: Intent?) {
        val uri = intent?.takeIf { it.action == Intent.ACTION_VIEW }?.data ?: return
        if (uri.scheme.equals(ScanLink.SCHEME, ignoreCase = true)) links.openFromOutside(uri.toString())
    }
}
