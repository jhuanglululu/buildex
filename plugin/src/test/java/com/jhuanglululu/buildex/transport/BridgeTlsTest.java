package com.jhuanglululu.buildex.transport;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.attribute.PosixFileAttributeView;
import java.nio.file.attribute.PosixFilePermissions;
import java.security.GeneralSecurityException;
import java.security.cert.CertificateFactory;
import java.security.cert.X509Certificate;
import java.security.interfaces.ECPublicKey;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;

/**
 * The remote bridge's certificate files: generated when missing, read as the user left them
 * otherwise. The fixtures under {@code tls/} were made with OpenSSL; their fingerprints are
 * OpenSSL's ({@code openssl x509 -noout -fingerprint -sha256}).
 */
class BridgeTlsTest {
    @Test
    void missingFilesGetASelfSignedP256CertificateThatIsKeptAfterwards(@TempDir Path data) throws Exception {
        Path folder = data.resolve("tls");
        Instant before = Instant.now();
        BridgeTls.Material created = BridgeTls.loadOrCreate(folder);
        assertTrue(created.generated());
        assertTrue(created.fingerprint().matches("([0-9A-F]{2}:){31}[0-9A-F]{2}"), created.fingerprint());

        X509Certificate certificate = read(folder.resolve("cert.pem"));
        certificate.verify(certificate.getPublicKey()); // self-signed
        assertEquals(certificate.getSubjectX500Principal(), certificate.getIssuerX500Principal());
        assertEquals("SHA256withECDSA", certificate.getSigAlgName());
        assertEquals(256, ((ECPublicKey) certificate.getPublicKey()).getParams().getCurve().getField().getFieldSize());
        assertEquals(-1, certificate.getBasicConstraints(), "not a CA");
        assertTrue(certificate.getSubjectX500Principal().getName().startsWith("CN="));
        var names = certificate.getSubjectAlternativeNames();
        assertEquals(1, names.size());
        assertEquals(2, names.iterator().next().get(0), "one dNSName");
        Duration validity = Duration.between(certificate.getNotBefore().toInstant(), certificate.getNotAfter().toInstant());
        assertTrue(validity.toDays() >= 3650 && validity.toDays() <= 3651, validity.toString());
        assertFalse(certificate.getNotBefore().toInstant().isAfter(before));
        assertTrue(Files.readString(folder.resolve("key.pem")).startsWith("-----BEGIN PRIVATE KEY-----\n"));
        if (Files.getFileAttributeView(folder, PosixFileAttributeView.class) != null) {
            assertEquals("rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(folder.resolve("key.pem"))));
        }

        BridgeTls.Material again = BridgeTls.loadOrCreate(folder);
        assertFalse(again.generated());
        assertEquals(created.fingerprint(), again.fingerprint());
    }

    @Test
    void aMissingKeyMakesBothFilesAgain(@TempDir Path folder) throws Exception {
        String first = BridgeTls.loadOrCreate(folder).fingerprint();
        Files.delete(folder.resolve("key.pem"));
        BridgeTls.Material second = BridgeTls.loadOrCreate(folder);
        assertTrue(second.generated());
        assertFalse(first.equals(second.fingerprint()));
    }

    @Test
    void certificatesFromElsewhereAreReadAsTheyAre(@TempDir Path data) throws Exception {
        record Fixture(String cert, String key, String fingerprint) {}
        for (Fixture fixture : List.of(
                new Fixture("ec-cert.pem", "ec-key.pem",
                        "46:8B:23:C6:C7:5D:F8:43:33:42:4B:85:1A:53:81:C8:EC:B1:9F:CC:3C:55:18:C6:0A:53:61:30:89:80:BA:A1"),
                // A leaf followed by its issuer, like a CA's full chain: the leaf's fingerprint.
                new Fixture("rsa-chain.pem", "rsa-key.pem",
                        "50:45:1C:B9:48:1B:6F:B3:D7:63:CF:8B:A1:3C:F2:8D:6D:66:26:2F:B9:91:CE:BD:DE:3F:C8:B0:9F:E3:53:40"))) {
            Path folder = data.resolve(fixture.cert());
            install(folder, fixture.cert(), fixture.key());
            BridgeTls.Material material = BridgeTls.loadOrCreate(folder.resolve("tls"));
            assertFalse(material.generated(), fixture.cert());
            assertEquals(fixture.fingerprint(), material.fingerprint(), fixture.cert());
        }
    }

    @Test
    void unusableReplacementsAreRefusedByName(@TempDir Path data) throws Exception {
        Path mismatched = data.resolve("mismatched");
        BridgeTls.loadOrCreate(mismatched.resolve("tls")); // a key of its own
        try (InputStream in = fixture("ec-cert.pem")) {
            Files.copy(in, mismatched.resolve("tls/cert.pem"), java.nio.file.StandardCopyOption.REPLACE_EXISTING);
        }
        assertEquals("tls/key.pem is not the key of tls/cert.pem", refusal(mismatched));

        Path otherType = data.resolve("other-type");
        install(otherType, "ec-cert.pem", "rsa-key.pem");
        assertEquals("tls/key.pem is not an EC private key", refusal(otherType));

        Path sec1 = data.resolve("sec1");
        install(sec1, "ec-cert.pem", "ec-sec1-key.pem");
        assertEquals("tls/key.pem needs an unencrypted PKCS#8 key (BEGIN PRIVATE KEY)", refusal(sec1));

        Path garbled = data.resolve("garbled");
        install(garbled, "ec-cert.pem", "ec-key.pem");
        Files.writeString(garbled.resolve("tls/cert.pem"), "not a certificate\n");
        assertTrue(refusal(garbled).startsWith("tls/cert.pem "), refusal(garbled));
    }

    private static String refusal(Path data) {
        return assertThrows(GeneralSecurityException.class, () -> BridgeTls.loadOrCreate(data.resolve("tls"))).getMessage();
    }

    /** Copies two fixtures to {@code <data>/tls/cert.pem} and {@code key.pem}. */
    private static void install(Path data, String cert, String key) throws Exception {
        Path folder = data.resolve("tls");
        Files.createDirectories(folder);
        try (InputStream in = fixture(cert)) { Files.copy(in, folder.resolve("cert.pem")); }
        try (InputStream in = fixture(key)) { Files.copy(in, folder.resolve("key.pem")); }
    }

    private static InputStream fixture(String name) {
        return BridgeTlsTest.class.getClassLoader().getResourceAsStream("tls/" + name);
    }

    private static X509Certificate read(Path file) throws Exception {
        try (InputStream in = Files.newInputStream(file)) {
            return (X509Certificate) CertificateFactory.getInstance("X.509").generateCertificate(in);
        }
    }
}
