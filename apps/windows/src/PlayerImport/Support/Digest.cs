// Traduzione di Packages/PlayerImport/Sources/PlayerImport/Support/SHA256.swift. In Swift c'è anche un SHA-256 scritto a
// mano per le piattaforme senza CryptoKit; .NET lo ha sempre, quindi qui basta quello di sistema.
using System.Security.Cryptography;

namespace PlayerImport;

internal static class ImportDigest
{
    /// <summary>SHA-256: serve solo alla prova PKCE.</summary>
    public static byte[] Sha256(byte[] data) => SHA256.HashData(data);
}
