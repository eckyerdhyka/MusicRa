package com.musicra.app

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.floor

/**
 * Decodes a song (WebM/Opus, M4A/AAC or anything else Android plays) into the
 * 16 kHz mono 16-bit WAV that whisper.cpp reads, with Android's own decoders.
 */
object WavDecoder {
    private const val OUT_RATE = 16000
    private const val TIMEOUT_US = 10_000L

    /** Writes [output] and returns the audio length in seconds. */
    fun toWav16kMono(input: String, output: String): Double {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        val file = File(output)
        var dataBytes = 0L
        try {
            extractor.setDataSource(input)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: throw IllegalArgumentException("No audio track in $input")
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            val decoder = MediaCodec.createDecoderByType(format.getString(MediaFormat.KEY_MIME)!!)
            codec = decoder
            decoder.configure(format, null, null, 0)
            decoder.start()

            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var floatPcm = false
            val resampler = Resampler(OUT_RATE)
            val info = MediaCodec.BufferInfo()

            BufferedOutputStream(FileOutputStream(file)).use { out ->
                out.write(ByteArray(44)) // WAV header, written once the length is known
                var inputDone = false
                var outputDone = false
                while (!outputDone) {
                    if (!inputDone) {
                        val inIndex = decoder.dequeueInputBuffer(TIMEOUT_US)
                        if (inIndex >= 0) {
                            val buffer = decoder.getInputBuffer(inIndex)!!
                            val size = extractor.readSampleData(buffer, 0)
                            if (size < 0) {
                                decoder.queueInputBuffer(inIndex, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                decoder.queueInputBuffer(inIndex, 0, size, extractor.sampleTime, 0)
                                extractor.advance()
                            }
                        }
                    }
                    val outIndex = decoder.dequeueOutputBuffer(info, TIMEOUT_US)
                    if (outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val f = decoder.outputFormat
                        rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        floatPcm = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                            f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                    } else if (outIndex >= 0) {
                        if (info.size > 0) {
                            val buffer = decoder.getOutputBuffer(outIndex)!!
                            buffer.position(info.offset)
                            buffer.limit(info.offset + info.size)
                            val pcm = resampler.feed(buffer.order(ByteOrder.LITTLE_ENDIAN), channels, rate, floatPcm)
                            out.write(pcm)
                            dataBytes += pcm.size
                        }
                        decoder.releaseOutputBuffer(outIndex, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) outputDone = true
                    }
                }
            }
        } finally {
            try {
                codec?.stop()
            } catch (_: Exception) {
            }
            codec?.release()
            extractor.release()
        }
        writeHeader(file, dataBytes)
        return dataBytes / 2.0 / OUT_RATE
    }

    private fun writeHeader(file: File, dataBytes: Long) {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray())
            putInt((36 + dataBytes).toInt())
            put("WAVE".toByteArray())
            put("fmt ".toByteArray())
            putInt(16) // PCM chunk size
            putShort(1.toShort()) // PCM
            putShort(1.toShort()) // mono
            putInt(OUT_RATE)
            putInt(OUT_RATE * 2) // bytes per second
            putShort(2.toShort()) // block align
            putShort(16.toShort()) // bits per sample
            put("data".toByteArray())
            putInt(dataBytes.toInt())
        }
        RandomAccessFile(file, "rw").use { it.write(header.array()) }
    }

    /** Down-mixes to mono and resamples by linear interpolation, chunk by chunk. */
    private class Resampler(private val outRate: Int) {
        /** Position of the next output sample, in input frames from the chunk start. */
        private var pos = 0.0
        private var previous = 0f
        private var hasPrevious = false

        fun feed(buffer: ByteBuffer, channels: Int, inRate: Int, isFloat: Boolean): ByteArray {
            val bytesPerSample = if (isFloat) 4 else 2
            val frames = buffer.remaining() / bytesPerSample / channels
            if (frames == 0) return ByteArray(0)
            val mono = FloatArray(frames)
            for (i in 0 until frames) {
                var sum = 0f
                for (c in 0 until channels) {
                    sum += if (isFloat) buffer.float else buffer.short / 32768f
                }
                mono[i] = sum / channels
            }
            val step = inRate.toDouble() / outRate
            val out = ByteBuffer.allocate(((frames / step).toInt() + 2) * 2).order(ByteOrder.LITTLE_ENDIAN)
            while (true) {
                val i0 = floor(pos).toInt()
                if (i0 + 1 >= frames) break
                val a = if (i0 < 0) (if (hasPrevious) previous else mono[0]) else mono[i0]
                val b = mono[i0 + 1]
                val v = (a + (b - a) * (pos - i0).toFloat()).coerceIn(-1f, 1f)
                out.putShort((v * 32767f).toInt().toShort())
                pos += step
            }
            previous = mono[frames - 1]
            hasPrevious = true
            pos -= frames
            return out.array().copyOf(out.position())
        }
    }
}
