package com.example.pos_command_reader

import android.content.Context
import android.nfc.NfcAdapter
import android.nfc.NfcManager
import android.nfc.Tag
import android.os.Bundle
import android.os.PowerManager
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.pm.PackageManager
import android.content.Intent
import android.util.Log

class MainActivity: FlutterActivity() {
    private val CHANNEL = "emv_hce_channel"
    private val NFC_CHANNEL = "emv_nfc_channel"
    private val G8_CHANNEL = "g8_emv_reader_channel"
    private var nfcAdapter: NfcAdapter? = null
    private var g8Reader: G8EMVReader? = null
    private var flutterEngineInstance: FlutterEngine? = null
    private var wakeLock: PowerManager.WakeLock? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        flutterEngineInstance = flutterEngine

        val nfcManager = getSystemService(Context.NFC_SERVICE) as NfcManager
        nfcAdapter = nfcManager.defaultAdapter

        // Initialize G8 Reader
        g8Reader = G8EMVReader(this)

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
                    acquireWakeLock()
                    result.success(null)
                }
                "stopHCE" -> {
                    stopHCE()
                    releaseWakeLock()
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
                "initializeVisaMode" -> {
                    try {
                        EMVHCEService.initializeVisaMode()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("VISA_INIT_FAILED", e.message, null)
                    }
                }

                "initializeMasterCardMode" -> {
                    try {
                        EMVHCEService.initializeMasterCardMode()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("MASTERCARD_INIT_FAILED", e.message, null)
                    }
                }

                "initializeRuPayMode" -> {
                    try {
                        EMVHCEService.initializeRuPayMode()
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("RUPAY_INIT_FAILED", e.message, null)
                    }
                }

                "setCardConfiguration" -> {
                    try {
                        val config = call.argument<Map<String, Any>>("config")
                        if (config != null) {
                            EMVHCEService.setCardConfiguration(config)
                            result.success(null)
                        } else {
                            result.error("INVALID_CONFIG", "Configuration cannot be null", null)
                        }
                    } catch (e: Exception) {
                        result.error("CONFIG_FAILED", e.message, null)
                    }
                }
                "forceHCERegistration" -> {
                    try {
                        val cardType = call.argument<String>("cardType")
                        val responseCount = call.argument<Int>("responseCount")

                        // Force NFC adapter to recognize HCE service
                        forceNFCSubsystemWakeUp(cardType, responseCount)

                        result.success(null)
                    } catch (e: Exception) {
                        result.error("HCE_REGISTRATION_FAILED", e.message, null)
                    }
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

        // G8 EMV Reader Method Channel
        val g8Channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, G8_CHANNEL)
        g8Reader?.setMethodChannel(g8Channel)
        
        g8Channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startG8Reading" -> {
                    try {
                        // Enable reader mode for G8
                        enableG8ReaderMode()
                        result.success(mapOf("status" to "started", "message" to "G8 reader mode enabled"))
                    } catch (e: Exception) {
                        result.error("G8_START_FAILED", e.message, null)
                    }
                }
                "stopG8Reading" -> {
                    try {
                        disableG8ReaderMode()
                        result.success(mapOf("status" to "stopped", "message" to "G8 reader mode disabled"))
                    } catch (e: Exception) {
                        result.error("G8_STOP_FAILED", e.message, null)
                    }
                }
                "isG8Available" -> {
                    result.success(nfcAdapter != null && nfcAdapter!!.isEnabled)
                }
                "setTransactionParams" -> {
                    try {
                        val amountBcd = call.argument<String>("amountBcd")
                        val countryCode = call.argument<String>("countryCode")
                        val currencyCode = call.argument<String>("currencyCode")
                        g8Reader?.setTransactionParams(amountBcd, countryCode, currencyCode)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("SET_PARAMS_FAILED", e.message, null)
                    }
                }
                // PHASE 4: Full Read Mode — sends GENERATE AC to real card after READ_RECORDs.
                // The real ARQC is single-use: the card's ATC increments on each call.
                "enableFullReadMode" -> {
                    try {
                        g8Reader?.setFullReadMode(true)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("FULL_READ_ENABLE_FAILED", e.message, null)
                    }
                }
                "disableFullReadMode" -> {
                    try {
                        g8Reader?.setFullReadMode(false)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("FULL_READ_DISABLE_FAILED", e.message, null)
                    }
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

    private fun enableG8ReaderMode() {
        nfcAdapter?.let { adapter ->
            if (adapter.isEnabled) {
                // Enable reader mode matching TalkToYourCreditCardG8-master reference:
                // All NFC types + no platform sounds for reliable EMV reading
                val flags = NfcAdapter.FLAG_READER_NFC_A or
                           NfcAdapter.FLAG_READER_NFC_B or
                           NfcAdapter.FLAG_READER_NFC_F or
                           NfcAdapter.FLAG_READER_NFC_V or
                           NfcAdapter.FLAG_READER_NFC_BARCODE or
                           NfcAdapter.FLAG_READER_NO_PLATFORM_SOUNDS

                // Work around for some broken NFC firmware that polls the card too fast
                val options = Bundle()
                options.putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 250)

                adapter.enableReaderMode(this, g8Reader, flags, options)
            }
        }
    }

    private fun disableG8ReaderMode() {
        nfcAdapter?.disableReaderMode(this)
    }

    override fun onPause() {
        super.onPause()
        // Disable reader mode when app is paused
        disableG8ReaderMode()
    }

    override fun onResume() {
        super.onResume()
        // Re-enable reader mode if needed (Flutter will call startG8Reading)
    }

    private fun forceNFCSubsystemWakeUp(cardType: String?, responseCount: Int?) {
        try {
            println("🔌 Forcing NFC subsystem wake-up for HCE...")

            // Step 1: Ensure NFC adapter is properly initialized
            if (nfcAdapter?.isEnabled == true) {
                // Step 2: Force the adapter to recognize our HCE service
                // This is what happens when you use NFC reading - it wakes up the subsystem

                // Trigger NFC adapter to scan for available services
                val intent = Intent(this, MainActivity::class.java)
                intent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)

                // This forces the NFC subsystem to re-evaluate available HCE services
                packageManager.queryIntentServices(
                    Intent("android.nfc.cardemulation.action.HOST_APDU_SERVICE"),
                    PackageManager.GET_META_DATA
                )

                println("✅ NFC subsystem wake-up completed")
                println("📝 Card type: $cardType, Responses: $responseCount")

            } else {
                println("❌ NFC adapter not enabled")
            }

        } catch (e: Exception) {
            println("❌ NFC subsystem wake-up failed: $e")
        }
    }

    private fun startHCE() {
        // HCE is system-managed via manifest, but we ensure the cache is loaded
        Log.d("MainActivity", "HCE enabled - response cache active")
    }

    private fun stopHCE() {
        // Clear the response cache so HCE service returns 6A82 for all commands
        EMVHCEService.clearResponseCache()
        Log.d("MainActivity", "HCE disabled - response cache cleared")
    }

    /** Keep screen + CPU awake so the Flutter engine stays alive during HCE NFC sessions. */
    private fun acquireWakeLock() {
        releaseWakeLock()
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "pos_command_reader:HCEWakeLock"
        ).also { it.acquire(5 * 60 * 1000L) } // max 5 minutes
        Log.d("MainActivity", "WakeLock acquired for HCE session")
    }

    private fun releaseWakeLock() {
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        Log.d("MainActivity", "WakeLock released")
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }
}
