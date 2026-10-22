package io.github.kalpat.finanzen

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Storage Access Framework: Datenbank-Datei in Google Drive / OneDrive / lokal auswählen
 * oder anlegen, Bytes lesen und zurückschreiben. Die Berechtigung auf die URI wird
 * dauerhaft übernommen, damit die Datei beim nächsten Start ohne Dialog erreichbar ist.
 */
class MainActivity : FlutterActivity() {
    private val channelName = "io.github.kalpat.finanzen/saf"
    private val reqOpen = 4101
    private val reqCreate = 4102
    private var pending: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Selbst-Update: heruntergeladene APK an den System-Installer übergeben
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "io.github.kalpat.finanzen/update").setMethodCallHandler { call, result ->
            if (call.method != "installApk") { result.notImplemented(); return@setMethodCallHandler }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !packageManager.canRequestPackageInstalls()) {
                    // Einmalig: Erlaubnis „Unbekannte Apps installieren“ für Finanzen
                    startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
                    result.error("permission", "Bitte „Unbekannte Apps installieren“ für Finanzen erlauben und erneut versuchen.", null)
                    return@setMethodCallHandler
                }
                val file = File(call.argument<String>("path")!!)
                val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                startActivity(Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "application/vnd.android.package-archive")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                })
                result.success(null)
            } catch (e: Exception) {
                result.error("install", e.message, null)
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
            when (call.method) {
                "openDocument" -> {
                    pending = result
                    val i = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(i, reqOpen)
                }
                "createDocument" -> {
                    pending = result
                    val i = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "Finanzen.db")
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                    }
                    startActivityForResult(i, reqCreate)
                }
                "stat" -> {
                    try {
                        val uri = Uri.parse(call.argument<String>("uri"))
                        var modified = 0L; var size = 0L
                        contentResolver.query(uri, arrayOf(android.provider.DocumentsContract.Document.COLUMN_LAST_MODIFIED, OpenableColumns.SIZE), null, null, null)?.use { c ->
                            if (c.moveToFirst()) {
                                if (!c.isNull(0)) modified = c.getLong(0)
                                if (!c.isNull(1)) size = c.getLong(1)
                            }
                        }
                        var md5 = ""
                        try {
                            val digest = java.security.MessageDigest.getInstance("MD5")
                            contentResolver.openInputStream(uri)?.use { ins ->
                                val buf = ByteArray(65536); var n = ins.read(buf); var total = 0L
                                while (n > 0) { digest.update(buf, 0, n); total += n; n = ins.read(buf) }
                                if (size == 0L) size = total
                            }
                            md5 = digest.digest().joinToString("") { "%02x".format(it) }
                        } catch (_: Exception) { }
                        result.success(mapOf("modified" to modified, "size" to size, "md5" to md5))
                    } catch (e: Exception) {
                        result.error("stat", e.message, null)
                    }
                }
                "readBytes" -> {
                    try {
                        val uri = Uri.parse(call.argument<String>("uri"))
                        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: ByteArray(0)
                        result.success(bytes)
                    } catch (e: Exception) {
                        result.error("read", e.message, null)
                    }
                }
                "writeBytes" -> {
                    try {
                        val uri = Uri.parse(call.argument<String>("uri"))
                        val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                        // "wt" = truncate: alte, längere Inhalte nicht stehen lassen
                        contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes); it.flush() }
                            ?: throw IllegalStateException("Datei nicht beschreibbar")
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("write", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != reqOpen && requestCode != reqCreate) return
        val res = pending ?: return
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) { res.success(null); return }
        try {
            contentResolver.takePersistableUriPermission(uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        } catch (_: Exception) { }
        res.success(mapOf("uri" to uri.toString(), "name" to displayName(uri)))
    }

    private fun displayName(uri: Uri): String {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) { val n = c.getString(0); if (!n.isNullOrEmpty()) return n }
        }
        return uri.lastPathSegment ?: "Finanzen.db"
    }
}
