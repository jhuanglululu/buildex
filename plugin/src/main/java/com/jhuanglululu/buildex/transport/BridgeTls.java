package com.jhuanglululu.buildex.transport;

import java.io.IOException;
import java.io.InputStream;
import java.net.InetAddress;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.PosixFileAttributeView;
import java.nio.file.attribute.PosixFilePermission;
import java.security.GeneralSecurityException;
import java.security.KeyFactory;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.KeyStore;
import java.security.MessageDigest;
import java.security.PrivateKey;
import java.security.PublicKey;
import java.security.Signature;
import java.security.cert.CertificateException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.security.spec.ECGenParameterSpec;
import java.security.spec.InvalidKeySpecException;
import java.security.spec.PKCS8EncodedKeySpec;
import java.time.Duration;
import java.time.Instant;
import java.util.Base64;
import java.util.EnumSet;
import java.util.HexFormat;
import java.util.List;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import javax.net.ssl.KeyManagerFactory;
import javax.net.ssl.SSLContext;

/**
 * The remote bridge's certificate: {@code cert.pem} (the certificate chain, PEM) and
 * {@code key.pem} (its PKCS#8 private key, PEM) in one folder, read at start. When either file is
 * missing, a self-signed ECDSA P-256 certificate is written first.
 */
public final class BridgeTls {
    static final Duration VALIDITY = Duration.ofDays(3650);
    private static final Pattern PEM = Pattern.compile("-----BEGIN ([A-Z0-9 ]+)-----([^-]*)-----END \\1-----");
    private static final char[] STORE_PASSWORD = "buildex".toCharArray();

    private BridgeTls() {}

    /**
     * The server context for the files in {@code folder}, the SHA-256 fingerprint of the first
     * certificate as colon-separated upper-case hex, and whether the files were just generated.
     */
    public record Material(SSLContext context, String fingerprint, boolean generated) {}

    public static Material loadOrCreate(Path folder) throws IOException, GeneralSecurityException {
        Path cert = folder.resolve("cert.pem");
        Path key = folder.resolve("key.pem");
        boolean generate = !Files.exists(cert) || !Files.exists(key);
        if (generate) create(folder, hostName(), Instant.now());
        return load(cert, key, generate);
    }

    /** Writes a new key pair and a self-signed certificate for {@code host}, replacing both files. */
    static void create(Path folder, String host, Instant now) throws IOException, GeneralSecurityException {
        KeyPairGenerator generator = KeyPairGenerator.getInstance("EC");
        generator.initialize(new ECGenParameterSpec("secp256r1"));
        KeyPair keys = generator.generateKeyPair();
        // An hour back, so a client whose clock runs a little behind still accepts it.
        byte[] certificate = SelfSignedCertificate.create(keys, host, now.minus(Duration.ofHours(1)), now.plus(VALIDITY));
        Files.createDirectories(folder);
        // The key first: a start interrupted between the two leaves cert.pem missing, so both are made again.
        replace(folder.resolve("key.pem"), pem("PRIVATE KEY", keys.getPrivate().getEncoded()));
        replace(folder.resolve("cert.pem"), pem("CERTIFICATE", certificate));
    }

    static Material load(Path certFile, Path keyFile, boolean generated) throws IOException, GeneralSecurityException {
        List<X509Certificate> chain;
        try (InputStream in = Files.newInputStream(certFile)) {
            chain = CertificateFactory.getInstance("X.509").generateCertificates(in).stream()
                    .map(X509Certificate.class::cast).toList();
        } catch (CertificateException unreadable) {
            throw new GeneralSecurityException(name(certFile) + " is not a PEM certificate", unreadable);
        }
        if (chain.isEmpty()) throw new GeneralSecurityException(name(certFile) + " has no certificate");
        PublicKey publicKey = chain.getFirst().getPublicKey();
        PrivateKey key = privateKey(Files.readString(keyFile, StandardCharsets.ISO_8859_1), publicKey.getAlgorithm(), keyFile);
        if (!belongsTo(key, publicKey)) {
            throw new GeneralSecurityException(name(keyFile) + " is not the key of " + name(certFile));
        }
        KeyStore store = KeyStore.getInstance("PKCS12");
        store.load(null, null);
        store.setKeyEntry("bridge", key, STORE_PASSWORD, chain.toArray(new X509Certificate[0]));
        KeyManagerFactory managers = KeyManagerFactory.getInstance(KeyManagerFactory.getDefaultAlgorithm());
        managers.init(store, STORE_PASSWORD);
        SSLContext context = SSLContext.getInstance("TLS");
        context.init(managers.getKeyManagers(), null, null);
        return new Material(context, fingerprint(chain.getFirst()), generated);
    }

    /** SHA-256 of the certificate's DER, as colon-separated upper-case hex. */
    static String fingerprint(X509Certificate certificate) throws GeneralSecurityException {
        byte[] digest = MessageDigest.getInstance("SHA-256").digest(certificate.getEncoded());
        return HexFormat.ofDelimiter(":").withUpperCase().formatHex(digest);
    }

    private static PrivateKey privateKey(String text, String algorithm, Path file) throws GeneralSecurityException {
        Matcher block = PEM.matcher(text);
        while (block.find()) {
            if (!block.group(1).equals("PRIVATE KEY")) continue;
            byte[] der;
            try {
                der = Base64.getMimeDecoder().decode(block.group(2).strip());
            } catch (IllegalArgumentException notBase64) {
                throw new GeneralSecurityException(name(file) + " is not valid PEM", notBase64);
            }
            try {
                return KeyFactory.getInstance(algorithm).generatePrivate(new PKCS8EncodedKeySpec(der));
            } catch (InvalidKeySpecException otherType) {
                throw new GeneralSecurityException(name(file) + " is not an " + algorithm + " private key", otherType);
            }
        }
        throw new GeneralSecurityException(name(file) + " needs an unencrypted PKCS#8 key (BEGIN PRIVATE KEY)");
    }

    /** Signs a probe with the key and checks it with the certificate's key; other key types pass unchecked. */
    private static boolean belongsTo(PrivateKey key, PublicKey publicKey) throws GeneralSecurityException {
        String algorithm = switch (key.getAlgorithm()) {
            case "EC" -> "SHA256withECDSA";
            case "RSA" -> "SHA256withRSA";
            default -> null;
        };
        if (algorithm == null) return true;
        byte[] probe = "buildex".getBytes(StandardCharsets.US_ASCII);
        Signature signer = Signature.getInstance(algorithm);
        signer.initSign(key);
        signer.update(probe);
        byte[] signature = signer.sign();
        Signature verifier = Signature.getInstance(algorithm);
        verifier.initVerify(publicKey);
        verifier.update(probe);
        return verifier.verify(signature);
    }

    /** Writes through an owner-only temporary file moved over the target, so the text is never readable by others. */
    private static void replace(Path target, String text) throws IOException {
        Path temporary = Files.createTempFile(target.getParent(), target.getFileName().toString(), ".tmp");
        try {
            ownerOnly(temporary);
            Files.writeString(temporary, text, StandardCharsets.US_ASCII);
            Files.move(temporary, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } finally {
            Files.deleteIfExists(temporary);
        }
    }

    /** Read and write for the owner only, where the file system has POSIX permissions. */
    static void ownerOnly(Path file) throws IOException {
        PosixFileAttributeView view = Files.getFileAttributeView(file, PosixFileAttributeView.class);
        if (view != null) view.setPermissions(EnumSet.of(PosixFilePermission.OWNER_READ, PosixFilePermission.OWNER_WRITE));
    }

    private static String pem(String type, byte[] der) {
        String body = Base64.getMimeEncoder(64, new byte[] {'\n'}).encodeToString(der);
        return "-----BEGIN " + type + "-----\n" + body + "\n-----END " + type + "-----\n";
    }

    /** {@code tls/cert.pem}: the folder and file, as the console shows them. */
    private static String name(Path file) {
        Path folder = file.getParent() == null ? null : file.getParent().getFileName();
        return folder == null ? file.getFileName().toString() : folder + "/" + file.getFileName();
    }

    /** The server's host name for the certificate's subject, or {@code buildex} when it has no usable one. */
    private static String hostName() {
        try {
            String name = InetAddress.getLocalHost().getHostName();
            if (name.matches("[A-Za-z0-9.-]{1,253}")) return name;
        } catch (IOException unknown) {
            // Fall through to the fixed name; clients pin the fingerprint, not the name.
        }
        return "buildex";
    }
}
