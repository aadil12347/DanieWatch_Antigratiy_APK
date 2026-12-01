package com.daniewatch.native_muxer

import android.content.Context
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Handler
import android.util.Log
import androidx.annotation.OptIn
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/**
 * Ultra-fast TS→MP4 muxer with 3-tier fallback:
 *
 * 1. FAST: Direct MediaExtractor+MediaMuxer (stream copy, ~30-60s)
 * 2. MEDIUM: Transformer with transmuxAudio=true (stream copy, ~1-2min)
 * 3. SLOW: Transformer with transmuxAudio=false (re-encode audio, ~10-20min)
 */
@OptIn(UnstableApi::class)
class TransformerMuxer(private val context: Context) {
    companion object {
        private const val TAG = "TransformerMuxer"
        private const val TIMEOUT = 1800L // 30 min
        private const val IO_BUF = 4 * 1024 * 1024
        private const val MUX_BUF = 8 * 1024 * 1024
    }

    var onProgress: ((String, Double, String, Long) -> Unit)? = null
    private var t0 = 0L
    private fun ms() = System.currentTimeMillis() - t0
    private fun rpt(ph: String, p: Double, m: String) { onProgress?.invoke(ph, p, m, ms()) }

    fun muxSegmentsToMp4(
        segmentDir: String, outputPath: String,
        result: MethodChannel.Result, mainHandler: Handler
    ) {
        t0 = System.currentTimeMillis()
        val dir = File(segmentDir)
        if (!dir.exists() || !dir.isDirectory) throw Exception("Segment dir not found")

        val names = (dir.listFiles() ?: throw Exception("Cannot list dir"))
            .filter { it.isFile && it.length() > 0 && !it.name.endsWith(".part") }
            .map { it.name }.sorted()

        val vInit = mutableListOf<String>(); val vSeg = mutableListOf<String>()
        val aInit = mutableListOf<String>(); val aSeg = mutableListOf<String>()
        for (n in names) { when {
            n.startsWith("v_init_") -> vInit.add(File(segmentDir, n).absolutePath)
            n.startsWith("v_seg_")  -> vSeg.add(File(segmentDir, n).absolutePath)
            n.startsWith("a_init_") -> aInit.add(File(segmentDir, n).absolutePath)
            n.startsWith("a_seg_")  -> aSeg.add(File(segmentDir, n).absolutePath)
        }}
        if (vSeg.isEmpty()) throw Exception("No video segments found")
        val hasAudio = aSeg.isNotEmpty()
        Log.d(TAG, "Muxing: ${vSeg.size} video + ${aSeg.size} audio segments")

        val vExt = if (vInit.isNotEmpty()) "mp4" else "ts"
        val aExt = if (aInit.isNotEmpty()) "mp4" else "ts"
        val vFile = File(segmentDir, "_video_combined.$vExt").absolutePath
        val aFile: String? = if (hasAudio) File(segmentDir, "_audio_combined.$aExt").absolutePath else null

        var method = "direct_remux"
        var directError = ""

        try {
            // ── Phase 1: Parallel binary concat ──
            rpt("concat", 0.0, "preparing")
            if (hasAudio && aFile != null) {
                val ex = Executors.newFixedThreadPool(2)
                try {
                    val vf = ex.submit { binaryConcat(vInit + vSeg, vFile) }
                    val af = ex.submit { binaryConcat(aInit + aSeg, aFile) }
                    vf.get(); af.get()
                } finally {
                    ex.shutdownNow()
                }
            } else {
                binaryConcat(vInit + vSeg, vFile)
            }
            rpt("concat", 1.0, "done")
            Log.d(TAG, "Concat: ${ms()}ms | V:${File(vFile).length()/(1024*1024)}MB" +
                if (aFile != null) " A:${File(aFile).length()/(1024*1024)}MB" else "")

            File(outputPath).let { if (it.exists()) it.delete() }

            // ── Phase 2: 3-tier muxing ──
            // Tier 1: Direct remux (fastest, ~30-60s)
            try {
                rpt("muxing", 0.0, "direct_remux")
                Log.d(TAG, "⚡ Tier 1: Direct remux...")
                if (hasAudio && aFile != null) directRemuxSeparate(vFile, aFile, outputPath)
                else directRemuxSingle(vFile, outputPath)
                rpt("muxing", 1.0, "direct_remux")
                Log.d(TAG, "✅ Direct remux OK in ${ms()}ms")
            } catch (e: Exception) {
                directError = "${e.javaClass.simpleName}: ${e.message}"
                Log.w(TAG, "Tier 1 FAILED: $directError", e)
                File(outputPath).let { if (it.exists()) it.delete() }

                // Tier 2: Transformer with stream-copy audio (fast, ~1-2min)
                method = "transformer_copy"
                try {
                    rpt("muxing", 0.0, "transformer_copy")
                    Log.d(TAG, "⚡ Tier 2: Transformer stream-copy...")
                    transformerMux(vFile, aFile, outputPath, mainHandler, hasAudio, transmuxAudio = true)
                    rpt("muxing", 1.0, "transformer_copy")
                    Log.d(TAG, "✅ Transformer copy OK in ${ms()}ms")
                } catch (e2: Exception) {
                    Log.w(TAG, "Tier 2 FAILED: ${e2.message}", e2)
                    File(outputPath).let { if (it.exists()) it.delete() }

                    // Tier 3: Transformer with audio re-encode (slow but proven, ~10-20min)
                    method = "transformer_reencode"
                    rpt("muxing", 0.0, "transformer_reencode")
                    Log.d(TAG, "🔄 Tier 3: Transformer re-encode...")
                    transformerMux(vFile, aFile, outputPath, mainHandler, hasAudio, transmuxAudio = false)
                    rpt("muxing", 1.0, "transformer_reencode")
                    Log.d(TAG, "✅ Transformer re-encode OK in ${ms()}ms")
                }
            }
        } finally {
            // Guaranteed cleanup of multi-GB intermediate concat files even on failure
            try { File(vFile).let { if (it.exists()) it.delete() } } catch (_: Exception) {}
            try { aFile?.let { File(it).let { f -> if (f.exists()) f.delete() } } } catch (_: Exception) {}
        }

        val out = File(outputPath)
        if (!out.exists() || out.length() < 1024) {
            mainHandler.post { result.error("MUX_ERROR", "Output too small (${out.length()} bytes)", null) }
            return
        }
        val totalSec = ms() / 1000
        val msg = "✅ MP4: ${out.length()/(1024*1024)}MB in ${totalSec}s ($method)" +
            if (directError.isNotEmpty()) " [direct_err: $directError]" else ""
        Log.d(TAG, msg)
        // Send method + error info to Dart for diagnostics
        rpt("complete", 1.0, "$method|$directError")
        mainHandler.post { result.success(outputPath) }
    }

    private fun allocateMuxBuffer(vFmt: MediaFormat, aFmt: MediaFormat?): ByteBuffer {
        val vMax = if (vFmt.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE))
            vFmt.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) else MUX_BUF
        val aMax = if (aFmt != null && aFmt.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE))
            aFmt.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE) else MUX_BUF
        return ByteBuffer.allocate(maxOf(MUX_BUF, vMax, aMax))
    }

    private fun defaultAudioFrameSamples(aFmt: MediaFormat): Long {
        val mime = aFmt.getString(MediaFormat.KEY_MIME)?.lowercase() ?: ""
        return when {
            mime.contains("eac3") || mime.contains("ac3") -> 1536L
            mime.contains("mpeg") -> 1152L
            mime.contains("opus") -> 960L
            else -> 1024L
        }
    }

    // ── Direct Remux: separate video + audio ──
    private fun directRemuxSeparate(videoPath: String, audioPath: String, outputPath: String) {
        val vEx = MediaExtractor(); val aEx = MediaExtractor()
        try {
            vEx.setDataSource(videoPath); aEx.setDataSource(audioPath)
            val vi = findTrack(vEx, "video/"); val ai = findTrack(aEx, "audio/")
            if (vi < 0) throw Exception("No video track found (tracks=${vEx.trackCount})")
            if (ai < 0) throw Exception("No audio track found (tracks=${aEx.trackCount})")
            vEx.selectTrack(vi); aEx.selectTrack(ai)
            val vFmt = vEx.getTrackFormat(vi); val aFmt = aEx.getTrackFormat(ai)
            val rate = if (aFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE))
                aFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE).coerceAtLeast(8000) else 48000
            val frameSamples = defaultAudioFrameSamples(aFmt)
            val frameDurUs = (frameSamples * 1_000_000L / rate).coerceAtLeast(1000L)
            Log.d(TAG, "V:${vFmt.getString(MediaFormat.KEY_MIME)} A:${aFmt.getString(MediaFormat.KEY_MIME)} rate=$rate")

            val initialVPts = vEx.sampleTime
            val initialAPts = aEx.sampleTime
            val sharedTimeline = initialVPts >= 0L && initialAPts >= 0L &&
                kotlin.math.abs(initialVPts - initialAPts) < 10_000_000L
            val vBase = if (sharedTimeline) minOf(initialVPts, initialAPts) else initialVPts.coerceAtLeast(0L)
            val aBase = if (sharedTimeline) minOf(initialVPts, initialAPts) else initialAPts.coerceAtLeast(0L)

            val muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                val mv = muxer.addTrack(vFmt); val ma = muxer.addTrack(aFmt)
                muxer.start()
                val buf = allocateMuxBuffer(vFmt, aFmt); val info = MediaCodec.BufferInfo()

                // Video (PTS normalized to timeline start)
                var vc = 0L
                var lastVPts = 0L
                while (true) {
                    val sz = vEx.readSampleData(buf, 0); if (sz < 0) break
                    val rawPts = vEx.sampleTime
                    val pts = if (rawPts >= 0L) (rawPts - vBase).coerceAtLeast(0L) else lastVPts + 33_333L
                    lastVPts = maxOf(lastVPts, pts)
                    info.set(0, sz, pts, vEx.sampleFlags)
                    muxer.writeSampleData(mv, buf, info); vEx.advance(); vc++
                    if (vc % 1000 == 0L) rpt("muxing", 0.1 + 0.4 * (vc.toDouble() / (vc + 1000)), "direct_remux")
                }
                rpt("muxing", 0.5, "direct_remux")

                // Audio (preserve monotonic PTS when valid; fallback seamlessly on ADTS resets)
                var ac = 0L
                var lastAPts = -1L
                var useSyntheticAudioPts = initialAPts < 0L
                while (true) {
                    val sz = aEx.readSampleData(buf, 0); if (sz < 0) break
                    val rawPts = aEx.sampleTime
                    var pts: Long
                    if (!useSyntheticAudioPts && rawPts >= 0L) {
                        val candidate = (rawPts - aBase).coerceAtLeast(0L)
                        if (lastAPts >= 0L && (candidate <= lastAPts || candidate - lastAPts > 5_000_000L)) {
                            useSyntheticAudioPts = true
                            pts = lastAPts + frameDurUs
                        } else {
                            pts = candidate
                        }
                    } else {
                        useSyntheticAudioPts = true
                        pts = if (lastAPts < 0L) 0L else lastAPts + frameDurUs
                    }
                    lastAPts = pts
                    info.set(0, sz, pts, aEx.sampleFlags)
                    muxer.writeSampleData(ma, buf, info); aEx.advance(); ac++
                    if (ac % 1000 == 0L) rpt("muxing", 0.5 + 0.4 * (ac.toDouble() / (ac + 1000)), "direct_remux")
                }
                Log.d(TAG, "Remuxed: $vc video + $ac audio samples (syntheticAudioPts=$useSyntheticAudioPts)")
                muxer.stop()
            } finally { muxer.release() }
        } finally { vEx.release(); aEx.release() }
    }

    // ── Direct Remux: single muxed input ──
    private fun directRemuxSingle(inputPath: String, outputPath: String) {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(inputPath)
            val vi = findTrack(ex, "video/"); if (vi < 0) throw Exception("No video track")
            val ai = findTrack(ex, "audio/"); val hasA = ai >= 0
            val vFmt = ex.getTrackFormat(vi)
            val aFmt = if (hasA) ex.getTrackFormat(ai) else null
            val rate = if (hasA && aFmt!!.containsKey(MediaFormat.KEY_SAMPLE_RATE))
                aFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE).coerceAtLeast(8000) else 48000
            val frameSamples = if (hasA) defaultAudioFrameSamples(aFmt!!) else 1024L
            val frameDurUs = (frameSamples * 1_000_000L / rate).coerceAtLeast(1000L)

            ex.selectTrack(vi)
            val initialVPts = ex.sampleTime
            var initialAPts = -1L
            if (hasA) {
                ex.unselectTrack(vi)
                ex.selectTrack(ai)
                ex.seekTo(0, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                initialAPts = ex.sampleTime
                ex.unselectTrack(ai)
                ex.selectTrack(vi)
                ex.seekTo(0, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }
            val sharedTimeline = initialVPts >= 0L && initialAPts >= 0L &&
                kotlin.math.abs(initialVPts - initialAPts) < 10_000_000L
            val vBase = if (sharedTimeline) minOf(initialVPts, initialAPts) else initialVPts.coerceAtLeast(0L)
            val aBase = if (sharedTimeline) minOf(initialVPts, initialAPts) else initialAPts.coerceAtLeast(0L)

            val muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            try {
                val mv = muxer.addTrack(vFmt)
                val ma = if (hasA) muxer.addTrack(aFmt!!) else -1
                muxer.start()
                val buf = allocateMuxBuffer(vFmt, aFmt); val info = MediaCodec.BufferInfo()

                var vc = 0L
                var lastVPts = 0L
                while (true) {
                    val sz = ex.readSampleData(buf, 0); if (sz < 0) break
                    val rawPts = ex.sampleTime
                    val pts = if (rawPts >= 0L) (rawPts - vBase).coerceAtLeast(0L) else lastVPts + 33_333L
                    lastVPts = maxOf(lastVPts, pts)
                    info.set(0, sz, pts, ex.sampleFlags)
                    muxer.writeSampleData(mv, buf, info); ex.advance(); vc++
                    if (vc % 1000 == 0L) {
                        val span = if (hasA) 0.4 else 0.8
                        rpt("muxing", 0.1 + span * (vc.toDouble() / (vc + 1000)), "direct_remux")
                    }
                }
                if (hasA) {
                    rpt("muxing", 0.5, "direct_remux")
                    ex.unselectTrack(vi); ex.selectTrack(ai)
                    ex.seekTo(0, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                    var ac = 0L
                    var lastAPts = -1L
                    var useSyntheticAudioPts = initialAPts < 0L
                    while (true) {
                        val sz = ex.readSampleData(buf, 0); if (sz < 0) break
                        val rawPts = ex.sampleTime
                        var pts: Long
                        if (!useSyntheticAudioPts && rawPts >= 0L) {
                            val candidate = (rawPts - aBase).coerceAtLeast(0L)
                            if (lastAPts >= 0L && (candidate <= lastAPts || candidate - lastAPts > 5_000_000L)) {
                                useSyntheticAudioPts = true
                                pts = lastAPts + frameDurUs
                            } else {
                                pts = candidate
                            }
                        } else {
                            useSyntheticAudioPts = true
                            pts = if (lastAPts < 0L) 0L else lastAPts + frameDurUs
                        }
                        lastAPts = pts
                        info.set(0, sz, pts, ex.sampleFlags)
                        muxer.writeSampleData(ma, buf, info); ac++; ex.advance()
                        if (ac % 1000 == 0L) rpt("muxing", 0.5 + 0.4 * (ac.toDouble() / (ac + 1000)), "direct_remux")
                    }
                }
                muxer.stop()
            } finally { muxer.release() }
        } finally { ex.release() }
    }

    // ── Transformer Mux (with progress polling & timeout enforcement) ──
    private fun transformerMux(
        vPath: String, aPath: String?, outPath: String, handler: Handler,
        hasAudio: Boolean, transmuxAudio: Boolean
    ) {
        val latch = CountDownLatch(1); var err: Exception? = null
        var transformer: Transformer? = null
        val methodName = if (transmuxAudio) "transformer_copy" else "transformer_reencode"
        val deadline = System.currentTimeMillis() + TIMEOUT * 1000L

        handler.post {
            try {
                val listener = object : Transformer.Listener {
                    override fun onCompleted(c: Composition, r: ExportResult) {
                        Log.d(TAG, "✅ $methodName done"); latch.countDown()
                    }
                    override fun onError(c: Composition, r: ExportResult, e: ExportException) {
                        Log.e(TAG, "$methodName error: ${e.message}", e); err = e; latch.countDown()
                    }
                }
                val t = Transformer.Builder(context)
                    .setMaxDelayBetweenMuxerSamplesMs(C.TIME_UNSET)
                    .addListener(listener).build()
                transformer = t

                if (hasAudio && aPath != null) {
                    val vi = EditedMediaItem.Builder(
                        MediaItem.fromUri(Uri.fromFile(File(vPath)))
                    ).setRemoveAudio(true).build()
                    val ai = EditedMediaItem.Builder(
                        MediaItem.fromUri(Uri.fromFile(File(aPath)))
                    ).setRemoveVideo(true).build()
                    val comp = Composition.Builder(
                        EditedMediaItemSequence(vi), EditedMediaItemSequence(ai)
                    ).setTransmuxVideo(true).setTransmuxAudio(transmuxAudio).build()
                    t.start(comp, outPath)
                } else {
                    val mi = MediaItem.fromUri(Uri.fromFile(File(vPath)))
                    val ei = EditedMediaItem.Builder(mi).build()
                    val comp = Composition.Builder(
                        EditedMediaItemSequence(ei)
                    ).setTransmuxVideo(true).setTransmuxAudio(transmuxAudio).build()
                    t.start(comp, outPath)
                }
            } catch (e: Exception) { err = e; latch.countDown() }
        }

        // Poll progress every 2 seconds up to TIMEOUT
        val progressHolder = ProgressHolder()
        while (!latch.await(2, TimeUnit.SECONDS)) {
            if (System.currentTimeMillis() > deadline) {
                val t = transformer
                if (t != null) {
                    handler.post {
                        try { t.cancel() } catch (_: Exception) {}
                    }
                }
                throw Exception("$methodName timed out after ${TIMEOUT}s")
            }
            try {
                val t = transformer
                if (t != null) {
                    handler.post {
                        try {
                            val state = t.getProgress(progressHolder)
                            if (state == Transformer.PROGRESS_STATE_AVAILABLE) {
                                val p = progressHolder.progress.toDouble() / 100.0
                                rpt("muxing", p.coerceIn(0.0, 1.0), methodName)
                            }
                        } catch (_: Exception) {}
                    }
                }
            } catch (_: Exception) {}
        }

        if (err != null) throw err!!
    }

    private fun findTrack(ex: MediaExtractor, prefix: String): Int {
        for (i in 0 until ex.trackCount) {
            val m = ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)
            if (m?.startsWith(prefix) == true) return i
        }; return -1
    }

    private fun binaryConcat(paths: List<String>, out: String) {
        FileOutputStream(out).use { os ->
            val buf = ByteArray(IO_BUF)
            for ((i, p) in paths.withIndex()) {
                val f = File(p); if (!f.exists() || f.length() == 0L) continue
                FileInputStream(f).use { inp ->
                    var n: Int; while (inp.read(buf).also { n = it } != -1) os.write(buf, 0, n)
                }
                if (i % 20 == 0) rpt("concat", i.toDouble() / paths.size, "concat")
            }; os.flush()
        }
    }
}
