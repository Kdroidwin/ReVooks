package moe.matthew.mekuru

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

class LibraryAppWidgetProvider : AppWidgetProvider() {
    companion object {
        private const val PREFS = "revooks_library_widget"
        private const val BOOKS = "books"
        private val coverIds = intArrayOf(
            R.id.widget_cover_one,
            R.id.widget_cover_two,
            R.id.widget_cover_three,
            R.id.widget_cover_four,
        )
        private val titleIds = intArrayOf(
            R.id.widget_book_one,
            R.id.widget_book_two,
            R.id.widget_book_three,
            R.id.widget_book_four,
        )
        private val itemIds = intArrayOf(
            R.id.widget_item_one,
            R.id.widget_item_two,
            R.id.widget_item_three,
            R.id.widget_item_four,
        )

        fun updateAll(context: Context, books: JSONArray) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString(BOOKS, books.toString()).apply()
            val manager = AppWidgetManager.getInstance(context)
            val component = ComponentName(context, LibraryAppWidgetProvider::class.java)
            val ids = manager.getAppWidgetIds(component)
            for (id in ids) update(context, manager, id, books)
        }

        private fun update(
            context: Context,
            manager: AppWidgetManager,
            widgetId: Int,
            books: JSONArray,
        ) {
            val views = RemoteViews(context.packageName, R.layout.revooks_library_widget)
            val launch = Intent(context, MainActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                data = Uri.parse("revooks://library")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val pending = PendingIntent.getActivity(
                context,
                widgetId,
                launch,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            views.setOnClickPendingIntent(R.id.widget_root, pending)
            views.setTextViewText(R.id.widget_title, context.getString(R.string.widget_library_title))

            for (index in coverIds.indices) {
                val item = books.optJSONObject(index)
                val title = item?.optString("title").orEmpty()
                if (item == null || title.isBlank()) {
                    views.setViewVisibility(itemIds[index], View.INVISIBLE)
                    continue
                }
                views.setViewVisibility(itemIds[index], View.VISIBLE)
                views.setTextViewText(titleIds[index], title)
                val cover = item.optString("cover").takeUnless { it == "null" || it.isBlank() }
                val bitmap = cover?.let { decodeCover(context, it) }
                if (bitmap != null) {
                    views.setImageViewBitmap(coverIds[index], bitmap)
                } else {
                    views.setImageViewResource(coverIds[index], android.R.drawable.ic_menu_gallery)
                }
            }
            manager.updateAppWidget(widgetId, views)
        }

        private fun decodeCover(context: Context, path: String): Bitmap? {
            return try {
                fun open() = if (path.startsWith("content://")) {
                    context.contentResolver.openInputStream(Uri.parse(path))
                } else {
                    File(path).inputStream()
                }
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                open()?.use { BitmapFactory.decodeStream(it, null, bounds) }
                if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
                var sample = 1
                while (bounds.outWidth / sample > 180 || bounds.outHeight / sample > 250) {
                    sample *= 2
                }
                val options = BitmapFactory.Options().apply { inSampleSize = sample }
                open()?.use { BitmapFactory.decodeStream(it, null, options) }
            } catch (_: Exception) {
                null
            }
        }
    }

    override fun onUpdate(
        context: Context,
        manager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val books = try {
            JSONArray(prefs.getString(BOOKS, "[]"))
        } catch (_: Exception) {
            JSONArray()
        }
        for (widgetId in appWidgetIds) update(context, manager, widgetId, books)
    }
}
