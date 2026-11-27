// Traduzione di Packages/PlayerCloud/Sources/PlayerCloud/Support/SHA256.swift. In Swift l'impronta è scritta a mano
// perché su Linux e Windows non c'è CryptoKit; .NET ha SHA-256 su tutti i sistemi, quindi qui si usa quella.
using System.Security.Cryptography;

namespace PlayerCloud;

/// <summary>SHA-256 (FIPS 180-4): serve solo per la challenge dell'accesso dal browser.</summary>
public static class Sha256
{
    /// <summary>I 32 byte dell'impronta.</summary>
    public static byte[] Digest(ReadOnlySpan<byte> data) => SHA256.HashData(data);

    public static string Hex(ReadOnlySpan<byte> data) => Convert.ToHexStringLower(Digest(data));
}

/// <summary>Base64 con l'alfabeto per gli indirizzi (RFC 4648, capitolo 5) e senza riempimento, come lo vuole il server.</summary>
public static class Base64Url
{
    public static string Encode(ReadOnlySpan<byte> bytes) =>
        Convert.ToBase64String(bytes).Replace('+', '-').Replace('/', '_').TrimEnd('=');
}
