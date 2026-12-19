using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using Org.BouncyCastle.Crypto;
using Org.BouncyCastle.Crypto.Generators;
using Org.BouncyCastle.Crypto.Modes;
using Org.BouncyCastle.Crypto.Parameters;

namespace HistoryLib.Windows.Core;

internal static class HlzEncryption
{
    private static readonly byte[] Magic = [(byte)'H', (byte)'L', (byte)'Z', (byte)'E', (byte)'N', (byte)'C', 0, 1];
    private const int HeaderSize = 66;
    private const int ChunkSize = 1_048_576;
    private const int TagBytes = 16;
    private const long MemoryKB = 64L * 1024;

    public static byte[] Encrypt(byte[] zip, string password)
    {
        using var input = new MemoryStream(zip, writable: false);
        using var output = new MemoryStream(HeaderSize + zip.Length + 64);
        EncryptStream(input, output, password);
        return output.ToArray();
    }

    public static byte[] Decrypt(byte[] input, string password)
    {
        using var inputStream = new MemoryStream(input, writable: false);
        using var output = new MemoryStream(Math.Max(0, input.Length - HeaderSize));
        DecryptStream(inputStream, output, password);
        return output.ToArray();
    }

    public static void EncryptStream(Stream input, Stream output, string password, CancellationToken cancellationToken = default)
    {
        var salt = RandomNumberGenerator.GetBytes(16);
        var nonce = RandomNumberGenerator.GetBytes(24);
        var header = BuildHeader(salt, nonce);
        var key = Derive(password, salt);
        output.Write(header);

        var cipher = new Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305();
        var plainBuf = new byte[ChunkSize];
        var nextByteBuf = new byte[1];
        var frameBuf = new byte[1 + ChunkSize + TagBytes];
        var lengthPrefix = new byte[4];

        var hasLookahead = false;
        var wroteAnyFrame = false;

        while (true)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var filled = 0;
            if (hasLookahead)
            {
                plainBuf[0] = nextByteBuf[0];
                filled = 1;
                hasLookahead = false;
            }

            while (filled < ChunkSize)
            {
                var read = input.Read(plainBuf, filled, ChunkSize - filled);
                if (read == 0) break;
                filled += read;
            }

            var isFinal = true;
            if (filled == ChunkSize)
            {
                var peek = input.Read(nextByteBuf, 0, 1);
                if (peek == 1)
                {
                    hasLookahead = true;
                    isFinal = false;
                }
            }

            if (filled == 0 && wroteAnyFrame) break;

            var subKey = HChaCha(key, nonce);
            var shortNonce = ShortNonce(nonce);
            cipher.Init(true, new AeadParameters(new KeyParameter(subKey), 128, shortNonce, header));
            frameBuf[0] = isFinal ? (byte)3 : (byte)0;
            var written = cipher.ProcessBytes(plainBuf, 0, filled, frameBuf, 1);
            written += cipher.DoFinal(frameBuf, 1 + written);
            var frameLen = 1 + written;

            BinaryPrimitives.WriteInt32BigEndian(lengthPrefix, frameLen);
            output.Write(lengthPrefix);
            output.Write(frameBuf, 0, frameLen);
            wroteAnyFrame = true;

            if (isFinal) break;
            Increment(nonce);
        }
    }

    public static void DecryptStream(Stream input, Stream output, string password, CancellationToken cancellationToken = default)
    {
        var header = new byte[HeaderSize];
        if (!TryReadExactly(input, header, HeaderSize) || !header.AsSpan(0, 8).SequenceEqual(Magic))
        {
            throw new InvalidDataException("Invalid HLZENC header.");
        }
        ValidateHeader(header);

        var key = Derive(password, header.AsSpan(26, 16).ToArray());
        var nonce = header.AsSpan(42, 24).ToArray();
        var cipher = new Org.BouncyCastle.Crypto.Modes.ChaCha20Poly1305();
        var lengthPrefix = new byte[4];
        var frameBuf = new byte[1 + ChunkSize + TagBytes];
        var plainBuf = new byte[ChunkSize];
        var finalSeen = false;

        while (true)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var prefixRead = ReadUpTo(input, lengthPrefix, 4);
            if (prefixRead == 0) break;
            if (prefixRead < 4) throw new InvalidDataException("Truncated HLZENC frame.");

            var length = BinaryPrimitives.ReadInt32BigEndian(lengthPrefix);
            if (length < 1 + TagBytes || length > 1 + ChunkSize + TagBytes)
            {
                throw new InvalidDataException("Invalid HLZENC frame.");
            }
            if (!TryReadExactly(input, frameBuf, length))
            {
                throw new InvalidDataException("Truncated HLZENC frame.");
            }

            var tag = frameBuf[0];
            if (tag != 0 && tag != 3)
            {
                throw new InvalidDataException("Unsupported HLZENC frame tag.");
            }

            var subKey = HChaCha(key, nonce);
            var shortNonce = ShortNonce(nonce);
            cipher.Init(false, new AeadParameters(new KeyParameter(subKey), 128, shortNonce, header));
            try
            {
                var written = cipher.ProcessBytes(frameBuf, 1, length - 1, plainBuf, 0);
                written += cipher.DoFinal(plainBuf, written);
                if (written > 0) output.Write(plainBuf, 0, written);
            }
            catch (CryptoException ex)
            {
                throw new InvalidDataException("HLZENC authentication failed.", ex);
            }

            if (tag == 3)
            {
                finalSeen = true;
                var extra = input.Read(lengthPrefix, 0, 1);
                if (extra != 0) throw new InvalidDataException("Trailing HLZENC bytes.");
                break;
            }
            Increment(nonce);
        }

        if (!finalSeen) throw new InvalidDataException("Missing HLZENC final frame.");
    }

    private static int ReadUpTo(Stream stream, byte[] buffer, int count)
    {
        var total = 0;
        while (total < count)
        {
            var read = stream.Read(buffer, total, count - total);
            if (read == 0) break;
            total += read;
        }
        return total;
    }

    private static bool TryReadExactly(Stream stream, byte[] buffer, int count) =>
        ReadUpTo(stream, buffer, count) == count;

    private static byte[] Derive(string password, byte[] salt)
    {
        var p = new Argon2Parameters.Builder(Argon2Parameters.Argon2id)
            .WithSalt(salt)
            .WithIterations(2)
            .WithMemoryAsKB((int)MemoryKB)
            .WithParallelism(1)
            .Build();
        var g = new Argon2BytesGenerator();
        g.Init(p);
        var key = new byte[32];
        g.GenerateBytes(Encoding.UTF8.GetBytes(password.Normalize(NormalizationForm.FormC)), key);
        return key;
    }

    private static byte[] ShortNonce(byte[] nonce)
    {
        var n = new byte[12];
        Array.Copy(nonce, 16, n, 4, 8);
        return n;
    }

    private static byte[] HChaCha(byte[] key, byte[] nonce)
    {
        var s = new uint[16];
        s[0] = 0x61707865;
        s[1] = 0x3320646e;
        s[2] = 0x79622d32;
        s[3] = 0x6b206574;
        for (var i = 0; i < 8; i++) s[4 + i] = BinaryPrimitives.ReadUInt32LittleEndian(key.AsSpan(i * 4, 4));
        for (var i = 0; i < 4; i++) s[12 + i] = BinaryPrimitives.ReadUInt32LittleEndian(nonce.AsSpan(i * 4, 4));
        static uint R(uint v, int c) => (v << c) | (v >> (32 - c));
        static void Q(uint[] x, int a, int b, int c, int d)
        {
            x[a] += x[b]; x[d] = R(x[d] ^ x[a], 16);
            x[c] += x[d]; x[b] = R(x[b] ^ x[c], 12);
            x[a] += x[b]; x[d] = R(x[d] ^ x[a], 8);
            x[c] += x[d]; x[b] = R(x[b] ^ x[c], 7);
        }
        for (var i = 0; i < 10; i++)
        {
            Q(s, 0, 4, 8, 12); Q(s, 1, 5, 9, 13); Q(s, 2, 6, 10, 14); Q(s, 3, 7, 11, 15);
            Q(s, 0, 5, 10, 15); Q(s, 1, 6, 11, 12); Q(s, 2, 7, 8, 13); Q(s, 3, 4, 9, 14);
        }
        var output = new byte[32];
        for (var i = 0; i < 4; i++) BinaryPrimitives.WriteUInt32LittleEndian(output.AsSpan(i * 4, 4), s[i]);
        for (var i = 0; i < 4; i++) BinaryPrimitives.WriteUInt32LittleEndian(output.AsSpan((i + 4) * 4, 4), s[12 + i]);
        return output;
    }

    private static byte[] BuildHeader(byte[] salt, byte[] nonce)
    {
        var h = new byte[HeaderSize];
        Magic.CopyTo(h, 0);
        h[8] = 2;
        h[9] = 3;
        BinaryPrimitives.WriteInt32BigEndian(h.AsSpan(10, 4), 2);
        BinaryPrimitives.WriteInt64BigEndian(h.AsSpan(14, 8), MemoryKB * 1024L);
        BinaryPrimitives.WriteInt32BigEndian(h.AsSpan(22, 4), ChunkSize);
        salt.CopyTo(h, 26);
        nonce.CopyTo(h, 42);
        return h;
    }

    private static void ValidateHeader(byte[] h)
    {
        if (h[8] != 2
            || h[9] != 3
            || BinaryPrimitives.ReadInt32BigEndian(h.AsSpan(10, 4)) != 2
            || BinaryPrimitives.ReadInt64BigEndian(h.AsSpan(14, 8)) != MemoryKB * 1024L
            || BinaryPrimitives.ReadInt32BigEndian(h.AsSpan(22, 4)) != ChunkSize)
        {
            throw new InvalidDataException("Unsupported HLZENC parameters.");
        }
    }

    private static void Increment(byte[] n)
    {
        for (var i = n.Length - 1; i >= 0; i--)
        {
            if (++n[i] != 0) break;
        }
    }
}
