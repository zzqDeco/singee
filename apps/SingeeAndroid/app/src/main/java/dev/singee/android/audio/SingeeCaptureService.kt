// SPDX-License-Identifier: Apache-2.0

package dev.singee.android.audio

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import dev.singee.android.R
import dev.singee.android.i18n.SingeeI18n
import kotlinx.coroutines.flow.StateFlow
import uniffi.singee_bridge.AccompanimentMode
import uniffi.singee_bridge.ProjectSummary

/**
 * Foreground service hosting `MediaProjection` (`AudioPlaybackCaptureConfiguration`) and
 * microphone capture so split-track recording continues uninterrupted when the singer switches
 * to a music or video app on Android 10+ (API 29+).
 */
class SingeeCaptureService : Service() {
    inner class LocalBinder : Binder() {
        fun service(): SingeeCaptureService = this@SingeeCaptureService
    }

    private val binder = LocalBinder()
    private lateinit var engine: AndroidSplitTrackEngine
    private var i18n: SingeeI18n? = null
    private var mediaProjection: MediaProjection? = null
    private var projectionCallback: MediaProjection.Callback? = null
    private var onProjectionRevoked: (() -> Unit)? = null

    val telemetry: StateFlow<AndroidAudioTelemetry>
        get() = engine.telemetry

    override fun onCreate() {
        super.onCreate()
        i18n = SingeeI18n(applicationContext)
        engine = AndroidSplitTrackEngine(applicationContext)
        ensureNotificationChannel()
    }

    private fun activeI18n(): SingeeI18n =
        i18n ?: SingeeI18n(applicationContext).also { i18n = it }

    fun setI18n(provider: SingeeI18n) {
        i18n = provider
        refreshNotificationLocalization()
    }

    fun refreshNotificationLocalization() {
        ensureNotificationChannel()
        val active = mediaProjection != null ||
            (::engine.isInitialized && (engine.telemetry.value.isRecording || engine.telemetry.value.isMonitoring))
        if (active) {
            runCatching {
                val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                manager.notify(NOTIFICATION_ID, buildNotification(withMediaProjection = mediaProjection != null))
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        clearMediaProjection()
        engine.release()
        super.onDestroy()
    }

    fun setProjectionRevokedListener(listener: (() -> Unit)?) {
        onProjectionRevoked = listener
    }

    fun setMode(mode: AccompanimentMode) {
        engine.setMode(mode)
    }

    fun setBgmPlaybackGain(gain: Float) {
        engine.setBgmPlaybackGain(gain)
    }

    fun setLoadedAccompaniment(decoded: DecodedAccompaniment?) {
        engine.setLoadedAccompaniment(decoded)
    }

    fun hasMediaProjection(): Boolean = engine.hasMediaProjection()

    fun hasLoadedAccompaniment(): Boolean = engine.hasLoadedAccompaniment()

    /**
     * Promotes this service to foreground with `mediaProjection|microphone` type BEFORE acquiring
     * `MediaProjection`, and registers the mandatory Android 14+ revocation callback.
     */
    fun attachMediaProjection(resultCode: Int, data: Intent): Boolean {
        clearMediaProjection()
        startCaptureForeground(withMediaProjection = true)

        val projectionManager = getSystemService(Context.MEDIA_PROJECTION_SERVICE) as MediaProjectionManager
        val projection = projectionManager.getMediaProjection(resultCode, data) ?: return false
        val callback = object : MediaProjection.Callback() {
            override fun onStop() {
                engine.setMediaProjection(null)
                mediaProjection = null
                projectionCallback = null
                onProjectionRevoked?.invoke()
            }
        }
        projection.registerCallback(callback, Handler(Looper.getMainLooper()))
        mediaProjection = projection
        projectionCallback = callback
        engine.setMediaProjection(projection)
        return true
    }

    fun clearMediaProjection() {
        val current = mediaProjection
        val cb = projectionCallback
        mediaProjection = null
        projectionCallback = null
        engine.setMediaProjection(null)
        if (current != null) {
            if (cb != null) {
                runCatching { current.unregisterCallback(cb) }
            }
            runCatching { current.stop() }
        }
        if (!engine.telemetry.value.isRecording) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
    }

    fun startLevelPreview() {
        startCaptureForeground(withMediaProjection = mediaProjection != null)
        engine.startLevelPreview()
    }

    fun stopLevelPreview() {
        engine.stopLevelPreview()
        if (mediaProjection == null) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
    }

    fun startRecording(parentDir: String, projectId: String, createdAt: String) {
        startCaptureForeground(withMediaProjection = mediaProjection != null)
        engine.startRecording(parentDir = parentDir, projectId = projectId, createdAt = createdAt)
    }

    fun stopRecording(): ProjectSummary? {
        val summary = engine.stopRecording()
        if (mediaProjection == null) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        }
        return summary
    }

    private fun startCaptureForeground(withMediaProjection: Boolean) {
        val notification = buildNotification(withMediaProjection)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val serviceType = if (withMediaProjection) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION or
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            } else {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            startForeground(NOTIFICATION_ID, notification, serviceType)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun ensureNotificationChannel() {
        val strings = activeI18n()
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            strings.str(R.string.notification_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = strings.str(R.string.notification_channel_desc)
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(withMediaProjection: Boolean): Notification {
        val strings = activeI18n()
        val text = if (withMediaProjection) {
            strings.str(R.string.notification_capture_running_system)
        } else {
            strings.str(R.string.notification_capture_running_mic)
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(strings.str(R.string.app_name))
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setOngoing(true)
            .setSilent(true)
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "singee_capture_channel"
        private const val NOTIFICATION_ID = 4801
    }
}
