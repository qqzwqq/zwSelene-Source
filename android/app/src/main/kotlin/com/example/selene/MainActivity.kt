package org.moontechlab.selene

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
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
    private var pipReceiverRegistered = false

    private val pipActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val command = when (intent?.action) {
                ACTION_PLAY -> "play"
                ACTION_PAUSE -> "pause"
                ACTION_PREVIOUS -> "previous"
                ACTION_NEXT -> "next"
                else -> return
            }
            // 只向当前 Flutter engine 发送控制事件，不启动/恢复 Activity。
            pipChannel?.invokeMethod("action", command)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        registerPipActionReceiver()
    }

    private fun registerPipActionReceiver() {
        if (pipReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(ACTION_PLAY)
            addAction(ACTION_PAUSE)
            addAction(ACTION_PREVIOUS)
            addAction(ACTION_NEXT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(pipActionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(pipActionReceiver, filter)
        }
        pipReceiverRegistered = true
    }

    override fun onDestroy() {
        if (pipReceiverRegistered) {
            unregisterReceiver(pipActionReceiver)
            pipReceiverRegistered = false
        }
        pipChannel = null
        super.onDestroy()
    }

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
                android.R.drawable.ic_media_previous,
                "Previous episode",
                ACTION_PREVIOUS,
                101,
                hasPrevious
            ),
            createAction(
                if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (isPlaying) "Pause" else "Play",
                ACTION_PAUSE.takeIf { isPlaying } ?: ACTION_PLAY,
                100,
                true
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
        // Broadcast PendingIntent delivers the command without bringing MainActivity
        // out of PiP. An explicit package scope plus a non-exported receiver keeps it
        // inside this app.
        val intent = Intent(action).setPackage(packageName)
        val pendingIntent = PendingIntent.getBroadcast(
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

    companion object {
        private const val ACTION_PLAY = "org.moontechlab.selene.PIP_PLAY"
        private const val ACTION_PAUSE = "org.moontechlab.selene.PIP_PAUSE"
        private const val ACTION_PREVIOUS = "org.moontechlab.selene.PIP_PREVIOUS"
        private const val ACTION_NEXT = "org.moontechlab.selene.PIP_NEXT"
    }
}
