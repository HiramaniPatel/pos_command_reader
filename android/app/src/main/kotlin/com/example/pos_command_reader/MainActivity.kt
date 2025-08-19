package com.example.pos_command_reader

import android.content.Context
import android.nfc.NfcAdapter
import android.nfc.NfcManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.pm.PackageManager

class MainActivity: FlutterActivity() {
    private val CHANNEL = "emv_hce_channel"
    private val NFC_CHANNEL = "emv_nfc_channel"
    private var nfcAdapter: NfcAdapter? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val nfcManager = getSystemService(Context.NFC_SERVICE) as NfcManager
        nfcAdapter = nfcManager.defaultAdapter

        // HCE Method Channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isHCESupported" -> {
                    // Your existing isHCESupported implementation
                    val isSupported = packageManager.hasSystemFeature(PackageManager.FEATURE_NFC_HOST_CARD_EMULATION)
                    result.success(isSupported)
                }
                "startHCE" -> {
                    startHCE()
                    result.success(null)
                }
                "stopHCE" -> {
                    stopHCE()
                    result.success(null)
                }
                "sendResponse" -> {
                    val response = call.argument<String>("response")
                    if (response != null) {
                        EMVHCEService.setLastResponse(response)
                        result.success(null)
                    } else {
                        result.error("INVALID_RESPONSE", "Response cannot be null", null)
                    }
                }
                "updateResponseCache" -> {
                    val responses = call.argument<Map<String, String>>("responses")
                    if (responses != null) {
                        EMVHCEService.updateResponseCache(responses)
                        result.success(null)
                    } else {
                        result.error("INVALID_CACHE", "Response cache cannot be null", null)
                    }
                }
                "enableNativeLogging" -> {
                    val sessionId = call.argument<String>("sessionId")
                    val cardType = call.argument<String>("cardType")
                    if (sessionId != null && cardType != null) {
                        EMVHCEService.enableLogging(sessionId, cardType)
                        result.success(null)
                    } else {
                        result.error("INVALID_PARAMS", "Missing logging parameters", null)
                    }
                }
                // NEW: Disable native logging
                "disableNativeLogging" -> {
                    EMVHCEService.disableLogging()
                    result.success(null)
                }
                "startTransaction" -> {
                    val transactionId = call.argument<String>("transactionId")
                    val amount = call.argument<String>("amount")
                    val merchant = call.argument<String>("merchant")

                    if (transactionId != null && amount != null && merchant != null) {
                        EMVHCEService.startTransaction(transactionId, amount, merchant)
                        result.success(null)
                    } else {
                        result.error("INVALID_PARAMS", "Missing transaction parameters", null)
                    }
                }
                "endTransaction" -> {
                    val status = call.argument<String>("status") ?: "ENDED"
                    val reason = call.argument<String>("reason") ?: ""
                    EMVHCEService.endTransaction(status, reason)
                    result.success(null)
                }
                "enableDynamicMode" -> {
                    EMVHCEService.enableDynamicMode()
                    result.success(null)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        // NFC Method Channel (for card reading)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NFC_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isNFCAvailable" -> {
                    result.success(nfcAdapter != null && nfcAdapter!!.isEnabled)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        // Set up communication with HCE service
        EMVHCEService.setMethodChannel(
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        )
    }

    private fun startHCE() {
        // HCE is automatically started when the service is enabled in manifest
        // No explicit start needed, just ensure NFC is enabled
    }

    private fun stopHCE() {
        // HCE cannot be explicitly stopped, it's managed by the system
        // The service will be deactivated when the app is not in foreground
    }
}
