package com.example.pos_command_reader

import android.app.Activity
import android.content.Context
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.VibrationEffect
import android.os.Vibrator
import android.telephony.TelephonyManager
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.math.BigInteger
import java.nio.charset.StandardCharsets
import java.util.Locale

/**
 * G8 EMV Card Reader - Ported from TalkToYourCreditCardG8-master
 *
 * This class handles EMV card reading using the exact same dynamic reading
 * approach as the reference implementation: proper BER-TLV parsing, multiple
 * AID iteration, three GPO response workflows, and Track 2 data extraction.
 */
class G8EMVReader(private val activity: Activity) : NfcAdapter.ReaderCallback {

    companion object {
        private const val TAG = "G8EMVReader"
        private const val TIMEOUT_MS = 10000

        // PHASE 4: Default CDOL1 DOL definition used when card does not include 8C in FCI.
        // Encodes: Amount(6) + AmountOther(6) + TermCountry(2) + TVR(5) + CurrCode(2) +
        //          Date(3) + TxType(1) + UN(4) + TermType(1) + CVMResults(3) = 33 bytes data.
        private val DEFAULT_CDOL1 = byteArrayOf(
            0x9F.toByte(), 0x02, 0x06,  // 9F02: Amount
            0x9F.toByte(), 0x03, 0x06,  // 9F03: Amount Other
            0x9F.toByte(), 0x1A.toByte(), 0x02,  // 9F1A: Terminal Country Code
            0x95.toByte(), 0x05,         // 95:   TVR
            0x5F.toByte(), 0x2A.toByte(), 0x02,  // 5F2A: Transaction Currency Code
            0x9A.toByte(), 0x03,         // 9A:   Transaction Date
            0x9C.toByte(), 0x01,         // 9C:   Transaction Type
            0x9F.toByte(), 0x37.toByte(), 0x04,  // 9F37: Unpredictable Number
            0x9F.toByte(), 0x35.toByte(), 0x01,  // 9F35: Terminal Type
            0x9F.toByte(), 0x34.toByte(), 0x03   // 9F34: CVM Results
        )

        // AID patterns for card type detection
        private val VISA_AIDS = listOf("A000000003", "A0000000031010", "A000000098", "A0000000980840")
        private val MASTERCARD_AIDS = listOf("A000000004", "A0000000041010")
        private val RUPAY_AIDS = listOf("A000000524", "A0000005241010")
        private val AMEX_AIDS = listOf("A000000025", "A00000002501")

        // ISO 3166-1 numeric country codes for Issuer Country identification
        private val ISO_COUNTRY_CODES = mapOf(
            36 to "Australia", 50 to "Bangladesh", 76 to "Brazil",
            104 to "Myanmar", 124 to "Canada", 144 to "Sri Lanka",
            156 to "China", 250 to "France", 276 to "Germany",
            356 to "India", 360 to "Indonesia", 380 to "Italy",
            392 to "Japan", 410 to "South Korea", 458 to "Malaysia",
            524 to "Nepal", 528 to "Netherlands", 566 to "Nigeria",
            586 to "Pakistan", 608 to "Philippines", 643 to "Russia",
            682 to "Saudi Arabia", 702 to "Singapore", 710 to "South Africa",
            724 to "Spain", 756 to "Switzerland", 764 to "Thailand",
            784 to "UAE", 826 to "United Kingdom", 840 to "United States"
        )
    }

    /**
     * Extended result from GPO processing - carries dynamic card type
     * and issuer country in addition to PAN/expiry.
     */
    private data class CardReadResult(
        val pan: String? = null,
        val expiryDate: String? = null,
        val detectedCardType: String? = null,
        val issuerCountryCode: String? = null
    )

    private var methodChannel: MethodChannel? = null
    @Volatile
    private var isReading = false

    // Dynamic transaction parameters (configurable from Flutter)
    private var transactionAmountBcd: String = "000000010000"  // Default: 100.00
    private var terminalCountryCode: String = "0356"           // Default: India
    private var transactionCurrencyCode: String = "0356"       // Default: INR
    // Date and unpredictable number are generated dynamically per transaction

    // PHASE 4: Full Read Mode — when true, sends GENERATE AC to real card after reading records.
    // The real ARQC is stored as GENERATE_AC_ARQC and is single-use (ATC increments on card).
    @Volatile
    private var fullReadMode = false

    fun setMethodChannel(channel: MethodChannel) {
        this.methodChannel = channel
    }

    /** PHASE 4: Enable or disable Full Read Mode. */
    fun setFullReadMode(enabled: Boolean) {
        fullReadMode = enabled
        Log.d(TAG, "PHASE 4: Full Read Mode ${if (enabled) "ENABLED" else "DISABLED"}")
    }

    /**
     * Configure transaction parameters from Flutter side.
     * @param amountBcd 6-byte BCD amount string (e.g., "000000010000" for 100.00)
     * @param countryCode 2-byte country code hex (e.g., "0356" for India)
     * @param currencyCode 2-byte currency code hex (e.g., "0356" for INR)
     */
    fun setTransactionParams(amountBcd: String?, countryCode: String?, currencyCode: String?) {
        if (amountBcd != null && amountBcd.length == 12) {
            transactionAmountBcd = amountBcd
            Log.d(TAG, "Transaction amount set to: $amountBcd")
        }
        if (countryCode != null && countryCode.length == 4) {
            terminalCountryCode = countryCode
            Log.d(TAG, "Terminal country code set to: $countryCode")
        }
        if (currencyCode != null && currencyCode.length == 4) {
            transactionCurrencyCode = currencyCode
            Log.d(TAG, "Transaction currency code set to: $currencyCode")
        }
    }

    override fun onTagDiscovered(tag: Tag?) {
        if (tag == null) {
            Log.e(TAG, "Tag is null")
            notifyFlutter("onG8ReadError", mapOf("error" to "Tag is null"))
            return
        }

        // Guard against re-entry: if already reading, ignore duplicate tag discoveries
        if (isReading) {
            Log.d(TAG, "Already reading, ignoring duplicate tag discovery")
            return
        }
        isReading = true

        Log.d(TAG, "NFC tag discovered")
        notifyFlutter("onG8ReadProgress", mapOf("message" to "NFC tag discovered"))

        val techList = tag.techList
        val hasIsoDep = techList.any { it == "android.nfc.tech.IsoDep" }

        if (!hasIsoDep) {
            Log.e(TAG, "Tag does not support IsoDep")
            notifyFlutter("onG8ReadError", mapOf("error" to "Card does not support ISO-DEP"))
            return
        }

        val isoDep = IsoDep.get(tag)
        if (isoDep == null) {
            Log.e(TAG, "Failed to get IsoDep")
            notifyFlutter("onG8ReadError", mapOf("error" to "Failed to initialize ISO-DEP"))
            return
        }

        try {
            isoDep.connect()
            Log.d(TAG, "Connection with card success")
            notifyFlutter("onG8ReadProgress", mapOf("message" to "Connected to card"))

            // Increase timeout for long-lasting reading (matching reference)
            Log.d(TAG, "timeout old: ${isoDep.timeout} ms")
            isoDep.timeout = TIMEOUT_MS
            Log.d(TAG, "timeout new: ${isoDep.timeout} ms")

            vibrate()

            val result = executeEMVSequence(isoDep)
            notifyFlutter("onG8ReadSuccess", result)

        } catch (e: Exception) {
            Log.e(TAG, "Error reading card: ${e.message}")
            notifyFlutter("onG8ReadError", mapOf("error" to (e.message ?: "Unknown error")))
        } finally {
            try {
                isoDep.close()
            } catch (e: Exception) {
                Log.w(TAG, "Error closing IsoDep: ${e.message}")
            }
            isReading = false
        }
    }

    /**
     * Execute the complete EMV reading sequence.
     * Matches the 7-step flow from TalkToYourCreditCardG8-master/MainActivity.java
     */
    private fun executeEMVSequence(nfc: IsoDep): Map<String, Any> {
        val responses = mutableMapOf<String, String>()
        val logEntries = mutableListOf<String>()
        var cardType = "UNKNOWN"
        var pan: String? = null
        var expiryDate: String? = null
        var issuerCountryCode: String? = null
        var applicationLabel: String? = null
        var readComplete = false
        var partialError: String? = null

        fun log(message: String) {
            Log.d(TAG, message)
            logEntries.add(message)
        }

        try {
            // =========================================================
            // Step 1: SELECT PPSE
            // =========================================================
            log("**** STEP 1: select PPSE ****")
            val ppseData = "2PAY.SYS.DDF01".toByteArray(StandardCharsets.UTF_8)
            val selectPpseCommand = selectApdu(ppseData)
            val selectPpseResponse = nfc.transceive(selectPpseCommand)
            log("01 select PPSE command  length ${selectPpseCommand.size} data: ${bytesToHex(selectPpseCommand)}")
            log("01 select PPSE response length ${selectPpseResponse.size} data: ${bytesToHex(selectPpseResponse)}")
            responses["PPSE"] = bytesToHex(selectPpseResponse)

            val selectPpseResponseOk = checkResponse(selectPpseResponse)
            if (selectPpseResponseOk == null) {
                partialError = "PPSE SELECT failed: ${bytesToHex(selectPpseResponse)}"
                log(partialError!!)
                throw Exception(partialError)
            }
            log("01 select PPSE completed")
            log(prettyPrintTlv(selectPpseResponseOk))

            // =========================================================
            // Step 2: Analyze PPSE response - find ALL AIDs (tag 0x4F)
            // =========================================================
            log("**** STEP 2: search applications on card ****")
            log("02 analyze select PPSE response and search for tag 0x4F (applications on card)")

            val tlvNodes = parseTlv(selectPpseResponseOk)
            val aidBytesList = mutableListOf<ByteArray>()
            findAllTagValues(tlvNodes, byteArrayOf(0x4F.toByte()), aidBytesList)

            if (aidBytesList.isEmpty()) {
                partialError = "No applications (tag 0x4F) found on card"
                log(partialError!!)
                throw Exception(partialError)
            }
            log("Found tag 0x4F ${aidBytesList.size} ${if (aidBytesList.size == 1) "time" else "times"}:")
            for (aid in aidBytesList) {
                log("application Id (AID): ${bytesToHex(aid)}")
            }
            log("02 analyze select PPSE response completed")

            // =========================================================
            // Step 3: Iterate through each AID (matching reference loop)
            // =========================================================
            for (aidNumber in aidBytesList.indices) {
                val aidSelected = aidBytesList[aidNumber]
                val aidHex = bytesToHex(aidSelected)

                log("")
                log("**** STEP 3: select application by AID ****")
                log("03 select application by AID $aidHex (number ${aidNumber + 1})")

                val selectAidCommand = selectApdu(aidSelected)
                val selectAidResponse = nfc.transceive(selectAidCommand)
                log("03 select AID command  length ${selectAidCommand.size} data: ${bytesToHex(selectAidCommand)}")
                log("03 select AID response length ${selectAidResponse.size} data: ${bytesToHex(selectAidResponse)}")
                val selectAidResponseOk = checkResponse(selectAidResponse)
                if (selectAidResponseOk == null) {
                    log("the selecting AID command failed, trying next AID")
                    continue
                }
                responses["AID"] = bytesToHex(selectAidResponse)
                log(prettyPrintTlv(selectAidResponseOk))
                log("03 select AID completed")

                // Initial card type detection from AID prefix (refined later by GPO response)
                cardType = detectCardType(aidHex)
                log("AID-based card type: $cardType")

                // Extract Application Label (tag 0x50) and Preferred Name (tag 0x9F12)
                try {
                    val aidTlvForLabel = parseTlv(selectAidResponseOk)
                    val tag50 = findTagValue(aidTlvForLabel, byteArrayOf(0x50.toByte()))
                    if (tag50 != null) {
                        applicationLabel = String(tag50, StandardCharsets.UTF_8)
                        log("Application Label (tag 0x50): $applicationLabel")
                    }
                    val tag9f12 = findTagValue(aidTlvForLabel, byteArrayOf(0x9F.toByte(), 0x12.toByte()))
                    if (tag9f12 != null) {
                        val preferredName = String(tag9f12, StandardCharsets.UTF_8)
                        log("Application Preferred Name (tag 0x9F12): $preferredName")
                        if (applicationLabel == null) applicationLabel = preferredName
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Error extracting application label: ${e.message}")
                }

                // ==========================================================
                // PHASE 4: Extract CDOL1 (tag 0x8C) from AID FCI for GENERATE AC
                // ==========================================================
                var cdol1Bytes: ByteArray? = null
                if (fullReadMode) {
                    try {
                        val fciTlv = parseTlv(selectAidResponseOk)
                        cdol1Bytes = findTagValue(fciTlv, byteArrayOf(0x8C.toByte()))
                        if (cdol1Bytes != null) {
                            log("PHASE 4: CDOL1 (8C) found: ${bytesToHex(cdol1Bytes)}")
                        } else {
                            log("PHASE 4: CDOL1 (8C) not in FCI — will use default CDOL1")
                        }
                    } catch (e: Exception) {
                        log("PHASE 4: Error extracting CDOL1: ${e.message}")
                    }
                }

                // ==========================================================
                // Step 4: Search for tag 0x9F38 (PDOL) in selectAid response
                // ==========================================================
                log("**** STEP 4: search for tag 0x9F38 ****")
                log("04 search for tag 0x9F38 in the selectAid response")

                var pdolValue: ByteArray? = null
                try {
                    val aidTlvNodes = parseTlv(selectAidResponseOk)
                    pdolValue = findTagValue(aidTlvNodes, byteArrayOf(0x9F.toByte(), 0x38.toByte()))
                } catch (e: Exception) {
                    Log.e(TAG, "Parsing error searching for PDOL: ${e.message}")
                }

                val gpoRequestCommand: ByteArray
                if (pdolValue != null) {
                    // Visa / AmEx / GiroCard path - PDOL found
                    log("")
                    log("### processing the Visa/AmEx/GiroCard path ###")
                    log("found tag 0x9F38 (PDOL) length: ${pdolValue.size} data: ${bytesToHex(pdolValue)}")
                    val gpoResult = getGpoFromPdolExtended(pdolValue, byteArrayOf(0x00))
                    gpoRequestCommand = gpoResult.first
                    log(gpoResult.second)
                } else {
                    // MasterCard path - no PDOL
                    log("")
                    log("### processing the MasterCard path ###")
                    log("No PDOL found in the selectAid response, generating a 'null' PDOL")
                    val gpoResult = getGpoFromPdolExtended(byteArrayOf(), byteArrayOf(0x00))
                    gpoRequestCommand = gpoResult.first
                    log(gpoResult.second)
                }
                log("04 search for tag 0x9F38 completed")

                // ==========================================================
                // Step 5: GET PROCESSING OPTIONS
                // ==========================================================
                log("**** STEP 5: get the processing options ****")
                log("05 GPO command length: ${gpoRequestCommand.size} data: ${bytesToHex(gpoRequestCommand)}")

                var gpoResponse = nfc.transceive(gpoRequestCommand)
                responses["GPO"] = bytesToHex(gpoResponse)

                if (gpoResponse == null) {
                    log("05 get the processing options failed (null response)")
                    log("Trying alternate Terminal Transaction Qualifiers...")
                    // Try with alternate TTQ
                    if (pdolValue != null) {
                        val altGpoResult = getGpoFromPdolExtended(pdolValue, byteArrayOf(0x01))
                        val altGpoCommand = altGpoResult.first
                        log("Alternate GPO command: ${bytesToHex(altGpoCommand)}")
                        gpoResponse = nfc.transceive(altGpoCommand)
                        if (gpoResponse != null) {
                            responses["GPO"] = bytesToHex(gpoResponse)
                        }
                    }
                    if (gpoResponse == null) {
                        log("GPO failed even with alternate TTQ, trying next AID")
                        continue
                    }
                }

                log("05 GPO response length: ${gpoResponse.size} data: ${bytesToHex(gpoResponse)}")
                val gpoResponseOk = checkResponse(gpoResponse)
                if (gpoResponseOk == null) {
                    log("05 GPO response check failed, trying alternate TTQ...")
                    // Retry with alternate TTQ if first attempt returned error status
                    if (pdolValue != null) {
                        val altGpoResult = getGpoFromPdolExtended(pdolValue, byteArrayOf(0x01))
                        val altGpoCommand = altGpoResult.first
                        log("Alternate GPO command: ${bytesToHex(altGpoCommand)}")
                        val altGpoResponse = nfc.transceive(altGpoCommand)
                        if (altGpoResponse != null) {
                            responses["GPO"] = bytesToHex(altGpoResponse)
                            log("Alternate GPO response length: ${altGpoResponse.size} data: ${bytesToHex(altGpoResponse)}")
                            val altOk = checkResponse(altGpoResponse)
                            if (altOk != null) {
                                // Process the alternate GPO response
                                val altResult = processGpoResponse(altGpoResponse, altOk, nfc, responses, logEntries, aidHex)
                                if (altResult.pan != null) pan = altResult.pan
                                if (altResult.expiryDate != null) expiryDate = altResult.expiryDate
                                if (altResult.detectedCardType != null && cardType == "UNKNOWN") cardType = altResult.detectedCardType
                                if (altResult.issuerCountryCode != null) issuerCountryCode = altResult.issuerCountryCode
                                continue
                            }
                        }
                    }
                    log("GPO failed for AID $aidHex, trying next AID")
                    continue
                }

                log(prettyPrintTlv(gpoResponse))
                log("05 get the processing options completed")

                // Process GPO response through all three workflows (dynamic card type detection)
                val gpoResult = processGpoResponse(gpoResponse, gpoResponseOk, nfc, responses, logEntries, aidHex)
                if (gpoResult.pan != null) pan = gpoResult.pan
                if (gpoResult.expiryDate != null) expiryDate = gpoResult.expiryDate
                if (gpoResult.detectedCardType != null && cardType == "UNKNOWN") {
                    cardType = gpoResult.detectedCardType
                    log("Dynamic card type detected: $cardType (from GPO response pattern)")
                }
                if (gpoResult.issuerCountryCode != null) issuerCountryCode = gpoResult.issuerCountryCode

                // ==========================================================
                // PHASE 4: Full Read Mode — send GENERATE AC to real card
                // After all READ_RECORDs are done, request ARQC from the card.
                // The cryptogram is single-use (card ATC increments after this).
                // ==========================================================
                if (fullReadMode) {
                    log("")
                    log("**** PHASE 4: FULL READ MODE — GENERATE AC ****")
                    log("⚠️  WARNING: This will increment the card's ATC — single-use cryptogram")
                    val generateACResult = sendGenerateACToCard(nfc, cdol1Bytes, logEntries)
                    if (generateACResult != null) {
                        val (cid, responseHex) = generateACResult
                        val cidInt = cid.toInt() and 0xFF
                        responses["GENERATE_AC_ARQC"] = responseHex
                        responses["HAS_REAL_CRYPTOGRAM"] = "true"
                        when (cidInt) {
                            0x80 -> {
                                log("✅ PHASE 4: Real ARQC captured (CID=0x80) — single-use cryptogram stored")
                                notifyFlutter("onG8ReadProgress", mapOf("message" to "PHASE 4: Real ARQC captured — single-use"))
                            }
                            0x40 -> {
                                log("✅ PHASE 4: Real TC captured (CID=0x40) — offline approval stored")
                                responses["GENERATE_AC_TC"] = responseHex
                            }
                            0x00 -> {
                                log("⚠️ PHASE 4: Card returned AAC (CID=0x00) — card declined this GENERATE AC")
                                responses["REAL_CRYPTOGRAM_AAC"] = "true"
                                notifyFlutter("onG8ReadProgress", mapOf("message" to "PHASE 4: Card declined (AAC) — re-read card"))
                            }
                            else -> log("⚠️ PHASE 4: Unknown CID=0x${cidInt.toString(16).uppercase()}")
                        }
                    } else {
                        log("⚠️ PHASE 4: GENERATE AC failed — could not obtain real cryptogram")
                        // PHASE 4.1: qVSDC fallback — card already generated ARQC in GPO (9F26).
                        // For VISA qVSDC, the AC is produced during GPO itself; a separate
                        // GENERATE AC command is not supported (returns 6A81).
                        // Build a synthetic GENERATE AC response from the GPO's 9F26/9F36/9F10.
                        val gpoHex = responses["GPO"]
                        if (gpoHex != null) {
                            val fallback = buildARQCResponseFromGPO(gpoHex)
                            if (fallback != null) {
                                responses["GENERATE_AC_ARQC"] = fallback
                                responses["HAS_REAL_CRYPTOGRAM"] = "true"
                                log("✅ PHASE 4.1: qVSDC GPO ARQC captured as real cryptogram (9F26 from GPO)")
                                notifyFlutter("onG8ReadProgress", mapOf("message" to "PHASE 4.1: qVSDC GPO ARQC captured"))
                            } else {
                                log("⚠️ PHASE 4.1: GPO ARQC fallback failed — 9F26/9F36 not found in GPO")
                            }
                        }
                    }
                }

            } // end AID loop

            readComplete = true

        } catch (e: Exception) {
            partialError = e.message ?: "Unknown error"
            log("")
            log("*** Card read interrupted: $partialError ***")
            if (pan != null || cardType != "UNKNOWN") {
                log("Partial data recovered - PAN: ${pan ?: "N/A"}, Card Type: $cardType")
            }
        }

        // Always build and return the result with whatever data was collected
        val deviceCountryInfo = getDeviceCountryInfo()

        log("")
        log("**** STEP 99: our journey ends ****")
        log("Read status: ${if (readComplete) "COMPLETE" else "PARTIAL (${partialError})"}")
        log("Card Type: $cardType")
        if (applicationLabel != null) log("Application Label: $applicationLabel")
        log("PAN: ${pan ?: "Not found"}")
        log("Expiry: ${expiryDate ?: "Not found"}")
        if (issuerCountryCode != null) {
            log("Issuer Country Code: $issuerCountryCode (${getCountryName(issuerCountryCode)})")
        }
        log("Device Country: ${deviceCountryInfo["locale_country_name"]} (${deviceCountryInfo["locale_country"]})")
        if (deviceCountryInfo.containsKey("sim_country")) {
            log("SIM Country: ${deviceCountryInfo["sim_country"]}")
        }
        if (deviceCountryInfo.containsKey("network_country")) {
            log("Network Country: ${deviceCountryInfo["network_country"]}")
        }
        log("99 reading of the card completed")

        return mapOf(
            "cardType" to cardType,
            "pan" to (pan ?: ""),
            "expiryDate" to (expiryDate ?: ""),
            "responses" to responses,
            "log" to logEntries.joinToString("\n"),
            "timestamp" to System.currentTimeMillis().toString(),
            "issuerCountryCode" to (issuerCountryCode ?: ""),
            "issuerCountryName" to getCountryName(issuerCountryCode),
            "applicationLabel" to (applicationLabel ?: ""),
            "deviceCountry" to deviceCountryInfo,
            "readComplete" to readComplete,
            "partialError" to (partialError ?: "")
        )
    }

    /**
     * Process GPO response - handles all three workflows from the reference:
     *
     * Workflow a) Track 2 Equivalent Data (tag 0x57) in GPO → PAN directly
     * Workflow b) Response Message Template Format 1 (tag 0x80) → AFL at offset 2
     * Workflow c) Response Message Template Format 2 (tag 0x77 + tag 0x94) → AFL in tag 0x94
     *
     * Then reads records from AFL and extracts PAN + expiry from READ RECORD responses.
     */
    private fun processGpoResponse(
        gpoResponse: ByteArray,
        gpoResponseOk: ByteArray,
        nfc: IsoDep,
        responses: MutableMap<String, String>,
        logEntries: MutableList<String>,
        aidHex: String
    ): CardReadResult {
        var pan: String? = null
        var expiryDate: String? = null
        var aflBytes: ByteArray? = null
        var detectedCardType: String? = null
        var issuerCountryCode: String? = null

        fun log(message: String) {
            Log.d(TAG, message)
            logEntries.add(message)
        }

        val gpoTlvNodes = parseTlv(gpoResponseOk)

        // =================================================================
        // Workflow a) Check for Track 2 Equivalent Data (tag 0x57) in GPO
        // Found on VisaCards - PAN is directly available
        // Dynamic detection: tag 0x57 in GPO → VISA
        // =================================================================
        val tag57Value = findTagValue(gpoTlvNodes, byteArrayOf(0x57.toByte()))
        if (tag57Value != null) {
            detectedCardType = "VISA"
            log("")
            log("workflow a) - VISA card detected (Track 2 Equivalent Data in GPO)")
            log("the response contains a Track 2 Equivalent Data tag [tag 0x57]")
            val track2Hex = bytesToHex(tag57Value)
            log("found tag 0x57 in the gpoResponse length: ${tag57Value.size} data: $track2Hex")

            pan = getPanFromTrack2EquivalentData(track2Hex)
            expiryDate = getExpirationDateFromTrack2EquivalentData(track2Hex)
            log("found a PAN $pan with Expiration date: $expiryDate")

            log("**** STEP 7: print PAN & expire date ****")
            log("07 get PAN and Expiration date from tag 0x57 (Track 2 Equivalent Data)")
            log("data for AID $aidHex")
            log("PAN: $pan")
            val expiryStr = formatExpiryForDisplay(expiryDate)
            log(expiryStr)
        }

        // =================================================================
        // Workflow b) Response Message Template Format 1 (tag 0x80)
        // AFL starts at offset 2 (skip first 2 bytes = AIP)
        // Dynamic detection: tag 0x80 → American Express
        // =================================================================
        val tag80Value = findTagValue(gpoTlvNodes, byteArrayOf(0x80.toByte()))
        if (tag80Value != null) {
            if (detectedCardType == null) detectedCardType = "AMEX"
            log("")
            log("workflow b) - American Express path (Response Message Template Format 1)")
            log("the response is of type 'Response Message Template Format 1' [tag 0x80]")
            log("found tag 0x80 in the gpoResponse length: ${tag80Value.size} data: ${bytesToHex(tag80Value)}")
            if (tag80Value.size > 2) {
                aflBytes = tag80Value.copyOfRange(2, tag80Value.size)
            }
        }

        // =================================================================
        // Workflow c) Response Message Template Format 2 (tag 0x77 + tag 0x94)
        // AFL is in tag 0x94
        // Dynamic detection: tag 0x77 + 0x94 → MasterCard
        // =================================================================
        val tag77Value = findTagValue(gpoTlvNodes, byteArrayOf(0x77.toByte()))
        if (tag77Value != null) {
            if (detectedCardType == null) detectedCardType = "MASTERCARD"
            log("")
            log("workflow c) - MasterCard path (Response Message Template Format 2)")
            log("the response is of type 'Response Message Template Format 2' [tag 0x77]")
        }
        val tag94Value = findTagValue(gpoTlvNodes, byteArrayOf(0x94.toByte()))
        if (tag94Value != null) {
            log("found 'AFL' [tag 0x94] in the response")
            log("found tag 0x94 in the gpoResponse length: ${tag94Value.size} data: ${bytesToHex(tag94Value)}")
            aflBytes = tag94Value
        }

        // =================================================================
        // Step 6: Read files from AFL
        // =================================================================
        if (aflBytes != null && aflBytes.isNotEmpty()) {
            log("")
            log("**** STEP 6: read files & search PAN ****")
            log("06 read the files from card and search for PAN & Expiration date")

            val tag94BytesList = divideArray(aflBytes, 4)
            log("")
            log("The AFL contains ${tag94BytesList.size} ${if (tag94BytesList.size == 1) "entry to read" else "entries to read"}")

            var recordCount = 0
            for (aflEntry in tag94BytesList) {
                if (aflEntry.size < 4) continue

                val sfiOrg = aflEntry[0]
                val rec1 = aflEntry[1].toInt() and 0xFF
                val recL = aflEntry[2].toInt() and 0xFF
                val sfiNew = (sfiOrg.toInt() and 0xFF) or 0x04 // set bit 3
                val sfi = (sfiOrg.toInt() and 0xFF) shr 3 // extract SFI number (upper 5 bits)
                val numberOfRecordsToRead = recL - rec1 + 1

                log("for SFI $sfi (byte ${byteToHex(sfiOrg)}) we read $numberOfRecordsToRead ${if (numberOfRecordsToRead == 1) "record" else "records"}")

                // Read each record in range
                for (iRecord in rec1..recL) {
                    try {
                        // Build READ RECORD command exactly as reference:
                        // Start with template 00 B2 00 04 00, modify bytes
                        val cmd = hexToBytes("00B2000400")
                        cmd[2] = (iRecord and 0xFF).toByte()
                        cmd[3] = cmd[3].toInt().or(sfiNew and 0xFF).toByte()

                        log("readRecord SFI $sfi record $iRecord command: ${bytesToHex(cmd)}")
                        val readRecordResponse = nfc.transceive(cmd)

                        if (readRecordResponse != null) {
                            log("readRecord response length: ${readRecordResponse.size} data: ${bytesToHex(readRecordResponse)}")
                            recordCount++
                            // Store with SFI suffix so HCE can match exact APDU commands
                            responses["READ_RECORD_${iRecord}_SFI${sfi}"] = bytesToHex(readRecordResponse)

                            val readRecordResponseOk = checkResponse(readRecordResponse)
                            if (readRecordResponseOk != null) {
                                log(prettyPrintTlv(readRecordResponseOk))

                                // Step 7: Check for PAN, Expiration Date, and Issuer Country
                                try {
                                    val recordTlvNodes = parseTlv(readRecordResponseOk)

                                    // Check Track 2 Equivalent Data (tag 0x57) in record
                                    val recordTag57 = findTagValue(recordTlvNodes, byteArrayOf(0x57.toByte()))
                                    if (recordTag57 != null && pan == null) {
                                        val t2hex = bytesToHex(recordTag57)
                                        val t2pan = getPanFromTrack2EquivalentData(t2hex)
                                        val t2exp = getExpirationDateFromTrack2EquivalentData(t2hex)
                                        if (t2pan != null) {
                                            pan = t2pan
                                            expiryDate = t2exp
                                            log("found PAN from Track 2: $pan")
                                        }
                                    }

                                    // Check tag 0x5A (PAN)
                                    val tag5a = findTagValue(recordTlvNodes, byteArrayOf(0x5A.toByte()))
                                    if (tag5a != null && pan == null) {
                                        pan = removeTrailingF(bytesToHex(tag5a))
                                        log("found tag 0x5a PAN: $pan")
                                    }

                                    // Check tag 0x5F24 (Expiration Date)
                                    val tag5f24 = findTagValue(recordTlvNodes, byteArrayOf(0x5F.toByte(), 0x24.toByte()))
                                    if (tag5f24 != null && expiryDate == null) {
                                        expiryDate = bytesToHex(tag5f24)
                                        log("found tag 0x5f24 Expiration: $expiryDate")
                                    }

                                    // Check tag 0x5F28 (Issuer Country Code)
                                    val tag5f28 = findTagValue(recordTlvNodes, byteArrayOf(0x5F.toByte(), 0x28.toByte()))
                                    if (tag5f28 != null && issuerCountryCode == null) {
                                        issuerCountryCode = bytesToHex(tag5f28)
                                        log("found tag 0x5f28 Issuer Country Code: $issuerCountryCode (${getCountryName(issuerCountryCode)})")
                                    }

                                    // Check tag 0x5F2D (Language Preference)
                                    val tag5f2d = findTagValue(recordTlvNodes, byteArrayOf(0x5F.toByte(), 0x2D.toByte()))
                                    if (tag5f2d != null) {
                                        val langPref = String(tag5f2d, StandardCharsets.UTF_8)
                                        log("found tag 0x5f2d Language Preference: $langPref")
                                    }

                                    // Print PAN and expiry when found
                                    if (pan != null && tag5a != null) {
                                        log("")
                                        log("**** STEP 7: print PAN & expire date ****")
                                        log("07 get PAN and Expiration date from tags 0x5a and 0x5f24")
                                        log("data for AID $aidHex")
                                        log("PAN: $pan")
                                        val expiryStr = formatExpiryForDisplay(expiryDate)
                                        log(expiryStr)
                                    }
                                } catch (e: RuntimeException) {
                                    Log.e(TAG, "Runtime Exception parsing record: ${e.message}")
                                }
                            }
                        } else {
                            log("readRecord response was NULL")
                        }
                    } catch (e: Exception) {
                        log("Error reading SFI ${byteToHex(sfiOrg)} record $iRecord: ${e.message}")
                    }
                }
            }
        } else if (tag57Value == null) {
            log("06 No AFL data found and no Track 2 data in GPO response")
        }

        return CardReadResult(pan, expiryDate, detectedCardType, issuerCountryCode)
    }

    // =====================================================================
    // PHASE 4: GENERATE AC helpers
    // =====================================================================

    /**
     * Send GENERATE AC (80 AE 80 00) to the physical card using CDOL1 data.
     * P1=0x80 requests an ARQC (online authorization request cryptogram).
     *
     * @param cdol1 CDOL1 bytes from AID FCI tag 8C, or null to use DEFAULT_CDOL1.
     * @return Pair(CID byte, full response hex), or null on failure.
     */
    private fun sendGenerateACToCard(
        nfc: IsoDep,
        cdol1: ByteArray?,
        logEntries: MutableList<String>
    ): Pair<Byte, String>? {
        fun log(msg: String) { Log.d(TAG, msg); logEntries.add(msg) }

        return try {
            // Use provided CDOL1 or fall back to default
            val dolDefinition = cdol1?.takeIf { it.isNotEmpty() } ?: DEFAULT_CDOL1

            // Fill CDOL1 values using the same DOL filler as PDOL
            val tagAndLength = parseTagAndLength(dolDefinition)
            val sb = StringBuilder()
            for ((tagBytes, lengthOfTag) in tagAndLength) {
                val defaultValue = getDolValue(tagBytes, byteArrayOf(0x00))
                val usedValue = when {
                    defaultValue == null -> ByteArray(lengthOfTag)
                    defaultValue.size > lengthOfTag -> defaultValue.copyOfRange(0, lengthOfTag)
                    defaultValue.size < lengthOfTag -> {
                        val padded = ByteArray(lengthOfTag)
                        System.arraycopy(defaultValue, 0, padded, 0, defaultValue.size)
                        padded
                    }
                    else -> defaultValue.clone()
                }
                sb.append(bytesToHex(usedValue))
                log("  CDOL1 tag ${bytesToHex(tagBytes)}: ${bytesToHex(usedValue)}")
            }

            val cdol1DataHex = sb.toString()
            val lc = cdol1DataHex.length / 2
            val lcHex = lc.toString(16).padStart(2, '0')
            // CLA=80, INS=AE, P1=80 (ARQC), P2=00, Lc, data, Le=00
            val generateACHex = "80AE8000${lcHex}${cdol1DataHex}00"

            log("PHASE 4: GENERATE AC command (${lc}B data): ${generateACHex.take(48)}...")
            val response = nfc.transceive(hexToBytes(generateACHex))

            if (response == null) {
                log("PHASE 4: No response from card — NFC timeout or field loss")
                return null
            }

            val responseHex = bytesToHex(response)
            log("PHASE 4: GENERATE AC response: $responseHex")

            if (checkResponse(response) == null) {
                log("PHASE 4: Card returned error SW: ${responseHex.takeLast(4)}")
                return null
            }

            val cidHex = extractCIDFromResponse(responseHex) ?: "40"
            val cidInt = cidHex.toIntOrNull(16) ?: 0x40
            val cid = cidInt.toByte()
            log("PHASE 4: CID=0x${cidHex.uppercase().padStart(2,'0')} → ${when(cidInt) { 0x80 -> "ARQC"; 0x40 -> "TC"; 0x00 -> "AAC (card declined)"; else -> "unknown" }}")

            Pair(cid, responseHex)
        } catch (e: Exception) {
            Log.e(TAG, "PHASE 4: Error in sendGenerateACToCard: ${e.message}")
            null
        }
    }

    /**
     * Extract CID (9F27, 1 byte) from a GENERATE AC response.
     * Supports both Format 2 (tag 77 with explicit 9F27) and
     * Format 1 (tag 80 where the first value byte is CID).
     */
    private fun extractCIDFromResponse(responseHex: String): String? {
        val upper = responseHex.uppercase()

        // Format 2 (tag 77): look for explicit tag 9F27
        val idx9f27 = upper.indexOf("9F27")
        if (idx9f27 >= 0) {
            val lenIdx = idx9f27 + 4
            if (lenIdx + 2 <= upper.length) {
                val len = upper.substring(lenIdx, lenIdx + 2).toIntOrNull(16) ?: 0
                if (len >= 1 && lenIdx + 2 + 2 <= upper.length) {
                    return upper.substring(lenIdx + 2, lenIdx + 4)
                }
            }
        }

        // Format 1 (tag 80): first value byte is CID
        val idx80 = upper.indexOf("80")
        if (idx80 >= 0) {
            val lenIdx = idx80 + 2
            if (lenIdx + 2 <= upper.length) {
                val len = upper.substring(lenIdx, lenIdx + 2).toIntOrNull(16) ?: 0
                if (len >= 1 && lenIdx + 4 <= upper.length) {
                    return upper.substring(lenIdx + 2, lenIdx + 4)
                }
            }
        }
        return null
    }

    // =====================================================================
    // APDU Command Builders
    // =====================================================================

    /**
     * Build a SELECT APDU command.
     * Matches selectApdu() from reference: CLA=00, INS=A4, P1=04, P2=00
     */
    private fun selectApdu(data: ByteArray): ByteArray {
        val commandApdu = ByteArray(6 + data.size)
        commandApdu[0] = 0x00.toByte()  // CLA
        commandApdu[1] = 0xA4.toByte()  // INS
        commandApdu[2] = 0x04.toByte()  // P1
        commandApdu[3] = 0x00.toByte()  // P2
        commandApdu[4] = (data.size and 0xFF).toByte()  // Lc
        System.arraycopy(data, 0, commandApdu, 5, data.size)
        commandApdu[commandApdu.size - 1] = 0x00.toByte()  // Le
        return commandApdu
    }

    /**
     * Construct the getProcessingOptions command using the provided PDOL.
     * Exact port of getGpoFromPdolExtended from reference.
     *
     * @param pdol PDOL bytes from tag 0x9F38, or empty for MasterCard
     * @param alternativeTtq TTQ variant selector: 00=default, 01..03=alternates
     * @return Pair of (gpoCommand, humanReadableDescription)
     */
    private fun getGpoFromPdolExtended(pdol: ByteArray, alternativeTtq: ByteArray): Pair<ByteArray, String> {
        val tagAndLength = parseTagAndLength(pdol)
        val tagAndLengthSize = tagAndLength.size
        val returnString = StringBuilder()

        returnString.append("The card is requesting $tagAndLengthSize ${if (tagAndLengthSize == 1) "tag" else "tags"} in the PDOL\n")
        returnString.append("\n")
        returnString.append("Tag  Tag Name                        Length Value\n")
        returnString.append("-----------------------------------------------------\n")

        if (tagAndLengthSize < 1) {
            returnString.append("     no PDOL provided, returning an empty command\n")
            returnString.append("-----------------------------------------------------")
            // Return empty PDOL: 80 A8 00 00 02 83 00 00
            val constructedGpoCommandString = "80A80000" + "02" + "83" + "00" + "00"
            return Pair(hexToBytes(constructedGpoCommandString), returnString.toString())
        }

        var valueOfTagSum = 0
        val sb = StringBuilder()

        for ((tagBytes, lengthOfTag) in tagAndLength) {
            val tagHex = bytesToHex(tagBytes)
            valueOfTagSum += lengthOfTag

            // Look up default value from DOL values database
            val defaultValue = getDolValue(tagBytes, alternativeTtq)
            val usedValue: ByteArray

            if (defaultValue != null) {
                usedValue = when {
                    defaultValue.size > lengthOfTag -> {
                        // Cut to correct length
                        defaultValue.copyOfRange(0, lengthOfTag)
                    }
                    defaultValue.size < lengthOfTag -> {
                        // Increase length (pad with zeros)
                        val padded = ByteArray(lengthOfTag)
                        System.arraycopy(defaultValue, 0, padded, 0, defaultValue.size)
                        padded
                    }
                    else -> {
                        // Correct length
                        defaultValue.clone()
                    }
                }
            } else {
                // Tag not found in database - generate zeroed value
                usedValue = ByteArray(lengthOfTag)
            }

            sb.append(bytesToHex(usedValue))
            val tagName = getDolName(tagBytes)
            returnString.append(
                "${trimStringRight(tagHex, 5)}${trimStringRight(tagName, 36)}${trimStringRight(lengthOfTag.toString(), 3)}${bytesToHexBlank(usedValue)}\n"
            )
        }
        returnString.append("-----------------------------------------------------")

        val constructedGpoString = sb.toString()
        val tagLength2d = bytesToHex(intToByteArray(valueOfTagSum))
        val tagLength2dAnd2 = bytesToHex(intToByteArray(valueOfTagSum + 2))
        val constructedGpoCommandString = "80A80000${tagLength2dAnd2}83${tagLength2d}${constructedGpoString}00"

        return Pair(hexToBytes(constructedGpoCommandString), returnString.toString())
    }

    // =====================================================================
    // DOL Values Database (matching DolValues.java from reference)
    // =====================================================================

    private data class DolTag(
        val tag: ByteArray,
        val tagName: String,
        val defaultValue: ByteArray
    )

    /**
     * Build DOL values dynamically using current transaction parameters.
     * Amount, country, currency, date, time, and unpredictable number are
     * generated fresh for each card read to match real POS terminal behavior.
     */
    private fun buildDolList(): List<DolTag> {
        val now = java.util.Calendar.getInstance()
        val dateBcd = String.format("%02d%02d%02d",
            now.get(java.util.Calendar.YEAR) % 100,
            now.get(java.util.Calendar.MONTH) + 1,
            now.get(java.util.Calendar.DAY_OF_MONTH))
        val timeBcd = String.format("%02d%02d%02d",
            now.get(java.util.Calendar.HOUR_OF_DAY),
            now.get(java.util.Calendar.MINUTE),
            now.get(java.util.Calendar.SECOND))
        val unpredictableNumber = String.format("%08X",
            (System.nanoTime() xor System.currentTimeMillis()).toInt())

        Log.d(TAG, "DOL values: amount=$transactionAmountBcd, country=$terminalCountryCode, " +
                "currency=$transactionCurrencyCode, date=$dateBcd, time=$timeBcd, UN=$unpredictableNumber")

        return listOf(
            // PDOL tags
            DolTag(hexToBytes("9F66"), "Terminal Transaction Qualifiers", hexToBytes("27000000")),       // default
            DolTag(hexToBytes("9F6600"), "Terminal Transaction Qualifiers", hexToBytes("27000000")),     // variant 00
            DolTag(hexToBytes("9F6601"), "Terminal Transaction Qualifiers", hexToBytes("B7604000")),     // variant 01
            DolTag(hexToBytes("9F6602"), "Terminal Transaction Qualifiers", hexToBytes("A0000000")),     // variant 02
            DolTag(hexToBytes("9F6603"), "Terminal Transaction Qualifiers", hexToBytes("F0204000")),     // variant 03
            DolTag(hexToBytes("9F02"), "Transaction Amount", hexToBytes(transactionAmountBcd)),
            DolTag(hexToBytes("9F03"), "Amount, Other (Numeric)", hexToBytes("000000000000")),
            DolTag(hexToBytes("9F1A"), "Terminal Country Code", hexToBytes(terminalCountryCode)),
            DolTag(hexToBytes("95"), "Terminal Verificat.Results", hexToBytes("0000000000")),
            DolTag(hexToBytes("5F2A"), "Transaction Currency Code", hexToBytes(transactionCurrencyCode)),
            DolTag(hexToBytes("9A"), "Transaction Date", hexToBytes(dateBcd)),
            DolTag(hexToBytes("9C"), "Transaction Type", hexToBytes("00")),
            DolTag(hexToBytes("9F37"), "Unpredictable Number", hexToBytes(unpredictableNumber)),
            // CDOL1 tags
            DolTag(hexToBytes("9F35"), "Terminal Type", hexToBytes("22")),
            DolTag(hexToBytes("9F45"), "Data Authentication Code", hexToBytes("0000")),
            DolTag(hexToBytes("9F4C"), "ICC Dynamic Number", hexToBytes("0000000000000000")),
            DolTag(hexToBytes("9F34"), "CVM Results", hexToBytes("000000")),
            DolTag(hexToBytes("9F21"), "Transaction Time (HHMMSS)", hexToBytes(timeBcd)),
            DolTag(hexToBytes("9F7C"), "Merchant Custom Data", hexToBytes("0000000000000000000000000000"))
        )
    }

    /**
     * Get default DOL value for a tag, with optional alternate TTQ.
     * Matches getDolValue(byte[], byte[]) from reference DolValues.java
     */
    private fun getDolValue(tagBytes: ByteArray, alternativeTtq: ByteArray): ByteArray? {
        // If tag is 0x9F66 (TTQ), append the alternate selector to look up variant
        val tagByteLookup: ByteArray
        if (tagBytes.contentEquals(byteArrayOf(0x9F.toByte(), 0x66.toByte()))) {
            tagByteLookup = ByteArray(3)
            System.arraycopy(tagBytes, 0, tagByteLookup, 0, 2)
            System.arraycopy(alternativeTtq, 0, tagByteLookup, 2, 1)
        } else {
            tagByteLookup = tagBytes.clone()
        }

        // Build fresh DOL list each time with current dynamic values
        val currentDolList = buildDolList()
        for (dol in currentDolList) {
            if (dol.tag.contentEquals(tagByteLookup)) {
                return dol.defaultValue
            }
        }
        return null
    }

    /**
     * Get human-readable name for a DOL tag
     */
    private fun getDolName(tagBytes: ByteArray): String {
        for (dol in buildDolList()) {
            if (dol.tag.contentEquals(tagBytes)) {
                return dol.tagName
            }
        }
        return "Tag not found"
    }

    // =====================================================================
    // PDOL/CDOL Tag-and-Length Parser
    // =====================================================================

    /**
     * Parse tag-and-length pairs from a DOL byte array.
     *
     * DOL is NOT TLV encoded - it contains only tag bytes and their expected
     * lengths. The terminal constructs the values based on this specification.
     *
     * Handles single-byte tags (e.g. 0x95, 0x9C) and multi-byte tags
     * (e.g. 0x9F38, 0x5F2A) per ISO 7816 encoding rules.
     */
    private fun parseTagAndLength(data: ByteArray): List<Pair<ByteArray, Int>> {
        val result = mutableListOf<Pair<ByteArray, Int>>()
        var i = 0

        while (i < data.size) {
            // Read tag bytes
            val tagStart = i
            val firstByte = data[i].toInt() and 0xFF

            if ((firstByte and 0x1F) == 0x1F) {
                // Multi-byte tag: low 5 bits of first byte are all 1s
                i++
                // Subsequent bytes have high bit set until the last one
                while (i < data.size && (data[i].toInt() and 0x80) != 0) {
                    i++
                }
                if (i < data.size) i++ // include the last tag byte
            } else {
                // Single-byte tag
                i++
            }

            val tagBytes = data.copyOfRange(tagStart, i)

            // Read length (single byte in DOL context)
            if (i >= data.size) break
            val length = data[i].toInt() and 0xFF
            i++

            result.add(Pair(tagBytes, length))
        }

        return result
    }

    // =====================================================================
    // BER-TLV Parser
    // =====================================================================

    /**
     * Represents a parsed BER-TLV node.
     */
    private data class TlvNode(
        val tag: ByteArray,
        val value: ByteArray,
        val isConstructed: Boolean,
        val children: List<TlvNode> = emptyList()
    )

    /**
     * Parse BER-TLV encoded data into a tree of TlvNode objects.
     *
     * Properly handles:
     * - Single and multi-byte tags (ISO 7816)
     * - Single and multi-byte length fields (BER encoding)
     * - Nested/constructed tags (recursive parsing)
     * - Padding bytes (0x00 / 0xFF)
     */
    private fun parseTlv(data: ByteArray): List<TlvNode> {
        val nodes = mutableListOf<TlvNode>()
        var i = 0

        while (i < data.size) {
            // Skip padding bytes
            if (data[i] == 0x00.toByte() || data[i] == 0xFF.toByte()) {
                i++
                continue
            }

            // === Read tag ===
            val tagStart = i
            val firstByte = data[i].toInt() and 0xFF
            val isConstructed = (firstByte and 0x20) != 0

            if ((firstByte and 0x1F) == 0x1F) {
                // Multi-byte tag
                i++
                while (i < data.size && (data[i].toInt() and 0x80) != 0) {
                    i++
                }
                if (i < data.size) i++
            } else {
                i++
            }
            if (i > data.size) break
            val tagBytes = data.copyOfRange(tagStart, i)

            // === Read length ===
            if (i >= data.size) break
            val firstLenByte = data[i].toInt() and 0xFF
            i++

            val length: Int
            if (firstLenByte <= 0x7F) {
                // Short form: single byte
                length = firstLenByte
            } else if (firstLenByte == 0x81) {
                // Long form: 1 subsequent byte
                if (i >= data.size) break
                length = data[i].toInt() and 0xFF
                i++
            } else if (firstLenByte == 0x82) {
                // Long form: 2 subsequent bytes
                if (i + 1 >= data.size) break
                length = ((data[i].toInt() and 0xFF) shl 8) or (data[i + 1].toInt() and 0xFF)
                i += 2
            } else {
                // Unsupported length encoding, stop
                break
            }

            // === Read value ===
            val actualLength = minOf(length, data.size - i)
            if (actualLength < 0) break
            val value = data.copyOfRange(i, i + actualLength)
            i += actualLength

            // Parse children if constructed
            val children = if (isConstructed && value.isNotEmpty()) {
                try {
                    parseTlv(value)
                } catch (e: Exception) {
                    emptyList()
                }
            } else {
                emptyList()
            }

            nodes.add(TlvNode(tagBytes, value, isConstructed, children))
        }

        return nodes
    }

    /**
     * Find the first occurrence of a tag in the TLV tree (recursive depth-first search).
     */
    private fun findTagValue(nodes: List<TlvNode>, targetTag: ByteArray): ByteArray? {
        for (node in nodes) {
            if (node.tag.contentEquals(targetTag)) {
                return node.value
            }
            if (node.children.isNotEmpty()) {
                val found = findTagValue(node.children, targetTag)
                if (found != null) return found
            }
        }
        return null
    }

    /**
     * Find ALL occurrences of a tag in the TLV tree (recursive depth-first search).
     */
    private fun findAllTagValues(nodes: List<TlvNode>, targetTag: ByteArray, results: MutableList<ByteArray>) {
        for (node in nodes) {
            if (node.tag.contentEquals(targetTag)) {
                results.add(node.value)
            }
            if (node.children.isNotEmpty()) {
                findAllTagValues(node.children, targetTag, results)
            }
        }
    }

    // =====================================================================
    // Card Data Extraction (matching reference Step 7)
    // =====================================================================

    /**
     * Extract PAN from Track 2 Equivalent Data.
     * Format: [PAN] D [YYMM] [Service Code] [Discretionary Data]
     * Matching getPanFromTrack2EquivalentData from reference.
     */
    private fun getPanFromTrack2EquivalentData(track2Hex: String): String? {
        val separator = track2Hex.uppercase().indexOf("D")
        if (separator <= 0) return null
        return removeTrailingF(track2Hex.substring(0, separator))
    }

    /**
     * Extract expiration date from Track 2 Equivalent Data.
     * Returns 4 chars (YYMM) after the 'D' separator.
     * Matching getExpirationDateFromTrack2EquivalentData from reference.
     */
    private fun getExpirationDateFromTrack2EquivalentData(track2Hex: String): String? {
        val separator = track2Hex.uppercase().indexOf("D")
        if (separator <= 0 || separator + 5 > track2Hex.length) return null
        return track2Hex.substring(separator + 1, separator + 5)
    }

    /**
     * Remove trailing 'F' padding from PAN.
     * PANs are right-padded with 'F' to fill 16 bytes in BCD encoding.
     * Matching removeTrailingF from reference.
     */
    private fun removeTrailingF(input: String): String {
        var index = input.length - 1
        while (index >= 0 && (input[index] == 'f' || input[index] == 'F')) {
            index--
        }
        return input.substring(0, index + 1)
    }

    /**
     * Format expiry date for display.
     * Handles both YYMM (4 chars) and YYMMDD (6 chars) formats.
     */
    private fun formatExpiryForDisplay(expiryDate: String?): String {
        if (expiryDate == null) return "Expiration date: unknown"
        return "Expiration date (${if (expiryDate.length == 4) "YYMM" else "YYMMDD"}): $expiryDate"
    }

    // =====================================================================
    // Response Validation
    // =====================================================================

    /**
     * Check if response ends with 0x9000 (success).
     * Returns data without status bytes, or null if failed.
     * Matching checkResponse from reference.
     */
    private fun checkResponse(data: ByteArray): ByteArray? {
        if (data.size < 2) return null
        val status = ((data[data.size - 2].toInt() and 0xFF) shl 8) or
                (data[data.size - 1].toInt() and 0xFF)
        return if (status == 0x9000) {
            data.copyOfRange(0, data.size - 2)
        } else {
            null
        }
    }

    // =====================================================================
    // TLV Pretty Printer
    // =====================================================================

    /**
     * Simple pretty-print of TLV data for logging.
     */
    private fun prettyPrintTlv(data: ByteArray): String {
        return try {
            val nodes = parseTlv(data)
            val sb = StringBuilder()
            prettyPrintNodes(nodes, sb, 0)
            sb.toString()
        } catch (e: Exception) {
            "  (unable to parse TLV: ${e.message})"
        }
    }

    private fun prettyPrintNodes(nodes: List<TlvNode>, sb: StringBuilder, indent: Int) {
        val prefix = "  ".repeat(indent)
        for (node in nodes) {
            val tagHex = bytesToHex(node.tag)
            if (node.isConstructed && node.children.isNotEmpty()) {
                sb.append("${prefix}$tagHex (constructed, ${node.value.size} bytes)\n")
                prettyPrintNodes(node.children, sb, indent + 1)
            } else {
                sb.append("${prefix}$tagHex ${bytesToHex(node.value)}\n")
            }
        }
    }

    // =====================================================================
    // Country & Device Info
    // =====================================================================

    /**
     * Convert ISO 3166-1 numeric country code (from tag 0x5F28) to country name.
     * The code is BCD-encoded, e.g. "0356" → 356 → India.
     */
    private fun getCountryName(numericCodeHex: String?): String {
        if (numericCodeHex.isNullOrEmpty()) return "Unknown"
        val code = numericCodeHex.trimStart('0').toIntOrNull() ?: return numericCodeHex
        return ISO_COUNTRY_CODES[code] ?: "Country $numericCodeHex"
    }

    /**
     * Get device country information from locale and telephony.
     */
    private fun getDeviceCountryInfo(): Map<String, String> {
        val info = mutableMapOf<String, String>()
        val locale = Locale.getDefault()
        info["locale_country"] = locale.country
        info["locale_country_name"] = locale.displayCountry
        info["locale_language"] = locale.language

        try {
            val tm = activity.getSystemService(Context.TELEPHONY_SERVICE) as? TelephonyManager
            if (tm != null) {
                val simCountry = tm.simCountryIso?.uppercase() ?: ""
                val networkCountry = tm.networkCountryIso?.uppercase() ?: ""
                if (simCountry.isNotEmpty()) info["sim_country"] = simCountry
                if (networkCountry.isNotEmpty()) info["network_country"] = networkCountry
            }
        } catch (e: Exception) {
            Log.w(TAG, "Could not get telephony info: ${e.message}")
        }

        return info
    }

    // =====================================================================
    // Utility Methods
    // =====================================================================

    private fun detectCardType(aid: String): String {
        val aidUpper = aid.uppercase()
        return when {
            VISA_AIDS.any { aidUpper.startsWith(it.uppercase()) } -> "VISA"
            MASTERCARD_AIDS.any { aidUpper.startsWith(it.uppercase()) } -> "MASTERCARD"
            RUPAY_AIDS.any { aidUpper.startsWith(it.uppercase()) } -> "RUPAY"
            AMEX_AIDS.any { aidUpper.startsWith(it.uppercase()) } -> "AMEX"
            else -> "UNKNOWN"
        }
    }

    /**
     * Split a byte array into fixed-size chunks.
     * Matching divideArray from reference.
     */
    private fun divideArray(source: ByteArray, chunkSize: Int): List<ByteArray> {
        val result = mutableListOf<ByteArray>()
        var start = 0
        while (start < source.size) {
            val end = minOf(source.size, start + chunkSize)
            result.add(source.copyOfRange(start, end))
            start += chunkSize
        }
        return result
    }

    /**
     * Convert integer to byte array using BigInteger.
     * Matching intToByteArray from reference.
     */
    private fun intToByteArray(value: Int): ByteArray {
        return BigInteger.valueOf(value.toLong()).toByteArray()
    }

    private fun vibrate() {
        try {
            val vibrator = activity.getSystemService(Activity.VIBRATOR_SERVICE) as Vibrator
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.O) {
                vibrator.vibrate(VibrationEffect.createOneShot(150, 10))
            } else {
                @Suppress("DEPRECATION")
                vibrator.vibrate(200)
            }
        } catch (e: Exception) {
            Log.w(TAG, "Vibration failed: ${e.message}")
        }
    }

    private fun notifyFlutter(method: String, data: Map<String, Any>) {
        activity.runOnUiThread {
            try {
                methodChannel?.invokeMethod(method, data)
            } catch (e: Exception) {
                Log.e(TAG, "Error notifying Flutter: ${e.message}")
            }
        }
    }

    // --- Hex conversion utilities ---

    private fun bytesToHex(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            sb.append(Integer.toString((b.toInt() and 0xFF) + 0x100, 16).substring(1))
        }
        return sb.toString()
    }

    private fun bytesToHexBlank(bytes: ByteArray): String {
        if (bytes.isEmpty()) return ""
        val sb = StringBuilder()
        for (b in bytes) {
            sb.append(Integer.toString((b.toInt() and 0xFF) + 0x100, 16).substring(1))
            sb.append(' ')
        }
        return sb.toString()
    }

    private fun hexToBytes(hex: String): ByteArray {
        val cleanHex = hex.replace(" ", "")
        val bytes = ByteArray(cleanHex.length / 2)
        for (i in bytes.indices) {
            bytes[i] = Integer.parseInt(cleanHex.substring(2 * i, 2 * i + 2), 16).toByte()
        }
        return bytes
    }

    private fun byteToHex(data: Byte): String {
        val hex = data.toInt() and 0xFF
        return Integer.toHexString(hex)
    }

    private fun trimStringRight(data: String, len: Int): String {
        var s = data
        if (s.length >= len) {
            s = s.substring(0, len - 1)
        }
        while (s.length < len) {
            s += " "
        }
        return s
    }

    /**
     * PHASE 4.1: Build a GENERATE AC response (Format 2 / tag 77) from a GPO response hex.
     *
     * VISA qVSDC cards generate the ARQC during GPO — they return 9F26 (AC), 9F27 (CID),
     * 9F36 (ATC) and 9F10 (IAD) in the GPO template. A separate GENERATE AC command is
     * not supported on these cards (returns SW 6A81).
     *
     * This function extracts 9F26/9F27/9F36/9F10 from the stored GPO response and wraps
     * them in a Format-2 (tag 77) GENERATE AC response that the HCE layer can serve when
     * the POS terminal eventually sends its own GENERATE AC command.
     *
     * Returns null if required tags are absent.
     */
    private fun buildARQCResponseFromGPO(gpoHex: String): String? {
        return try {
            // Strip trailing 9000 before parsing
            val rawHex = if (gpoHex.uppercase().endsWith("9000"))
                gpoHex.dropLast(4) else gpoHex
            val tlv = parseTlv(hexToBytes(rawHex))

            val arqc = findTagValue(tlv, byteArrayOf(0x9F.toByte(), 0x26.toByte())) ?: return null
            val atc  = findTagValue(tlv, byteArrayOf(0x9F.toByte(), 0x36.toByte())) ?: return null
            val cid  = findTagValue(tlv, byteArrayOf(0x9F.toByte(), 0x27.toByte()))
            val iad  = findTagValue(tlv, byteArrayOf(0x9F.toByte(), 0x10.toByte()))

            val cidHex   = if (cid != null) bytesToHex(cid) else "80" // default ARQC
            val arqcHex  = bytesToHex(arqc)
            val atcHex   = bytesToHex(atc)

            // Build body: 9F27 + 9F36 + 9F26 [+ 9F10 if present]
            val base = "9F2701${cidHex}9F3602${atcHex}9F2608${arqcHex}"
            val body = if (iad != null) {
                val iadHex    = bytesToHex(iad)
                val iadLenHex = (iad.size).toString(16).uppercase().padStart(2, '0')
                "${base}9F10${iadLenHex}${iadHex}"
            } else base

            val outerLen = (body.length / 2).toString(16).uppercase().padStart(2, '0')
            "77${outerLen}${body}9000"
        } catch (e: Exception) {
            Log.w(TAG, "PHASE 4.1: buildARQCResponseFromGPO error: ${e.message}")
            null
        }
    }
}