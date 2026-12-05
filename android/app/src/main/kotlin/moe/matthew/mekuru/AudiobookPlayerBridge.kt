package moe.matthew.mekuru

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Streams linked audiobook files directly from filesystem and SAF URIs. */
class AudiobookPlayerBridge(
    context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {
    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val handler = Handler(Looper.getMainLooper())
    private var player: MediaPlayer? = null
    private var prepared = false
    private var shouldPlay = true
    private var pendingPositionMs = 0
    private var playbackRate = 1f

    private val positionTicker = object : Runnable {
        override fun run() {
            val current = player
            if (prepared && current != null && current.isPlaying) {
                try {
                    channel.invokeMethod("position", current.currentPosition)
                } catch (_: IllegalStateException) {
                    // The player may be completing while the ticker fires.
                }
                handler.postDelayed(this, POSITION_INTERVAL_MS)
            }
        }
    }

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "play" -> play(call, result)
            "pause" -> {
                shouldPlay = false
                if (prepared && player?.isPlaying == true) {
                    player?.pause()
                    player?.let { channel.invokeMethod("position", it.currentPosition) }
                }
                handler.removeCallbacks(positionTicker)
                emitState("paused")
                result.success(null)
            }
            "resume" -> {
                shouldPlay = true
                startIfReady()
                result.success(null)
            }
            "seek" -> {
                pendingPositionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L)
                    .coerceAtLeast(0L)
                    .coerceAtMost(Int.MAX_VALUE.toLong())
                    .toInt()
                seekIfReady()
                result.success(null)
            }
            "setRate" -> {
                playbackRate = (call.argument<Number>("rate")?.toFloat() ?: 1f)
                    .coerceIn(0.5f, 3f)
                applyPlaybackRate()
                result.success(null)
            }
            "dispose" -> {
                releasePlayer()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun play(call: MethodCall, result: MethodChannel.Result) {
        val source = call.argument<String>("source")
        if (source.isNullOrBlank()) {
            result.error("audio_source_missing", "An audio source is required", null)
            return
        }

        releasePlayer()
        pendingPositionMs = (call.argument<Number>("positionMs")?.toLong() ?: 0L)
            .coerceAtLeast(0L)
            .coerceAtMost(Int.MAX_VALUE.toLong())
            .toInt()
        playbackRate = (call.argument<Number>("rate")?.toFloat() ?: 1f)
            .coerceIn(0.5f, 3f)
        shouldPlay = true

        val next = MediaPlayer()
        player = next
        next.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build(),
        )
        next.setOnPreparedListener { ready ->
            if (player !== ready) return@setOnPreparedListener
            prepared = true
            channel.invokeMethod("duration", ready.duration)
            seekIfReady()
            applyPlaybackRate()
            if (shouldPlay) startIfReady() else emitState("paused")
        }
        next.setOnCompletionListener { completed ->
            if (player !== completed) return@setOnCompletionListener
            handler.removeCallbacks(positionTicker)
            channel.invokeMethod("position", completed.duration)
            emitState("completed")
        }
        next.setOnErrorListener { failed, what, extra ->
            if (player === failed) {
                handler.removeCallbacks(positionTicker)
                prepared = false
                channel.invokeMethod("error", "Audio decoder error $what/$extra")
                emitState("stopped")
            }
            true
        }

        try {
            val uri = Uri.parse(source)
            if (uri.scheme == "content" || uri.scheme == "file" ||
                uri.scheme == "android.resource"
            ) {
                next.setDataSource(appContext, uri)
            } else {
                next.setDataSource(File(source).absolutePath)
            }
            next.prepareAsync()
            result.success(null)
        } catch (error: Exception) {
            releasePlayer()
            result.error("audio_source_failed", error.message, null)
        }
    }

    private fun seekIfReady() {
        val current = player ?: return
        if (!prepared) return
        val target = pendingPositionMs.coerceAtMost(current.duration.coerceAtLeast(0))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            current.seekTo(target.toLong(), MediaPlayer.SEEK_CLOSEST)
        } else {
            @Suppress("DEPRECATION")
            current.seekTo(target)
        }
        channel.invokeMethod("position", target)
    }

    private fun applyPlaybackRate() {
        val current = player ?: return
        if (!prepared || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            current.playbackParams = current.playbackParams.setSpeed(playbackRate)
        } catch (_: IllegalStateException) {
            // Keep normal speed if the device's decoder cannot change rate.
        }
    }

    private fun startIfReady() {
        val current = player ?: return
        if (!prepared) return
        try {
            if (!current.isPlaying) current.start()
            handler.removeCallbacks(positionTicker)
            handler.post(positionTicker)
            emitState("playing")
        } catch (_: IllegalStateException) {
            channel.invokeMethod("error", "The audio player is not ready")
        }
    }

    private fun emitState(state: String) {
        channel.invokeMethod("state", state)
    }

    private fun releasePlayer() {
        handler.removeCallbacks(positionTicker)
        prepared = false
        player?.run {
            try {
                reset()
            } catch (_: IllegalStateException) {
                // Release still frees the decoder after a failed preparation.
            }
            release()
        }
        player = null
    }

    fun dispose() {
        releasePlayer()
        channel.setMethodCallHandler(null)
    }

    companion object {
        private const val CHANNEL_NAME = "revooks/audiobook_player"
        private const val POSITION_INTERVAL_MS = 750L
    }
}
