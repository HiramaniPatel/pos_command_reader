# G8 EMV Reader Integration Summary

## Overview
This document describes the integration of the TalkToYourCreditCardG8-master EMV card reader into the existing pos_command_reader Flutter application.

## What Was Integrated

### 1. Native Android G8 EMV Reader Service
**File:** `android/app/src/main/kotlin/com/example/pos_command_reader/G8EMVReader.kt`

A Kotlin-based native Android service that implements the standard EMV card reading flow:
- **SELECT PPSE** - Payment System Environment selection
- **SELECT AID** - Application ID selection with automatic card type detection
- **GET PROCESSING OPTIONS** - Dynamic GPO command generation based on PDOL
- **READ RECORD** - Reading card data files from AFL (Application File Locator)

**Supported Card Types:**
- VISA (A000000003...)
- MasterCard (A000000004...)
- RuPay (A000000524...)

**Key Features:**
- Uses Android's `NfcAdapter.ReaderCallback` for card detection
- Implements proper PDOL (Processing Options Data Object List) parsing
- Extracts PAN and expiry date from card records
- Provides detailed logging for debugging
- Vibration feedback on card detection

### 2. MethodChannel Communication
**File:** `android/app/src/main/kotlin/com/example/pos_command_reader/MainActivity.kt`

Added a new MethodChannel `g8_emv_reader_channel` for Flutter-Android communication:
- `startG8Reading()` - Enable NFC reader mode for G8
- `stopG8Reading()` - Disable NFC reader mode
- `isG8Available()` - Check if NFC is available

### 3. Flutter G8 Service Wrapper
**File:** `lib/services/g8_emv_service.dart`

Dart service that provides:
- MethodChannel communication with native Android
- Stream-based event handling (success/error/progress)
- Data conversion from G8 format to standard EMV format
- Compatibility with existing `StorageService`

**Key Methods:**
- `G8EMVService.initialize()` - Initialize the service
- `G8EMVService.startReading()` - Start card reading
- `G8EMVService.processG8Result()` - Convert G8 data to standard format
- `G8EMVService.getCardType()` - Get detected card type
- `G8EMVService.getPAN()` - Get card number
- `G8EMVService.getExpiryDate()` - Get expiry date

### 4. G8 Reader Screen
**File:** `lib/screens/g8_emv_reader_screen.dart`

New Flutter screen that provides:
- UI for G8 card reading
- Real-time log display
- Card data visualization
- Integration with existing storage

### 5. Updated Home Screen
**File:** `lib/screens/home_screen.dart`

Added new "G8 Reader" card alongside existing options:
- Read EMV Card (existing)
- **G8 Reader (new)**
- POS Simulation (existing)

## Data Flow

```
┌─────────────────────────────────────────────────────────────────┐
│                         USER TAPS CARD                          │
└─────────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌─────────────────────────────────────────────────────────────────┐
│  Android Native (G8EMVReader.kt)                                │
│  ├─ Detects NFC tag via ReaderCallback                         │
│  ├─ Connects via IsoDep                                        │
│  ├─ Executes EMV sequence:                                       │
│  │   1. SELECT PPSE                                             │
│  │   2. SELECT AID (detects card type)                         │
│  │   3. GET PROCESSING OPTIONS (builds PDOL)                   │
│  │   4. READ RECORD (extracts PAN/expiry)                      │
│  └─ Sends result to Flutter via MethodChannel                  │
└─────────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌─────────────────────────────────────────────────────────────────┐
│  Flutter (G8EMVService)                                         │
│  ├─ Receives native callbacks                                   │
│  ├─ Processes G8 data format                                     │
│  ├─ Converts to standard EMV format                             │
│  └─ Stores via StorageService                                    │
└─────────────────────────────────────────────────────────────────┘
                              │
                              ▼
┌─────────────────────────────────────────────────────────────────┐
│  StorageService                                                  │
│  ├─ Stores responses in SharedPreferences                        │
│  ├─ Creates VirtualCardDisplay                                   │
│  └─ Data now available for POS Simulation                        │
└─────────────────────────────────────────────────────────────────┘
```

## Data Format Compatibility

### G8 Response Format
```json
{
  "cardType": "VISA",
  "pan": "4111111111111234",
  "expiryDate": "12/25",
  "responses": {
    "PPSE": "6F3C840E325041...",
    "AID": "6F3B8407A00000...",
    "GPO": "7712A508880101...",
    "READ_RECORD_1_SFI2_R1": "7021...",
    "READ_RECORD_2_SFI2_R2": "701E..."
  },
  "log": "=== STEP 1: SELECT PPSE ===\n..."
}
```

### Standard EMV Format (after conversion)
```json
{
  "CARD_TYPE": "VISA",
  "PAN": "4111111111111234",
  "EXPIRY_DATE": "12/25",
  "PPSE": "6F3C840E325041...",
  "AID": "6F3B8407A00000...",
  "GPO": "7712A508880101...",
  "READ_RECORD_1": "7021...",
  "READ_RECORD_2": "701E...",
  "G8_LOG": "=== STEP 1: SELECT PPSE ===\n..."
}
```

## Files Modified/Created

### New Files
1. `android/app/src/main/kotlin/com/example/pos_command_reader/G8EMVReader.kt`
2. `lib/services/g8_emv_service.dart`
3. `lib/screens/g8_emv_reader_screen.dart`

### Modified Files
1. `android/app/src/main/kotlin/com/example/pos_command_reader/MainActivity.kt`
   - Added G8 MethodChannel handlers
   - Added reader mode enable/disable methods

2. `android/app/src/main/AndroidManifest.xml`
   - Added `VIBRATE` permission

3. `lib/screens/home_screen.dart`
   - Added G8 Reader navigation card
   - Added info section explaining reader options

## Usage

### Starting G8 Reader
```dart
// Initialize
G8EMVService.initialize();

// Start reading
final result = await G8EMVService.startReading();

// Listen for results
G8EMVService.onReadSuccess.listen((data) {
  final responses = G8EMVService.processG8Result(data);
  final cardType = G8EMVService.getCardType(data);
  final pan = G8EMVService.getPAN(data);
  final expiry = G8EMVService.getExpiryDate(data);
  
  // Store data
  await StorageService.storeFixedEMVData(responses);
});
```

## Backward Compatibility

✅ **All existing functionality preserved:**
- Standard EMV reader (nfc_manager) works unchanged
- POS Simulation works with data from either reader
- StorageService format unchanged
- Existing screens and navigation preserved

## Testing

1. **Build the app:**
   ```bash
   flutter clean
   flutter pub get
   cd android
   ./gradlew clean
   cd ..
   flutter build apk
   ```

2. **Test G8 Reader:**
   - Tap "G8 Reader" on home screen
   - Hold EMV card to device
   - Verify card data is read and stored
   - Check POS Simulation works with G8 data

3. **Test Standard Reader:**
   - Tap "Read EMV Card" on home screen
   - Verify existing reader still works

## Troubleshooting

| Issue | Solution |
|-------|----------|
| G8 reader not starting | Check NFC is enabled in device settings |
| Card not detected | Ensure card supports contactless (EMV) |
| PDOL parsing error | Card may have non-standard PDOL format |
| Data not stored | Check StorageService is initialized |

## References

- Original G8 Project: TalkToYourCreditCardG8-master
- EMV Specifications: EMV Book 1-4
- Android NFC: https://developer.android.com/guide/topics/connectivity/nfc
