package com.example.auto_cpr

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.DataInputStream
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlin.concurrent.thread

internal class LocalAiModelImport(private val activity: Activity) {
    private var pending: MethodChannel.Result? = null

    fun pick(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("import_in_progress", "Impor model masih berjalan.", null)
            return
        }
        pending = result
        try {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(Intent.EXTRA_LOCAL_ONLY, true)
            }
            activity.startActivityForResult(intent, requestCode)
        } catch (error: Exception) {
            finish(false, error)
        }
    }

    fun handleResult(code: Int, resultCode: Int, data: Intent?): Boolean {
        if (code != requestCode || pending == null) return false
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            finish(false)
            return true
        }

        thread(name = "otocpr-model-import") {
            try {
                copyModel(uri)
                activity.runOnUiThread { finish(true) }
            } catch (error: Exception) {
                activity.runOnUiThread { finish(false, error) }
            }
        }
        return true
    }

    private fun copyModel(uri: Uri) {
        val directory = File(activity.filesDir, "local-ai")
        if (!directory.isDirectory && !directory.mkdirs()) {
            error("Folder model tidak dapat dibuat.")
        }
        val expectedSize = activity.contentResolver.query(
            uri, arrayOf(OpenableColumns.SIZE), null, null, null,
        )?.use { row ->
            if (row.moveToFirst() && !row.isNull(0)) row.getLong(0) else null
        }
        if (expectedSize != null && expectedSize > directory.usableSpace) {
            error("Ruang penyimpanan tidak cukup untuk mengimpor model.")
        }

        val partial = File.createTempFile("import-", ".partial", directory)
        val target = File(directory, "gemma-4-text-only.litertlm")
        try {
            val source = activity.contentResolver.openInputStream(uri)
                ?: error("File model tidak dapat dibuka.")
            DataInputStream(source.buffered()).use { input ->
                val magic = "LITERTLM".encodeToByteArray()
                val header = ByteArray(magic.size)
                input.readFully(header)
                require(header.contentEquals(magic)) { "File bukan model LiteRT-LM yang valid." }
                partial.outputStream().buffered().use { output ->
                    output.write(header)
                    input.copyTo(output, bufferSize = 256 * 1024)
                }
            }
            if (expectedSize != null && partial.length() != expectedSize) {
                error("Salinan model tidak lengkap.")
            }
            Files.move(
                partial.toPath(), target.toPath(),
                StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING,
            )
        } finally {
            partial.delete()
        }
    }

    private fun finish(success: Boolean, error: Exception? = null) {
        val result = pending
        pending = null
        if (error == null) {
            result?.success(success)
        } else {
            result?.error("model_import_failed", error.message ?: "Impor model gagal.", null)
        }
    }

    private companion object {
        const val requestCode = 6038
    }
}