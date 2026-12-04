package moe.matthew.mekuru

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap

/** On-device Android text-to-speech bridge for the EPUB reader. */
class ReaderTtsBridge(
    context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, TextToSpeech.OnInitListener {
    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val completionIds = ConcurrentHashMap.newKeySet<String>()
    private var tts: TextToSpeech? = TextToSpeech(context.applicationContext, this)
    @Volatile private var initialized = false

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onInit(status: Int) {
        initialized = status == TextToSpeech.SUCCESS
        tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) = Unit

            override fun onDone(utteranceId: String?) {
                val id = utteranceId ?: return
                if (completionIds.remove(id)) {
                    mainHandler.post { channel.invokeMethod("completed", id) }
                }
            }

            @Deprecated("Deprecated by Android")
            override fun onError(utteranceId: String?) {
                notifyError(utteranceId, "Speech engine failed")
            }

            override fun onError(utteranceId: String?, errorCode: Int) {
                notifyError(utteranceId, "Speech engine error $errorCode")
            }
        })
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "speak" -> speak(call, result)
            "stop" -> {
                completionIds.clear()
                tts?.stop()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun speak(call: MethodCall, result: MethodChannel.Result) {
        val engine = tts
        if (!initialized || engine == null) {
            result.error("tts_not_ready", "The device speech engine is not ready", null)
            return
        }
        val text = call.argument<String>("text")?.trim().orEmpty()
        if (text.isEmpty()) {
            result.error("tts_empty_text", "There is no text to read", null)
            return
        }

        val language = call.argument<String>("language")?.trim().orEmpty().ifEmpty { "ja" }
        val locale = Locale.forLanguageTag(language)
        val languageStatus = engine.setLanguage(locale)
        if (languageStatus == TextToSpeech.LANG_MISSING_DATA ||
            languageStatus == TextToSpeech.LANG_NOT_SUPPORTED
        ) {
            result.error("tts_language_unavailable", "No installed voice supports $language", null)
            return
        }

        val utteranceId = call.argument<String>("utteranceId") ?: "reader-${System.nanoTime()}"
        val notifyCompletion = call.argument<Boolean>("notifyCompletion") ?: false
        if (notifyCompletion) completionIds.add(utteranceId)

        val queueMode = if (call.argument<Boolean>("queue") == true) {
            TextToSpeech.QUEUE_ADD
        } else {
            TextToSpeech.QUEUE_FLUSH
        }
        val status = engine.speak(text, queueMode, null, utteranceId)
        if (status == TextToSpeech.ERROR) {
            completionIds.remove(utteranceId)
            result.error("tts_speak_failed", "The speech engine rejected this text", null)
        } else {
            result.success(null)
        }
    }

    private fun notifyError(utteranceId: String?, message: String) {
        val id = utteranceId ?: return
        if (completionIds.remove(id)) {
            mainHandler.post {
                channel.invokeMethod("error", mapOf("utteranceId" to id, "message" to message))
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        completionIds.clear()
        tts?.stop()
        tts?.shutdown()
        tts = null
        initialized = false
    }

    companion object {
        private const val CHANNEL_NAME = "mekuru/reader_tts"
    }
}
