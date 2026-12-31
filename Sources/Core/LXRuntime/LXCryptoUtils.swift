import CommonCrypto
import Compression
import CryptoKit
import Foundation
import Security

enum LXCryptoUtils {
  static func md5Hex(_ input: String) -> String {
    let digest = Insecure.MD5.hash(data: Data(input.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  static func randomBytes(_ count: Int) -> Data {
    let safeCount = max(0, min(count, 4096))
    var bytes = [UInt8](repeating: 0, count: safeCount)
    if safeCount > 0 {
      _ = SecRandomCopyBytes(kSecRandomDefault, safeCount, &bytes)
    }
    return Data(bytes)
  }

  static func decodeString(_ input: String, encoding: String) -> Data {
    switch encoding.lowercased() {
    case "base64":
      return Data(base64Encoded: input) ?? Data()
    case "hex":
      return dataFromHex(input)
    case "latin1", "binary":
      return input.data(using: .isoLatin1) ?? Data(input.utf8)
    default:
      return Data(input.utf8)
    }
  }

  static func encodeData(_ data: Data, encoding: String) -> String {
    switch encoding.lowercased() {
    case "base64":
      return data.base64EncodedString()
    case "hex":
      return data.map { String(format: "%02x", $0) }.joined()
    case "latin1", "binary":
      return String(data: data, encoding: .isoLatin1) ?? ""
    default:
      return String(data: data, encoding: .utf8) ?? ""
    }
  }

  static func aesEncrypt(data: Data, mode: String, key: Data, iv: Data) -> Data? {
    let normalized = mode.lowercased()
    let isECB = normalized.contains("ecb")
    let options: CCOptions = isECB
      ? CCOptions(kCCOptionPKCS7Padding | kCCOptionECBMode)
      : CCOptions(kCCOptionPKCS7Padding)

    let validKeyLengths = [kCCKeySizeAES128, kCCKeySizeAES192, kCCKeySizeAES256]
    let targetKeyLen: Int
    if validKeyLengths.contains(key.count) {
      targetKeyLen = key.count
    } else if key.count < kCCKeySizeAES128 {
      targetKeyLen = kCCKeySizeAES128
    } else if key.count < kCCKeySizeAES192 {
      targetKeyLen = kCCKeySizeAES192
    } else {
      targetKeyLen = kCCKeySizeAES256
    }

    var paddedKey = Data(count: targetKeyLen)
    let copyKeyLen = min(key.count, targetKeyLen)
    paddedKey.replaceSubrange(0..<copyKeyLen, with: key.prefix(copyKeyLen))

    var paddedIV = Data(count: kCCBlockSizeAES128)
    let copyIVLen = min(iv.count, kCCBlockSizeAES128)
    if copyIVLen > 0 {
      paddedIV.replaceSubrange(0..<copyIVLen, with: iv.prefix(copyIVLen))
    }

    let outCapacity = data.count + kCCBlockSizeAES128
    var outBytes = [UInt8](repeating: 0, count: outCapacity)
    var outLength: size_t = 0

    let status = paddedKey.withUnsafeBytes { keyPtr in
      paddedIV.withUnsafeBytes { ivPtr in
        data.withUnsafeBytes { dataPtr in
          CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            options,
            keyPtr.baseAddress,
            targetKeyLen,
            isECB ? nil : ivPtr.baseAddress,
            dataPtr.baseAddress,
            data.count,
            &outBytes,
            outCapacity,
            &outLength
          )
        }
      }
    }

    guard status == kCCSuccess else { return nil }
    return Data(bytes: outBytes, count: outLength)
  }

  static func zlibInflate(_ data: Data) -> Data? {
    guard !data.isEmpty else { return Data() }
    // Strip standard 2-byte zlib header if present when using raw ZLIB algorithm
    let payload: Data
    if data.count > 2 && (data[0] & 0x0F) == 0x08 {
      payload = data.subdata(in: 2..<data.count)
    } else {
      payload = data
    }
    let destinationSize = max(payload.count * 8, 65_536)
    var destination = [UInt8](repeating: 0, count: destinationSize)
    let decodedSize = payload.withUnsafeBytes { srcPtr -> Int in
      guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
      return compression_decode_buffer(
        &destination,
        destinationSize,
        base,
        payload.count,
        nil,
        COMPRESSION_ZLIB
      )
    }
    guard decodedSize > 0 else { return nil }
    return Data(bytes: destination, count: decodedSize)
  }

  static func zlibDeflate(_ data: Data) -> Data? {
    guard !data.isEmpty else { return Data() }
    let destinationSize = max(data.count + 1024, 4096)
    var destination = [UInt8](repeating: 0, count: destinationSize)
    let encodedSize = data.withUnsafeBytes { srcPtr -> Int in
      guard let base = srcPtr.bindMemory(to: UInt8.self).baseAddress else { return 0 }
      return compression_encode_buffer(
        &destination,
        destinationSize,
        base,
        data.count,
        nil,
        COMPRESSION_ZLIB
      )
    }
    guard encodedSize > 0 else { return nil }
    return Data(bytes: destination, count: encodedSize)
  }

  private static func dataFromHex(_ hex: String) -> Data {
    let cleaned = hex.replacingOccurrences(of: " ", with: "")
    var data = Data()
    data.reserveCapacity(cleaned.count / 2)
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
      let next = cleaned.index(index, offsetBy: 2, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
      if let byte = UInt8(cleaned[index..<next], radix: 16) {
        data.append(byte)
      }
      index = next
    }
    return data
  }
}
