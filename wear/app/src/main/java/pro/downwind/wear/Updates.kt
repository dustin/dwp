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
        val updater = TileService.getUpdater(context)
        updater.requestUpdate(KiheiTile::class.java)
        updater.requestUpdate(MalikoTile::class.java)
        updater.requestUpdate(PickTile::class.java)
        for (cls in listOf(KiheiComplication::class.java, MalikoComplication::class.java, PickComplication::class.java)) {
            ComplicationDataSourceUpdateRequester.create(context, ComponentName(context, cls)).requestUpdateAll()
        }
    }
}
