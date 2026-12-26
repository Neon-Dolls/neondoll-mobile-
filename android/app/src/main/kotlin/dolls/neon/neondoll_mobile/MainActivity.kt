package dolls.neon.neondoll_mobile

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.VpnService
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.Config
import com.wireguard.crypto.KeyPair
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayInputStream
import java.nio.charset.StandardCharsets

class MainActivity : FlutterActivity(), LocationListener {
    private lateinit var backend: GoBackend
    private val tunnel = BodyTunnel()
    private var pendingConfig: String? = null
    private var pendingResult: MethodChannel.Result? = null
    private var eventSink: EventChannel.EventSink? = null
    private var tunnelEventSink: EventChannel.EventSink? = null
    private var locations: LocationManager? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        backend = GoBackend(applicationContext)
        locations = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        MethodChannel(engine.dartExecutor.binaryMessenger, "dolls.neon/body_platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "generateWireGuardKey" -> {
                    val keys = KeyPair()
                    result.success(mapOf("privateKey" to keys.privateKey.toBase64(), "publicKey" to keys.publicKey.toBase64()))
                }
                "tunnelUp" -> requestTunnel(call.argument<String>("config") ?: "", result)
                "tunnelDown" -> setTunnelDown(result)
                "tunnelState" -> result.success(backend.getState(tunnel).name.lowercase())
                "currentLocation" -> currentLocation(result)
                "startLocationObservations" -> startObserving(result)
                "stopLocationObservations" -> { locations?.removeUpdates(this); result.success(true) }
                else -> result.notImplemented()
            }
        }
        EventChannel(engine.dartExecutor.binaryMessenger, "dolls.neon/location_events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { eventSink = sink }
            override fun onCancel(arguments: Any?) { eventSink = null }
        })
        EventChannel(engine.dartExecutor.binaryMessenger, "dolls.neon/tunnel_events").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink) { tunnelEventSink = sink; sink.success(backend.getState(tunnel).name.lowercase()) }
            override fun onCancel(arguments: Any?) { tunnelEventSink = null }
        })
    }

    private fun requestTunnel(config: String, result: MethodChannel.Result) {
        if (config.isBlank()) return result.error("invalid_config", "WireGuard config is required", null)
        val prepare = VpnService.prepare(this)
        if (prepare != null) {
            pendingConfig = config; pendingResult = result
            startActivityForResult(prepare, VPN_REQUEST)
        } else startTunnel(config, result)
    }

    private fun startTunnel(text: String, result: MethodChannel.Result) {
        try {
            val parsed = Config.parse(ByteArrayInputStream(text.toByteArray(StandardCharsets.UTF_8)))
            backend.setState(tunnel, Tunnel.State.UP, parsed)
            result.success(true)
        } catch (error: Exception) { result.error("tunnel_failed", error.message, null) }
    }

    private fun setTunnelDown(result: MethodChannel.Result) {
        try { backend.setState(tunnel, Tunnel.State.DOWN, null); result.success(true) }
        catch (error: Exception) { result.error("tunnel_failed", error.message, null) }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == VPN_REQUEST) {
            val result = pendingResult ?: return
            val config = pendingConfig
            pendingResult = null; pendingConfig = null
            if (resultCode != Activity.RESULT_OK || config == null) result.error("vpn_denied", "VPN permission denied", null)
            else startTunnel(config, result)
        }
    }

    private fun finePermitted() = ActivityCompat.checkSelfPermission(this, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
    private fun coarsePermitted() = ActivityCompat.checkSelfPermission(this, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    private fun currentLocation(result: MethodChannel.Result) {
        if (!finePermitted() && !coarsePermitted()) {
            ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION), LOCATION_REQUEST)
            return result.error("permission_required", "Location permission requested; retry after granting", null)
        }
        val manager = locations ?: return result.error("unavailable", "Location service unavailable", null)
        val now = System.currentTimeMillis()
        val best = manager.getProviders(true).mapNotNull { manager.getLastKnownLocation(it) }.filter { now - it.time <= LOCATION_CACHE_MAX_AGE_MS }.maxByOrNull { it.time }
        if (best != null) return result.success(locationMap(best))
        val provider = when {
            manager.isProviderEnabled(LocationManager.GPS_PROVIDER) -> LocationManager.GPS_PROVIDER
            manager.isProviderEnabled(LocationManager.NETWORK_PROVIDER) -> LocationManager.NETWORK_PROVIDER
            else -> return result.error("unavailable", "No location provider enabled", null)
        }
        var completed = false
        val listener = object : LocationListener {
            override fun onLocationChanged(value: Location) { if (!completed) { completed = true; result.success(locationMap(value)) } }
            override fun onProviderEnabled(provider: String) {}
            override fun onProviderDisabled(provider: String) {}
            @Deprecated("Deprecated in Android") override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
        }
        manager.requestSingleUpdate(provider, listener, Looper.getMainLooper())
        Handler(Looper.getMainLooper()).postDelayed({ if (!completed) { completed = true; manager.removeUpdates(listener); result.error("unavailable", "Timed out acquiring location", null) } }, LOCATION_TIMEOUT_MS)
    }

    private fun startObserving(result: MethodChannel.Result) {
        if (!finePermitted() && !coarsePermitted()) return result.error("permission_denied", "Location permission denied", null)
        val manager = locations ?: return result.error("unavailable", "Location service unavailable", null)
        val provider = if (manager.isProviderEnabled(LocationManager.GPS_PROVIDER)) LocationManager.GPS_PROVIDER else LocationManager.NETWORK_PROVIDER
        manager.requestLocationUpdates(provider, 15_000L, 10f, this)
        result.success(true)
    }

    override fun onLocationChanged(value: Location) { eventSink?.success(locationMap(value)) }
    override fun onProviderEnabled(provider: String) {}
    override fun onProviderDisabled(provider: String) {}
    @Deprecated("Deprecated in Android") override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}

    private fun locationMap(value: Location) = mapOf(
        "latitude" to value.latitude, "longitude" to value.longitude,
        "accuracyMeters" to value.accuracy.toDouble(),
        "observedAt" to java.time.Instant.ofEpochMilli(value.time).toString()
    )

    private inner class BodyTunnel : Tunnel {
        override fun getName() = "neondoll"
        override fun onStateChange(newState: Tunnel.State) { runOnUiThread { tunnelEventSink?.success(newState.name.lowercase()) } }
    }

    companion object { const val VPN_REQUEST = 7021; const val LOCATION_REQUEST = 7022; const val LOCATION_TIMEOUT_MS = 12_000L; const val LOCATION_CACHE_MAX_AGE_MS = 30_000L }
}
