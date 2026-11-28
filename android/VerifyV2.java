import com.goterl.lazysodium.SodiumJava;
import com.goterl.lazysodium.interfaces.PwHash;
import javax.crypto.*;
import javax.crypto.spec.*;
import java.util.*;
import java.nio.charset.StandardCharsets;

// Proves the Kotlin Argon2id (v2) port interops with iOS: derives the v2 wrap key with libsodium (lazysodium) using
// the SAME params iOS swift-sodium used (Interactive ops=2/mem=64MiB, Argon2id13, 16-byte salt), then GCM-unwraps +
// decrypts a REAL iOS v2 envelope. The KDF is the only thing new vs the already-proven v1 path (VerifyInterop.java).
//
// Run (download the JARs from Maven Central first):
//   lazysodium-java-5.1.4, jna-5.13.0, jna-platform-5.13.0, resource-loader-2.0.2, slf4j-api-1.7.36
//   java -cp "lazysodium-java-5.1.4.jar;jna-5.13.0.jar;jna-platform-5.13.0.jar;resource-loader-2.0.2.jar;slf4j-api-1.7.36.jar;." VerifyV2.java
//   -> v2 device-decrypt:   {"hello":"from-ios-v2","hr":80}
//   -> v2 recovery-decrypt: {"hello":"from-ios-v2","hr":80}
public class VerifyV2 {
  static SodiumJava sodium = new SodiumJava();
  static byte[] cat(byte[] a, byte[] b){ byte[] r=new byte[a.length+b.length]; System.arraycopy(a,0,r,0,a.length); System.arraycopy(b,0,r,a.length,b.length); return r; }
  static byte[] argon2id(String secret, byte[] salt) {
    byte[] key = new byte[32]; byte[] pw = secret.getBytes(StandardCharsets.UTF_8);
    int rc = sodium.crypto_pwhash(key, key.length, pw, pw.length, salt,
        PwHash.OPSLIMIT_INTERACTIVE, PwHash.MEMLIMIT_INTERACTIVE, PwHash.Alg.PWHASH_ALG_ARGON2ID13.getValue());
    if (rc != 0) throw new RuntimeException("pwhash rc=" + rc);
    return key;
  }
  static byte[] open(byte[] key, byte[] combined, byte[] aad) throws Exception {
    byte[] iv = Arrays.copyOfRange(combined,0,12), ct = Arrays.copyOfRange(combined,12,combined.length);
    Cipher c = Cipher.getInstance("AES/GCM/NoPadding");
    c.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key,"AES"), new GCMParameterSpec(128,iv));
    c.updateAAD(aad); return c.doFinal(ct);
  }
  static byte[] blobAAD(int v, byte[] salt){ return cat(("e2ee-blob:v"+v+":").getBytes(StandardCharsets.UTF_8), salt); }
  static byte[] wrapAAD(String label, byte[] salt){ return cat(("e2ee-wrap:"+label+":").getBytes(StandardCharsets.UTF_8), salt); }

  public static void main(String[] a) throws Exception {
    Base64.Decoder d = Base64.getDecoder();
    byte[] salt    = d.decode("dqDNjmyT1V7nk+NFt3ZtUA==");
    byte[] blob    = d.decode("mZ5w2zX4RuSQsyjFRNL5YOd8Ml/MhHsC5obE5tKUk0UR3XsuWtTECSeWudAmCmNIYIiibsSLudnmMPs=");
    byte[] devWrap = d.decode("kfWexXPlBEysZPf74pF/1XJX3gfG/n4lOYHhnNw8HPek5f7je0mdgkjLVzl+2bEjQfW81k+en8Pqwf7O");
    byte[] recWrap = d.decode("ATqk82JD0BkLJSEC2GjYQdVc1oAPxdOi4u39dzVT5DjZ5TxR7czQJ/FgChby4YkoWH9NQZEnp+KUNipV");

    byte[] dk1 = open(argon2id("sek-device", salt), devWrap, wrapAAD("device:dev1", salt));
    System.out.println("v2 device-decrypt:   " + new String(open(dk1, blob, blobAAD(2, salt)), StandardCharsets.UTF_8));
    byte[] dk2 = open(argon2id("alpha bravo charlie", salt), recWrap, wrapAAD("recovery", salt));
    System.out.println("v2 recovery-decrypt: " + new String(open(dk2, blob, blobAAD(2, salt)), StandardCharsets.UTF_8));
  }
}
