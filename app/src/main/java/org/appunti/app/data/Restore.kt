package org.appunti.app.data

import android.content.ContentValues
import android.content.Context
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.util.Log
import org.appunti.app.R
import org.appunti.app.ai.AiKind
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Rebuilds lectures from the folders in Documents/Appunti/ (e.g. after reinstalling the app,
 * or switching from the GitHub APK to Google Play, which needs an uninstall).
 *
 * A reinstalled app does not own the files it created before, so it cannot read, rename or
 * overwrite them through MediaStore. The user grants access to the folder once (system folder
 * picker); for each lecture we then copy the files into new ones owned by the app, in the same
 * place and with the same names, and delete the old ones. Nothing is deleted before its copy
 * has been written in full.
 */
object Restore {
    private const val TAG = "Restore"

    /** Initial location for the folder picker: Documents/Appunti on the main storage. */
    val initialUri: Uri = DocumentsContract.buildDocumentUri(
        "com.android.externalstorage.documents", "primary:Documents/Appunti",
    )

    data class Result(val restored: Int, val failed: Int)

    private data class Entry(val uri: Uri, val name: String, val mime: String, val size: Long, val modified: Long) {
        val isDir get() = mime == Document.MIME_TYPE_DIR
    }

    private val audioExt = setOf("m4a", "mp4", "aac", "mp3", "ogg", "opus", "oga", "wav", "flac", "amr", "3gp", "webm", "wma")

    fun run(c: Context, tree: Uri): Result {
        val root = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        // The user may pick Documents, Documents/Appunti or a single lecture folder.
        val folders = mutableListOf<Pair<String, List<Entry>>>()
        fun visit(dir: Uri, name: String, depth: Int) {
            val kids = list(c, tree, dir)
            if (kids.any { !it.isDir && it.name.substringBeforeLast('.') == name }) folders += name to kids.filter { !it.isDir }
            if (depth < 2) kids.filter { it.isDir }.forEach { visit(it.uri, it.name, depth + 1) }
        }
        visit(root, displayName(c, root), 0)

        val existing = Lectures.all.value.map { Exporter.folderName(it) }.toSet()
        var ok = 0
        var failed = 0
        for ((name, files) in folders) {
            if (name in existing) continue
            runCatching { if (restore(c, name, files)) ok++ }
                .onFailure { Log.w(TAG, "restore $name", it); failed++ }
        }
        return Result(ok, failed)
    }

    private fun restore(c: Context, name: String, files: List<Entry>): Boolean {
        fun named(suffix: String) = files.firstOrNull { it.name.equals("$name$suffix", ignoreCase = true) }
        val audio = files.filter { it.name.substringAfterLast('.', "").lowercase() in audioExt || it.mime.startsWith("audio/") }
            .maxByOrNull { if (it.name.startsWith(name)) Long.MAX_VALUE else it.size }
        val srt = named(".srt")
        val txt = named(".txt")
        val ai = AiKind.entries.associateWith { kind ->
            aiNames(c, kind).firstNotNullOfOrNull { named(" - $it.txt") }
        }.filterValues { it != null }.mapValues { it.value!! }

        val segments = srt?.let { parseSrt(read(c, it)) }?.takeIf { it.isNotEmpty() }
            ?: txt?.let { parseTxt(read(c, it)) }.orEmpty()
        if (audio == null && segments.isEmpty()) return false

        val createdAt = (audio ?: srt ?: txt)!!.modified.takeIf { it > 0 } ?: System.currentTimeMillis()
        var id = idFormat.format(Date(createdAt))
        var n = 1
        while (Lectures.dir(id).exists()) id = idFormat.format(Date(createdAt)) + "-" + n++
        val dir = Lectures.dir(id).apply { mkdirs() }
        var l = Lecture(id = id, title = name, createdAt = createdAt, status = Status.RECORDED)

        try {
            if (segments.isNotEmpty()) File(dir, Lectures.SEGMENTS).writeText(segments.joinToString("\n", postfix = "\n") { it.toJsonLine() })
            ai.forEach { (kind, e) -> File(dir, kind.file).writeText(read(c, e)) }

            if (audio != null) {
                val ext = audio.name.substringAfterLast('.', "m4a").lowercase()
                // Temporary name: the old file still holds the final one.
                var copied = 0L
                val tmp = c.contentResolver.openInputStream(audio.uri)!!.use { input ->
                    val counting = object : java.io.FilterInputStream(input) {
                        override fun read(): Int = super.read().also { if (it >= 0) copied++ }
                        override fun read(b: ByteArray, off: Int, len: Int): Int = super.read(b, off, len).also { if (it > 0) copied += it }
                    }
                    Exporter.writeFile(c, l, "$name.restoring.$ext", counting)
                } ?: error("cannot copy audio")
                if (copied == 0L || (audio.size > 0 && copied != audio.size)) {
                    c.contentResolver.delete(tmp, null, null)
                    error("audio copy incomplete: $copied of ${audio.size}")
                }
                DocumentsContract.deleteDocument(c.contentResolver, audio.uri)
                c.contentResolver.update(tmp, ContentValues().apply { put(MediaStore.MediaColumns.DISPLAY_NAME, "$name.$ext") }, null, null)
                l = l.copy(audioUri = tmp.toString(), durationMs = duration(c, tmp))
            }
            if (l.durationMs <= 0 && segments.isNotEmpty()) l = l.copy(durationMs = segments.last().endMs)
            if (segments.isNotEmpty()) l = l.copy(status = Status.TRANSCRIBED, transcribedMs = l.durationMs)
            Lectures.save(l)
        } catch (e: Throwable) {
            dir.deleteRecursively()
            throw e
        }

        // Replace the old text copies with new ones the app owns (same names).
        (listOfNotNull(srt, txt) + ai.values).forEach { runCatching { DocumentsContract.deleteDocument(c.contentResolver, it.uri) } }
        Transcript.rebuild(c, l)
        Exporter.export(c, l, ai.keys.map { it.file })
        return true
    }

    // ---- Transcript files written by Transcript.toSrt / toTxt ----

    /** Each subtitle becomes a chunk, with its times: paragraphs and seeking work as before. */
    fun parseSrt(s: String): List<Segment> {
        val time = Regex("""(\d+):(\d{2}):(\d{2})[,.](\d{3})\s*-->\s*(\d+):(\d{2}):(\d{2})[,.](\d{3})""")
        return s.replace("\r", "").split(Regex("\n\\s*\n")).mapNotNull { block ->
            val lines = block.trim().lines()
            val i = lines.indexOfFirst { time.containsMatchIn(it) }
            if (i < 0) return@mapNotNull null
            val m = time.find(lines[i])!!.groupValues.drop(1).map { it.toLong() }
            val a = ((m[0] * 60 + m[1]) * 60 + m[2]) * 1000 + m[3]
            val b = ((m[4] * 60 + m[5]) * 60 + m[6]) * 1000 + m[7]
            val text = lines.drop(i + 1).joinToString(" ").trim()
            if (text.isEmpty()) null else Segment(a * SAMPLE_RATE / 1000, b * SAMPLE_RATE / 1000, text)
        }
    }

    /** Fallback when the .srt is missing: "[h:mm:ss] paragraph" lines, each one ending where the next starts. */
    fun parseTxt(s: String): List<Segment> {
        val re = Regex("""^\[(\d+):(\d{2}):(\d{2})]\s*(.*)$""")
        val items = s.replace("\r", "").lines().mapNotNull { line ->
            re.find(line.trim())?.groupValues?.let { g -> (((g[1].toLong() * 60 + g[2].toLong()) * 60 + g[3].toLong()) * 1000) to g[4].trim() }
        }.filter { it.second.isNotEmpty() }
        return items.mapIndexed { i, (ms, text) ->
            val end = items.getOrNull(i + 1)?.first ?: (ms + 1000)
            Segment(ms * SAMPLE_RATE / 1000, end * SAMPLE_RATE / 1000, text)
        }
    }

    // ---- helpers ----

    private val idFormat get() = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT)

    /** Names the AI documents had in any language of the app ("summary", "riassunto"…). */
    private fun aiNames(c: Context, kind: AiKind): Set<String> {
        val res = when (kind) {
            AiKind.SUMMARY -> R.string.ai_file_summary
            AiKind.CLEAN -> R.string.ai_file_clean
        }
        val names = mutableSetOf(c.getString(res))
        for (lang in listOf("en", "it")) {
            val conf = android.content.res.Configuration(c.resources.configuration).apply { setLocale(Locale.forLanguageTag(lang)) }
            names += c.createConfigurationContext(conf).getString(res)
        }
        return names
    }

    private fun list(c: Context, tree: Uri, dir: Uri): List<Entry> {
        val kids = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(dir))
        val cols = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE, Document.COLUMN_SIZE, Document.COLUMN_LAST_MODIFIED)
        return c.contentResolver.query(kids, cols, null, null, null)?.use { cur ->
            buildList {
                while (cur.moveToNext()) add(
                    Entry(
                        uri = DocumentsContract.buildDocumentUriUsingTree(tree, cur.getString(0)),
                        name = cur.getString(1) ?: "",
                        mime = cur.getString(2) ?: "",
                        size = if (cur.isNull(3)) 0 else cur.getLong(3),
                        modified = if (cur.isNull(4)) 0 else cur.getLong(4),
                    )
                )
            }
        }.orEmpty()
    }

    private fun displayName(c: Context, doc: Uri): String =
        c.contentResolver.query(doc, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: ""

    private fun read(c: Context, e: Entry): String =
        c.contentResolver.openInputStream(e.uri)!!.use { it.readBytes().toString(Charsets.UTF_8) }

    private fun duration(c: Context, uri: Uri): Long = MediaMetadataRetriever().run {
        try { setDataSource(c, uri); extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L }
        catch (e: Exception) { 0L }
        finally { release() }
    }
}
