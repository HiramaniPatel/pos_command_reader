import 'package:flutter/material.dart';

/// Visual credit card display widget showing decoded EMV card details.
///
/// Displays PAN (masked), expiry date, card type, issuer country,
/// and application label in a card-like format.
class CardDisplayWidget extends StatelessWidget {
  final String? pan;
  final String? expiryDate;
  final String cardType;
  final String? applicationLabel;
  final String? issuerCountry;
  final String? cardholderName;
  final bool isActive;
  final VoidCallback? onTap;

  const CardDisplayWidget({
    Key? key,
    this.pan,
    this.expiryDate,
    required this.cardType,
    this.applicationLabel,
    this.issuerCountry,
    this.cardholderName,
    this.isActive = true,
    this.onTap,
  }) : super(key: key);

  /// Create from a raw G8 data map (as returned by native reader).
  factory CardDisplayWidget.fromG8Data(Map<String, dynamic> g8Data, {VoidCallback? onTap}) {
    return CardDisplayWidget(
      pan: g8Data['pan'] as String?,
      expiryDate: g8Data['expiryDate'] as String?,
      cardType: g8Data['cardType'] as String? ?? 'UNKNOWN',
      applicationLabel: g8Data['applicationLabel'] as String?,
      issuerCountry: g8Data['issuerCountryName'] as String?,
      onTap: onTap,
    );
  }

  /// Create from stored EMV responses map.
  factory CardDisplayWidget.fromStoredData(Map<String, dynamic> storedData, {VoidCallback? onTap}) {
    final responses = storedData['responses'] as Map<String, dynamic>?;
    return CardDisplayWidget(
      pan: responses?['PAN'] as String?,
      expiryDate: responses?['EXPIRY_DATE'] as String?,
      cardType: storedData['cardType'] as String? ?? responses?['CARD_TYPE'] as String? ?? 'UNKNOWN',
      applicationLabel: responses?['APPLICATION_LABEL'] as String?,
      issuerCountry: responses?['ISSUER_COUNTRY_NAME'] as String?,
      onTap: onTap,
    );
  }

  String get _maskedPan {
    if (pan == null || pan!.isEmpty) return '**** **** **** ****';
    final p = pan!.replaceAll(RegExp(r'\s'), '');
    if (p.length < 13) return p;
    final last4 = p.substring(p.length - 4);
    final first6 = p.substring(0, 6);
    return '$first6 ** **** $last4';
  }

  String get _formattedExpiry {
    if (expiryDate == null || expiryDate!.isEmpty) return '--/--';
    final e = expiryDate!.replaceAll(RegExp(r'\s'), '');
    // Handle YYMMDD format
    if (e.length == 6) {
      return '${e.substring(2, 4)}/${e.substring(0, 2)}';
    }
    // Handle YYMM format
    if (e.length == 4) {
      return '${e.substring(2, 4)}/${e.substring(0, 2)}';
    }
    return e;
  }

  Color get _cardColor {
    switch (cardType.toUpperCase()) {
      case 'VISA':
        return const Color(0xFF1A1F71);
      case 'MASTERCARD':
        return const Color(0xFFEB001B);
      case 'RUPAY':
        return const Color(0xFF097969);
      default:
        return Colors.blueGrey.shade800;
    }
  }

  Color get _cardAccent {
    switch (cardType.toUpperCase()) {
      case 'VISA':
        return const Color(0xFF2E50A2);
      case 'MASTERCARD':
        return const Color(0xFFF79E1B);
      case 'RUPAY':
        return const Color(0xFF40B982);
      default:
        return Colors.blueGrey.shade600;
    }
  }

  IconData get _networkIcon {
    switch (cardType.toUpperCase()) {
      case 'VISA':
        return Icons.credit_card;
      case 'MASTERCARD':
        return Icons.credit_card;
      case 'RUPAY':
        return Icons.credit_card;
      default:
        return Icons.credit_card_off;
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: double.infinity,
        height: 210,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [_cardColor, _cardAccent],
          ),
          boxShadow: [
            BoxShadow(
              color: _cardColor.withAlpha(80),
              blurRadius: 12,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top row: card type + active indicator
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Icon(_networkIcon, color: Colors.white, size: 28),
                      const SizedBox(width: 8),
                      Text(
                        cardType.toUpperCase(),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 2,
                        ),
                      ),
                    ],
                  ),
                  if (isActive)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.green.shade400,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'ACTIVE',
                        style: TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),

              const SizedBox(height: 8),

              // Application label
              if (applicationLabel != null && applicationLabel!.isNotEmpty)
                Text(
                  applicationLabel!.trim(),
                  style: TextStyle(
                    color: Colors.white.withAlpha(180),
                    fontSize: 12,
                  ),
                ),

              const Spacer(),

              // PAN
              Text(
                _maskedPan,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 3,
                  fontFamily: 'monospace',
                ),
              ),

              const SizedBox(height: 12),

              // Bottom row: expiry + country
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'VALID THRU',
                        style: TextStyle(
                          color: Colors.white.withAlpha(150),
                          fontSize: 9,
                          letterSpacing: 1,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _formattedExpiry,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  if (cardholderName != null && cardholderName!.isNotEmpty)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Text(
                          cardholderName!.toUpperCase(),
                          style: TextStyle(
                            color: Colors.white.withAlpha(200),
                            fontSize: 12,
                            letterSpacing: 1,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  if (issuerCountry != null && issuerCountry!.isNotEmpty)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          'ISSUER',
                          style: TextStyle(
                            color: Colors.white.withAlpha(150),
                            fontSize: 9,
                            letterSpacing: 1,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          issuerCountry!,
                          style: TextStyle(
                            color: Colors.white.withAlpha(220),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
