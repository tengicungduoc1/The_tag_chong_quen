package vn.chongquen.chong_quen

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.system.Os
import android.system.OsConstants
import android.util.AtomicFile
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.charset.StandardCharsets.US_ASCII
import java.util.concurrent.Executors

/** Private bounded signed evidence only. Register once from configureFlutterEngine. */
object HistoryQueue {
    private const val CHANNEL = "vn.chongquen/history_queue"
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    @JvmStatic
    fun install(engine: FlutterEngine, context: Context) {
        val app = context.applicationContext
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method !in setOf("put", "list", "remove")) {
                result.notImplemented()
            } else {
                executor.execute {
                    try {
                        val value = HistoryFile(app.filesDir).handle(call)
                        main.post { result.success(value) }
                    } catch (error: QueueError) {
                        main.post { result.error(error.code, null, null) }
                    } catch (_: Exception) {
                        main.post { result.error("storage", null, null) }
                    }
                }
            }
        }
    }
}

private class QueueError(val code: String) : Exception()
private data class Evidence(val scope: String, val tagId: String, val report: String) {
    val cursor: String get() = report.substring(16, 32)
    val key: String get() = "$scope:$tagId:$cursor"
}

private class HistoryFile(private val dir: File) {
    companion object {
        // ponytail: one global 4096-record file; use a transactional DB if throughput grows.
        private const val CAPACITY = 4096
        private const val RECORD_BYTES = 64 + 36 + 184
        private const val HEADER_BYTES = 8
        private val SCOPE = Regex("[0-9a-f]{64}")
        private val UUID = Regex("[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}")
        private val REPORT = Regex("[0-9a-f]{184}")
    }

    private val base = File(dir, "cq_history_v1")
    private val file = AtomicFile(base)

    private fun valid(row: Evidence): Boolean =
        SCOPE.matches(row.scope) && UUID.matches(row.tagId) && REPORT.matches(row.report) &&
            row.report.startsWith("43515231") && row.report.substring(16, 24) != "00000000" &&
            row.report.substring(24, 32) != "00000000"

    fun handle(call: MethodCall): Any {
        val args = call.arguments as? Map<*, *> ?: throw QueueError("invalid")
        val scope = args["scope"] as? String ?: throw QueueError("invalid")
        if (!SCOPE.matches(scope)) throw QueueError("invalid")
        if (call.method == "list") {
            if (args.keys != setOf("scope")) throw QueueError("invalid")
            return read().filter { it.scope == scope }.map {
                mapOf("tagId" to it.tagId, "report" to it.report)
            }
        }
        if (args.keys != setOf("scope", "tagId", "report")) throw QueueError("invalid")
        val row = Evidence(scope, args["tagId"] as? String ?: throw QueueError("invalid"),
            args["report"] as? String ?: throw QueueError("invalid"))
        if (!valid(row)) throw QueueError("invalid")
        val rows = read().toMutableList()
        val index = rows.indexOfFirst { it.key == row.key }
        if (call.method == "put") {
            if (index >= 0 && rows[index] != row) throw QueueError("conflict")
            if (index < 0) {
                if (rows.size >= CAPACITY) throw QueueError("full")
                rows.add(row)
            }
            // Even duplicate retries must establish durability after an uncertain prior write.
            write(rows)
            return true
        }
        if (call.method != "remove") throw QueueError("invalid")
        if (index < 0 || rows[index] != row) return false
        rows.removeAt(index)
        write(rows)
        return true
    }

    private fun read(): List<Evidence> {
        val backup = File(dir, "${base.name}.bak")
        val pending = File(dir, "${base.name}.new")
        if (!base.exists() && !backup.exists() && !pending.exists()) return emptyList()
        // A first write interrupted before rename could not have been ACKed.
        if (!base.exists() && !backup.exists() && pending.exists()) {
            if (!pending.delete()) throw IOException("failed to discard interrupted first write")
            return emptyList()
        }
        val maximum = HEADER_BYTES + CAPACITY * RECORD_BYTES
        if (base.length() > maximum || backup.length() > maximum || pending.length() > maximum) {
            throw IOException("oversized history")
        }
        val bytes = file.readFully()
        if (bytes.size < HEADER_BYTES) throw IOException("invalid history")
        val input = ByteBuffer.wrap(bytes)
        if (input.int != 0x43514831) throw IOException("invalid history") // CQH1
        val count = input.int
        if (count < 0 || count > CAPACITY || bytes.size != HEADER_BYTES + count * RECORD_BYTES) {
            throw IOException("invalid history")
        }
        fun text(size: Int): String {
            val value = ByteArray(size)
            input.get(value)
            return String(value, US_ASCII)
        }
        val rows = ArrayList<Evidence>(count)
        val keys = HashSet<String>()
        repeat(count) {
            val row = Evidence(text(64), text(36), text(184))
            if (!valid(row) || !keys.add(row.key)) throw IOException("invalid history")
            rows.add(row)
        }
        return rows
    }

    private fun write(rows: List<Evidence>) {
        val buffer = ByteArrayOutputStream(HEADER_BYTES + rows.size * RECORD_BYTES)
        DataOutputStream(buffer).use { output ->
            output.writeInt(0x43514831)
            output.writeInt(rows.size)
            for (row in rows) {
                output.write(row.scope.toByteArray(US_ASCII))
                output.write(row.tagId.toByteArray(US_ASCII))
                output.write(row.report.toByteArray(US_ASCII))
            }
        }
        val expected = buffer.toByteArray()
        val out = file.startWrite()
        try {
            out.write(expected)
            out.flush()
            // AtomicFile.finishWrite logs sync/rename failures; check sync and readback ourselves.
            out.fd.sync()
        } catch (error: Exception) {
            file.failWrite(out)
            throw error
        }
        file.finishWrite(out)
        if (File(dir, "${base.name}.new").exists() || File(dir, "${base.name}.bak").exists()) {
            file.failWrite(out)
            throw IOException("history rename failed")
        }
        if (!file.readFully().contentEquals(expected)) throw IOException("history commit failed")
        // Persist directory entry/rename too; a sync failure must never produce a device ACK.
        val fd = Os.open(dir.absolutePath, OsConstants.O_RDONLY, 0)
        try {
            Os.fsync(fd)
        } finally {
            Os.close(fd)
        }
    }
}
