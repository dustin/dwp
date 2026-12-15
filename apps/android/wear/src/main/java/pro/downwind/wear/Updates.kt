package pro.downwind.wear

import android.content.ComponentName
import android.content.Context
import androidx.wear.tiles.TileService
import androidx.wear.watchface.complications.datasource.ComplicationDataSourceUpdateRequester
import pro.downwind.wear.complication.KiheiComplication
import pro.downwind.wear.complication.MalikoComplication
import pro.downwind.wear.complication.PickComplication
import pro.downwind.wear.tile.KiheiTile
import pro.downwind.wear.tile.MalikoTile
import pro.downwind.wear.tile.PickTile

/** Asks the tiles and complications to redraw from the latest feeds. */
object Updates {
    fun push(context: Context) {
        // A refresh must never take the app down: a system that refuses one of these (as
        // Wear OS 5 did to tiles 1.4 under targetSdk 35) just leaves that one stale.
        runCatching {
            val updater = TileService.getUpdater(context)
            for (cls in listOf(KiheiTile::class.java, MalikoTile::class.java, PickTile::class.java)) {
                runCatching { updater.requestUpdate(cls) }
            }
        }
        for (cls in listOf(KiheiComplication::class.java, MalikoComplication::class.java, PickComplication::class.java)) {
            runCatching { ComplicationDataSourceUpdateRequester.create(context, ComponentName(context, cls)).requestUpdateAll() }
        }
    }
}
