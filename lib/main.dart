import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:nfc_manager/nfc_manager.dart';
import 'package:nfc_manager/nfc_manager_android.dart';
import 'package:nfc_manager/nfc_manager_ios.dart';
import 'package:nfc_manager/ndef_record.dart';

void main() {
  runApp(const NfcSampleApp());
}

class NfcSampleApp extends StatelessWidget {
  const NfcSampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NFC Scanner',
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.blue),
        useMaterial3: true,
      ),
      home: const NfcScannerScreen(),
    );
  }
}

class NfcScannerScreen extends StatefulWidget {
  const NfcScannerScreen({super.key});

  @override
  State<NfcScannerScreen> createState() => _NfcScannerScreenState();
}

class _NfcScannerScreenState extends State<NfcScannerScreen> {
  bool _isNfcAvailable = false;
  bool _isScanning = false;
  String _scannedContent = '';
  String _statusMessage = 'Checking NFC availability...';

  @override
  void initState() {
    super.initState();
    _checkNfcAvailability();
  }

  Future<void> _checkNfcAvailability() async {
    // try {
    //   bool isAvailable = await NfcManager.instance.isAvailable();
    //   setState(() {
    //     _isNfcAvailable = isAvailable;
    //     _statusMessage = isAvailable
    //         ? 'NFC Available ✓'
    //         : 'NFC Not Available ✗';
    //   });
    // } on PlatformException catch (e) {
    //   setState(() {
    //     _isNfcAvailable = false;
    //     _statusMessage = 'NFC not supported on this device: ${e.message}';
    //   });
    // } catch (e) {
    //   setState(() {
    //     _isNfcAvailable = false;
    //     _statusMessage = 'Error checking NFC: $e';
    //   });
    // }

      _isNfcAvailable = true;
      _statusMessage = 'NFC Available ✓';
  }

  Future<void> _startNfcScan() async {
    if (!_isNfcAvailable) return;

    setState(() {
      _isScanning = true;
      _scannedContent = '';
      _statusMessage = 'Ready to scan...';
    });

    // Show scanning dialog on Android for consistency with iOS system dialog
    if (Platform.isAndroid) {
      _showAndroidScanningDialog();
    }

    try {
      await NfcManager.instance.startSession(
        pollingOptions: {
          NfcPollingOption.iso14443,
          NfcPollingOption.iso15693,
          NfcPollingOption.iso18092,
        },
        alertMessageIos: 'Hold your device near the NFC tag',
        onDiscovered: (NfcTag tag) async {
          try {
            String content = await _processNfcTag(tag);
            
            setState(() {
              _scannedContent = content;
              _statusMessage = 'Tag scanned successfully!';
              _isScanning = false;
            });

            // Dismiss Android dialog if shown
            if (Platform.isAndroid && mounted) {
              Navigator.of(context, rootNavigator: true).pop();
            }

            await NfcManager.instance.stopSession();
          } catch (e) {
            _handleScanError('Error reading tag: $e');
          }
        },
        onSessionErrorIos: (error) {
          _handleScanError('Scan error: ${error.message}');
        },
      );
    } on PlatformException catch (e) {
      _handleScanError('NFC error: ${e.message}');
    } catch (e) {
      _handleScanError('Unexpected error: $e');
    }
  }

  Future<String> _processNfcTag(NfcTag tag) async {
    NdefMessage? message;
    
    // Platform-specific NDEF reading
    if (Platform.isAndroid) {
      final nfcTagAndroid = NfcTagAndroid.from(tag);
      if (nfcTagAndroid == null) {
        return 'Could not read Android NFC tag';
      }
      final ndefAndroid = NdefAndroid.from(tag);
      if (ndefAndroid == null) {
        return 'Tag is not NDEF formatted';
      }
      message = await ndefAndroid.getNdefMessage();
    } else if (Platform.isIOS) {
      final ndefIos = NdefIos.from(tag);
      if (ndefIos == null) {
        return 'Tag is not NDEF formatted';
      }
      message = await ndefIos.readNdef();
    }
    
    if (message == null || message.records.isEmpty) {
      return 'No NDEF records found on tag';
    }

    List<String> textRecords = [];
    
    for (NdefRecord record in message.records) {
      String? text = _extractTextFromRecord(record);
      if (text != null && text.isNotEmpty) {
        textRecords.add(_formatContent(text));
      }
    }

    if (textRecords.isEmpty) {
      return 'No text records found on tag';
    }

    return textRecords.join('\n\n--- Next Record ---\n\n');
  }

  String? _extractTextFromRecord(NdefRecord record) {
    final Uint8List payload = record.payload;
    final Uint8List type = record.type;
    
    // Handle Text records (TNF = Well-Known, Type = "T")
    if (record.typeNameFormat == TypeNameFormat.wellKnown &&
        type.isNotEmpty &&
        type[0] == 0x54) { // 'T' for Text
      
      if (payload.isEmpty) return null;
      
      // First byte contains status byte (encoding and language code length)
      int statusByte = payload[0];
      int languageCodeLength = statusByte & 0x3F;
      
      // Skip status byte and language code to get the actual text
      if (payload.length > 1 + languageCodeLength) {
        return utf8.decode(
          payload.sublist(1 + languageCodeLength),
          allowMalformed: true,
        );
      }
    }
    
    // Handle URI records - return as text
    if (record.typeNameFormat == TypeNameFormat.wellKnown &&
        type.isNotEmpty &&
        type[0] == 0x55) { // 'U' for URI
      return _decodeUriRecord(payload);
    }
    
    // Handle MIME type records (like text/plain)
    if (record.typeNameFormat == TypeNameFormat.media) {
      String mimeType = utf8.decode(type, allowMalformed: true);
      if (mimeType.startsWith('text/')) {
        return utf8.decode(payload, allowMalformed: true);
      }
    }
    
    // Fallback: try to decode payload as UTF-8
    if (payload.isNotEmpty) {
      try {
        return utf8.decode(payload, allowMalformed: true);
      } catch (_) {
        return null;
      }
    }
    
    return null;
  }

  String _decodeUriRecord(Uint8List payload) {
    if (payload.isEmpty) return '';
    
    const List<String> uriPrefixes = [
      '',
      'http://www.',
      'https://www.',
      'http://',
      'https://',
      'tel:',
      'mailto:',
      'ftp://anonymous:anonymous@',
      'ftp://ftp.',
      'ftps://',
      'sftp://',
      'smb://',
      'nfs://',
      'ftp://',
      'dav://',
      'news:',
      'telnet://',
      'imap:',
      'rtsp://',
      'urn:',
      'pop:',
      'sip:',
      'sips:',
      'tftp:',
      'btspp://',
      'btl2cap://',
      'btgoep://',
      'tcpobex://',
      'irdaobex://',
      'file://',
      'urn:epc:id:',
      'urn:epc:tag:',
      'urn:epc:pat:',
      'urn:epc:raw:',
      'urn:epc:',
      'urn:nfc:',
    ];
    
    int prefixIndex = payload[0];
    String prefix = prefixIndex < uriPrefixes.length ? uriPrefixes[prefixIndex] : '';
    String uri = utf8.decode(payload.sublist(1), allowMalformed: true);
    
    return '$prefix$uri';
  }

  String _formatContent(String text) {
    // Try to parse as JSON and pretty-print if valid
    try {
      dynamic parsed = jsonDecode(text);
      const encoder = JsonEncoder.withIndent('  ');
      return encoder.convert(parsed);
    } catch (_) {
      // Not valid JSON, return as plain text
      return text;
    }
  }

  void _handleScanError(String errorMessage) {
    setState(() {
      _statusMessage = errorMessage;
      _isScanning = false;
    });

    // Dismiss Android dialog if shown
    if (Platform.isAndroid && mounted) {
      try {
        Navigator.of(context, rootNavigator: true).pop();
      } catch (_) {
        // Dialog may already be dismissed
      }
    }

    NfcManager.instance.stopSession(errorMessageIos: errorMessage);
  }

  Future<void> _cancelScan() async {
    // Dismiss Android dialog if shown
    if (Platform.isAndroid && mounted) {
      try {
        Navigator.of(context, rootNavigator: true).pop();
      } catch (_) {
        // Dialog may already be dismissed
      }
    }

    await NfcManager.instance.stopSession();
    
    setState(() {
      _isScanning = false;
      _statusMessage = 'Scan cancelled';
    });
  }

  void _showAndroidScanningDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 16),
              Icon(
                Icons.nfc,
                size: 64,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 24),
              const Text(
                'Ready to Scan',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Hold your device near the NFC tag',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  color: Colors.grey,
                ),
              ),
              const SizedBox(height: 24),
              const CircularProgressIndicator(),
              const SizedBox(height: 24),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                _cancelScan();
              },
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('NFC Scanner'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // NFC Availability Status
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _isNfcAvailable
                    ? Colors.green.withOpacity(0.1)
                    : Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: _isNfcAvailable ? Colors.green : Colors.red,
                  width: 1,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    _isNfcAvailable ? Icons.check_circle : Icons.cancel,
                    color: _isNfcAvailable ? Colors.green : Colors.red,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _statusMessage,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: _isNfcAvailable ? Colors.green[700] : Colors.red[700],
                    ),
                  ),
                ],
              ),
            ),
            
            const SizedBox(height: 24),
            
            // Scan Buttons
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isNfcAvailable && !_isScanning
                        ? _startNfcScan
                        : null,
                    icon: const Icon(Icons.nfc),
                    label: const Text('Start Scan'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      foregroundColor: Theme.of(context).colorScheme.onPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: _isScanning ? _cancelScan : null,
                    icon: const Icon(Icons.cancel),
                    label: const Text('Cancel Scan'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      backgroundColor: Colors.red,
                      foregroundColor: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
            
            const SizedBox(height: 24),
            
            // Scanned Content Label
            Text(
              'Scanned Content:',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
            
            const SizedBox(height: 8),
            
            // Scanned Content Display
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    _scannedContent.isEmpty
                        ? 'No content scanned yet.\nTap "Start Scan" and hold your device near an NFC tag.'
                        : _scannedContent,
                    style: TextStyle(
                      fontSize: 14,
                      fontFamily: 'monospace',
                      color: _scannedContent.isEmpty
                          ? Theme.of(context).colorScheme.onSurfaceVariant
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
