package org.moontechlab.selene

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Rational
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "org.moontechlab.selene/pip_controls"
    private var pipChannel: MethodChannel? = null
    private var isPlaying = true
    private var hasPrevious = false
    private var hasNext = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        pipChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        pipChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "setActions" -> {
                    isPlaying = call.argument<Boolean>("isPlaying") ?: isPlaying
                    hasPrevious = call.argument<Boolean>("hasPrevious") ?: false
                    hasNext = call.argument<Boolean>("hasNext") ?: false
                    updatePipActions()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun updatePipActions() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val actions = arrayListOf(
            createAction(
                if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (isPlaying) "Pause" else "Play",
                if (isPlaying) ACTION_PAUSE else ACTION_PLAY,
                100,
                true
            ),
            createAction(
                android.R.drawable.ic_media_previous,
                "Previous episode",
                ACTION_PREVIOUS,
                101,
                hasPrevious
            ),
            createAction(
                android.R.drawable.ic_media_next,
                "Next episode",
                ACTION_NEXT,
                102,
                hasNext
            )
        )
        try {
            setPictureInPictureParams(
                PictureInPictureParams.Builder()
                    .setAspectRatio(Rational(16, 9))
                    .setActions(actions)
                    .build()
            )
        } catch (error: IllegalStateException) {
            // The same actions are applied again after the PiP transition starts.
        }
    }

    private fun createAction(
        iconRes: Int,
        title: String,
        action: String,
        requestCode: Int,
        enabled: Boolean
    ): RemoteAction {
        val intent = Intent(this, MainActivity::class.java).apply {
            this.action = action
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val pendingIntent = PendingIntent.getActivity(
            this, requestCode, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        return RemoteAction(
            Icon.createWithResource(this, iconRes),
            title,
            title,
            pendingIntent
        ).apply {
            isEnabled = enabled
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        when (intent.action) {
            ACTION_PLAY -> pipChannel?.invokeMethod("action", "play")
            ACTION_PAUSE -> pipChannel?.invokeMethod("action", "pause")
            ACTION_PREVIOUS -> pipChannel?.invokeMethod("action", "previous")
            ACTION_NEXT -> pipChannel?.invokeMethod("action", "next")
        }
        intent.action = null
    }

    companion object {
        private const val ACTION_PLAY = "org.moontechlab.selene.PIP_PLAY"
        private const val ACTION_PAUSE = "org.moontechlab.selene.PIP_PAUSE"
        private const val ACTION_PREVIOUS = "org.moontechlab.selene.PIP_PREVIOUS"
        private const val ACTION_NEXT = "org.moontechlab.selene.PIP_NEXT"
    }
}
