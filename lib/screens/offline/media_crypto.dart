// Offline Media Encryption & Local Decryption Streamer for UKO
//
// Stored files on disk are encrypted into the .uko container format:
//   [0..3]   Magic bytes: 'UKO1' (0x55, 0x4B, 0x4F, 0x31)
//   [4]      Version: 1
//   [5]      Format length N (e.g. 3 for 'mp4')
//   [6..13]  Format string (up to 8 bytes, e.g. 'mp4', 'mkv')
//   [14..29] Salt (16 bytes random)
//   [30..61] Content ID Hash (32 bytes SHA-256)
//   [62..63] Reserved (0x00, 0x00)
//   [64..]   Encrypted media stream (header metadata scrambled with HMAC-SHA256 keystream)
//
// External media players (VLC, MX Player, Windows Media Player) cannot demux or play the file.
// Playback inside UKO runs via a lightweight loopback HTTP server (127.0.0.1) that handles
// HTTP 206 Partial Content (Range requests) and descrambles bytes on-the-fly with 0 disk overhead.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

class MediaCrypto {
  MediaCrypto._();

  static const List<int> magicBytes = [0x55, 0x4B, 0x4F, 0x31]; // 'UKO1'
  static const int headerSize = 64;
  static const int encryptedHeaderBytes = 512 * 1024; // First 512 KB contains container atoms & codec init
  static const String appSecret = 'uko_media_drm_salt_2026';

  /// Generates a deterministic keystream block for masking/unmasking bytes at [blockIndex].
  static Uint8List _generateBlockKey(List<int> contentHash, List<int> salt, int blockIndex) {
    final blockBytes = Uint8List(4)..buffer.asByteData().setUint32(0, blockIndex, Endian.big);
    final hmac = Hmac(sha256, [...salt, ...utf8.encode(appSecret)]);
    final digest = hmac.convert([...contentHash, ...blockBytes]);
    return Uint8List.fromList(digest.bytes);
  }

  /// Masks/unmasks in-place a chunk of bytes spanning [startOffset, startOffset + data.length].
  static void transformChunk(Uint8List data, int startOffset, List<int> contentHash, List<int> salt) {
    if (startOffset >= encryptedHeaderBytes) return; // Beyond encrypted header zone

    final maxTransform = min(data.length, encryptedHeaderBytes - startOffset);
    const blockSize = 32; // SHA-256 digest length

    for (var i = 0; i < maxTransform; i++) {
      final absoluteOffset = startOffset + i;
      final blockIndex = absoluteOffset ~/ blockSize;
      final byteInBlock = absoluteOffset % blockSize;
      final key = _generateBlockKey(contentHash, salt, blockIndex);
      data[i] ^= key[byteInBlock];
    }
  }

  /// Returns true if the file starts with the UKO1 magic header.
  static Future<bool> isEncrypted(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) return false;
    final raf = await file.open(mode: FileMode.read);
    try {
      if (await raf.length() < headerSize) return false;
      final magic = await raf.read(4);
      return magic.length == 4 &&
          magic[0] == magicBytes[0] &&
          magic[1] == magicBytes[1] &&
          magic[2] == magicBytes[2] &&
          magic[3] == magicBytes[3];
    } finally {
      await raf.close();
    }
  }

  /// Encrypts a raw downloaded video file into an encrypted .uko file in place.
  static Future<String> encryptFile(String srcPath, String contentId, {String originalFormat = 'mp4'}) async {
    final srcFile = File(srcPath);
    if (!await srcFile.exists()) throw Exception('Source file not found: $srcPath');

    // If already encrypted, skip
    if (await isEncrypted(srcPath)) return srcPath;

    final destPath = srcPath.endsWith('.uko') ? srcPath : '${srcPath.replaceAll(RegExp(r'\.[^.]+$'), '')}.uko';
    final tempDest = File('$destPath.enc_tmp');
    if (await tempDest.exists()) await tempDest.delete();

    final srcRaf = await srcFile.open(mode: FileMode.read);
    final destRaf = await tempDest.open(mode: FileMode.write);

    try {
      final totalLength = await srcRaf.length();

      // 1. Generate salt and content hash
      final rng = Random.secure();
      final salt = Uint8List.fromList(List.generate(16, (_) => rng.nextInt(256)));
      final contentHash = Uint8List.fromList(sha256.convert(utf8.encode(contentId)).bytes);

      // 2. Build 64-byte UKO header
      final header = Uint8List(headerSize);
      header.setRange(0, 4, magicBytes);
      header[4] = 1; // version
      final fmtBytes = utf8.encode(originalFormat);
      header[5] = min(fmtBytes.length, 8);
      header.setRange(6, 6 + header[5], fmtBytes);
      header.setRange(14, 30, salt);
      header.setRange(30, 62, contentHash);
      header[62] = 0;
      header[63] = 0;

      await destRaf.writeFrom(header);

      // 3. Stream through data and encrypt the initial header region
      const bufferSize = 64 * 1024;
      var offset = 0;

      while (offset < totalLength) {
        final toRead = min(bufferSize, totalLength - offset);
        final chunk = await srcRaf.read(toRead);
        if (chunk.isEmpty) break;

        final u8chunk = Uint8List.fromList(chunk);
        transformChunk(u8chunk, offset, contentHash, salt);
        await destRaf.writeFrom(u8chunk);
        offset += chunk.length;
      }
    } finally {
      await srcRaf.close();
      await destRaf.close();
    }

    // Replace original with encrypted file
    if (await srcFile.exists() && srcFile.path != destPath) {
      await srcFile.delete();
    }
    final destFile = File(destPath);
    if (await destFile.exists()) await destFile.delete();
    await tempDest.rename(destPath);

    debugPrint('MediaCrypto: Successfully encrypted $srcPath -> $destPath');
    return destPath;
  }
}

/// A lightweight loopback HTTP server that decrypts the .uko file on-the-fly
/// and serves standard HTTP 206 Partial Content streams to media players.
class LocalDecryptionServer {
  LocalDecryptionServer._(this._server, this._filePath, this._format);

  final HttpServer _server;
  final String _filePath;
  final String _format;

  int get port => _server.port;
  String get streamUrl => 'http://127.0.0.1:$port/stream';

  static Future<LocalDecryptionServer> start(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) throw Exception('Video file not found: $filePath');

    // Read UKO header
    final raf = await file.open(mode: FileMode.read);
    List<int> salt;
    List<int> contentHash;
    String format = 'mp4';

    try {
      final header = await raf.read(MediaCrypto.headerSize);
      if (header.length < MediaCrypto.headerSize) {
        throw Exception('Invalid UKO header: file too short');
      }

      final fmtLen = header[5];
      if (fmtLen > 0 && fmtLen <= 8) {
        format = utf8.decode(header.sublist(6, 6 + fmtLen), allowMalformed: true);
      }
      salt = header.sublist(14, 30);
      contentHash = header.sublist(30, 62);
    } finally {
      await raf.close();
    }

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);

    final instance = LocalDecryptionServer._(server, filePath, format);
    server.listen((HttpRequest req) {
      instance._handleRequest(req, contentHash, salt);
    });

    return instance;
  }

  Future<void> _handleRequest(
    HttpRequest req,
    List<int> contentHash,
    List<int> salt,
  ) async {
    final file = File(_filePath);
    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }

    final totalPhysicalLength = await file.length();
    if (totalPhysicalLength <= MediaCrypto.headerSize) {
      req.response.statusCode = HttpStatus.internalServerError;
      await req.response.close();
      return;
    }

    final virtualContentLength = totalPhysicalLength - MediaCrypto.headerSize;
    final contentType = _format == 'mkv'
        ? ContentType('video', 'x-matroska')
        : ContentType('video', 'mp4');

    // Parse Range header if present
    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    int start = 0;
    int end = virtualContentLength - 1;

    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final parts = rangeHeader.substring(6).split('-');
      if (parts.isNotEmpty && parts[0].isNotEmpty) {
        start = int.tryParse(parts[0]) ?? 0;
      }
      if (parts.length > 1 && parts[1].isNotEmpty) {
        end = int.tryParse(parts[1]) ?? end;
      }
      if (end >= virtualContentLength) end = virtualContentLength - 1;

      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$virtualContentLength',
      );
    } else {
      req.response.statusCode = HttpStatus.ok;
    }

    final bytesToSend = (end - start) + 1;

    req.response.headers.contentType = contentType;
    req.response.headers.contentLength = bytesToSend;
    req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    req.response.headers.set('Access-Control-Allow-Origin', '*');

    final raf = await file.open(mode: FileMode.read);
    try {
      // Seek to the physical offset (64-byte header + start offset)
      await raf.setPosition(MediaCrypto.headerSize + start);

      const chunkSize = 64 * 1024;
      var remaining = bytesToSend;
      var currentVirtualOffset = start;

      while (remaining > 0) {
        final toRead = min(chunkSize, remaining);
        final chunk = await raf.read(toRead);
        if (chunk.isEmpty) break;

        final u8 = Uint8List.fromList(chunk);
        MediaCrypto.transformChunk(u8, currentVirtualOffset, contentHash, salt);

        req.response.add(u8);
        await req.response.flush();

        remaining -= chunk.length;
        currentVirtualOffset += chunk.length;
      }
    } catch (e) {
      debugPrint('LocalDecryptionServer stream aborted: $e');
    } finally {
      await raf.close();
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    await _server.close(force: true);
  }
}
