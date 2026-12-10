package com.kampza.rider

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.os.Build
import android.os.IBinder
import android.os.Looper
import androidx.core.app.NotificationCompat
import com.google.android.gms.location.*
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class TrackingService : Service() {
    companion object { const val EXTRA_CONFIG = "tracking_config"; private const val CHANNEL = "kampza_rider_tracking"; private const val NOTIFICATION_ID = 714 }
    private val io = Executors.newSingleThreadExecutor()
    private lateinit var fused: FusedLocationProviderClient
    private var callback: LocationCallback? = null
    private var config = JSONObject()
    private var accessToken = ""
    private var refreshToken = ""
    private var assignmentId = ""
    private var lastSent = 0L

    override fun onCreate() {
        super.onCreate()
        fused = LocationServices.getFusedLocationProviderClient(this)
        createChannel()
        val notification = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle("KAMPZA delivery tracking is active")
            .setContentText("Sharing your location while you are online.")
            .setOngoing(true).setPriority(NotificationCompat.PRIORITY_LOW).build()
        if (Build.VERSION.SDK_INT >= 29) startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
        else startForeground(NOTIFICATION_ID, notification)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val raw = intent?.getStringExtra(EXTRA_CONFIG) ?: getSharedPreferences("rider_tracking", MODE_PRIVATE).getString(EXTRA_CONFIG, null)
        if (!raw.isNullOrBlank()) {
            getSharedPreferences("rider_tracking", MODE_PRIVATE).edit().putString(EXTRA_CONFIG, raw).apply()
            config = JSONObject(raw)
            accessToken = config.optString("access_token")
            refreshToken = config.optString("refresh_token")
            assignmentId = config.optString("assignment_id")
            beginUpdates()
        }
        return START_STICKY
    }

    private fun beginUpdates() {
        try {
            callback?.let { fused.removeLocationUpdates(it) }
            val request = LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 10000L)
                .setMinUpdateIntervalMillis(5000L).setMinUpdateDistanceMeters(15f).build()
            callback = object : LocationCallback() {
                override fun onLocationResult(result: LocationResult) {
                    val loc = result.lastLocation ?: return
                    if (System.currentTimeMillis() - lastSent < 7000L) return
                    lastSent = System.currentTimeMillis()
                    io.execute { sendLocation(loc) }
                }
            }
            fused.requestLocationUpdates(request, callback!!, Looper.getMainLooper())
        } catch (_: SecurityException) { stopSelf() }
    }

    private fun sendLocation(location: Location) {
        val lat = location.latitude; val lng = location.longitude
        val body = JSONObject().put("p_lat", lat).put("p_lng", lng).put("p_accuracy", location.accuracy)
        var response = rpc("update_delivery_partner_location", body)
        if (response == 401) {
            if (refreshSession()) response = rpc("update_delivery_partner_location", body)
        }
        if (response in 200..299 && assignmentId.isNotBlank()) {
            val delivery = JSONObject().put("p_assignment_id", assignmentId)
                .put("p_lat", lat).put("p_lng", lng).put("p_accuracy", location.accuracy)
                .put("p_heading", if (location.hasBearing()) location.bearing else JSONObject.NULL)
                .put("p_speed", if (location.hasSpeed()) location.speed else JSONObject.NULL)
            var saved = rpc("save_delivery_location", delivery)
            if (saved == 401 && refreshSession()) saved = rpc("save_delivery_location", delivery)
        }
    }

    private fun rpc(name: String, payload: JSONObject): Int {
        return try {
            val base = config.getString("url").trimEnd('/')
            val conn = (URL("$base/rest/v1/rpc/$name").openConnection() as HttpURLConnection)
            conn.requestMethod = "POST"; conn.connectTimeout = 12000; conn.readTimeout = 12000
            conn.setRequestProperty("apikey", config.getString("anon"))
            conn.setRequestProperty("Authorization", "Bearer $accessToken")
            conn.setRequestProperty("Content-Type", "application/json")
            conn.doOutput = true
            conn.outputStream.use { it.write(payload.toString().toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            try { (if (code in 200..299) conn.inputStream else conn.errorStream)?.close() } catch (_: Exception) {}
            conn.disconnect(); code
        } catch (_: Exception) { 0 }
    }

    private fun refreshSession(): Boolean {
        return try {
            val base = config.getString("url").trimEnd('/')
            val conn = (URL("$base/auth/v1/token?grant_type=refresh_token").openConnection() as HttpURLConnection)
            conn.requestMethod = "POST"; conn.connectTimeout = 12000; conn.readTimeout = 12000
            conn.setRequestProperty("apikey", config.getString("anon"))
            conn.setRequestProperty("Content-Type", "application/json")
            conn.doOutput = true
            conn.outputStream.use { it.write(JSONObject().put("refresh_token", refreshToken).toString().toByteArray(Charsets.UTF_8)) }
            if (conn.responseCode !in 200..299) { conn.disconnect(); return false }
            val data = JSONObject(conn.inputStream.bufferedReader().use { it.readText() })
            accessToken = data.optString("access_token", accessToken)
            refreshToken = data.optString("refresh_token", refreshToken)
            conn.disconnect(); true
        } catch (_: Exception) { false }
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            val channel = NotificationChannel(CHANNEL, "KAMPZA Rider location", NotificationManager.IMPORTANCE_LOW)
            getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
        }
    }

    override fun onDestroy() {
        callback?.let { fused.removeLocationUpdates(it) }
        io.shutdown()
        super.onDestroy()
    }
    override fun onBind(intent: Intent?): IBinder? = null
}
