package dev.zeroplayer.zero_player

import android.content.Context
import android.util.Log
import java.io.IOException
import java.nio.file.DirectoryIteratorException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path

/** Recovers app-owned staging at the first UI engine of an Android process. */
internal object BookTransferRecovery {
    private const val TAG = "BookTransferRecovery"
    private const val EXPORT_PREFIX = "zero-book-export-"
    private const val WRITE_KEY = "export:"
    private val stageName = Regex("zero-book-(?:import|export)-[A-Za-z0-9]{6}")
    private var initialized = false
    private var interruptedWrites = emptyList<String>()

    @Synchronized
    fun prepare(context: Context) {
        if (initialized) return
        initialized = true
        interruptedWrites = journal(context).all.keys.filter { it.startsWith(WRITE_KEY) }
        val cache = context.cacheDir.toPath()
        try {
            Files.newDirectoryStream(cache) { stageName.matches(it.fileName.toString()) }.use { staged ->
                for (stage in staged) clearStage(stage)
            }
        } catch (_: IOException) {
            Log.w(TAG, "Could not check for abandoned book transfers")
        } catch (_: DirectoryIteratorException) {
            Log.w(TAG, "Could not finish checking book transfer staging")
        } catch (_: SecurityException) {
            Log.w(TAG, "Could not access book transfer staging")
        }
    }

    private fun clearStage(stage: Path) {
        try {
            if (!Files.isDirectory(stage, NOFOLLOW_LINKS)) return
            // An import has one source file; a generated export has a file named source.
            // Leave unfamiliar layouts and links alone, including links to other app data.
            val file = Files.newDirectoryStream(stage).use { contents ->
                val entries = contents.iterator()
                val candidate = if (entries.hasNext()) entries.next() else null
                if (entries.hasNext()) return
                candidate
            }
            if (file != null) {
                if (!Files.isRegularFile(file, NOFOLLOW_LINKS)) return
                if (stage.fileName.toString().startsWith(EXPORT_PREFIX) &&
                    file.fileName.toString() != "source") return
                Files.delete(file)
            }
            Files.delete(stage)
        } catch (_: IOException) {
            Log.w(TAG, "Could not remove abandoned book transfer staging")
        } catch (_: DirectoryIteratorException) {
            Log.w(TAG, "Could not check abandoned book transfer contents")
        } catch (_: SecurityException) {
            Log.w(TAG, "Could not access abandoned book transfer staging")
        }
    }

    fun startWrite(context: Context, id: String): Boolean =
        journal(context).edit().putBoolean(WRITE_KEY + id, true).commit()

    fun settleWrite(context: Context, id: String) {
        val state = journal(context)
        val key = WRITE_KEY + id
        if (state.contains(key) && !state.edit().remove(key).commit()) {
            Log.w(TAG, "Could not settle interrupted export recovery state")
        }
    }

    @Synchronized
    fun takeInterruptedExportNotice(context: Context): Boolean {
        if (interruptedWrites.isEmpty()) return false
        val edit = journal(context).edit()
        for (key in interruptedWrites) edit.remove(key)
        edit.apply()
        interruptedWrites = emptyList()
        return true
    }

    private fun journal(context: Context) =
        context.getSharedPreferences("book_transfer_recovery", Context.MODE_PRIVATE)
}
