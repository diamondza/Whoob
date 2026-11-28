import javax.crypto.*;
import javax.crypto.spec.*;
import java.security.*;
import java.util.*;
import java.nio.charset.StandardCharsets;

// Verifies the Kotlin port's crypto contract against a REAL iOS-produced envelope, using the same javax.crypto the
// Kotlin compiles to. If both decrypts print {"hello":"from-ios","hr":72}, iOS↔Android interop is proven.
public class VerifyInterop {
  static byte[] cat(byte[] a, byte[] b){ byte[] r=new byte[a.length+b.length]; System.arraycopy(a,0,r,0,a.length); System.arraycopy(b,0,r,a.length,b.length); return r; }
  static byte[] hmac(byte[] key, byte[] data) throws Exception { Mac m=Mac.getInstance("HmacSHA256"); m.init(new SecretKeySpec(key,"HmacSHA256")); return m.doFinal(data); }
  static byte[] wrapKey(String secret, byte[] salt) throws Exception {
    byte[] prk = hmac(salt, secret.getBytes(StandardCharsets.UTF_8));                 // HKDF-Extract
    byte[] t1  = hmac(prk, cat("e2ee-wrap-v1".getBytes(StandardCharsets.UTF_8), new byte[]{0x01})); // HKDF-Expand
    return Arrays.copyOf(t1, 32);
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
    byte[] salt    = d.decode("3buizsWAa1saANwZOHl8fg==");
    byte[] blob    = d.decode("nzRbU/IESC6RXVXgZEhA/pFXlIFi+ivXtvN10SMwJezFsg/wW8NuoOfHpP7nIV8PfCCAXmWavyk=");
    byte[] devWrap = d.decode("rQguXYiyeyIhJthJp1mtRSjKbH6g27HuexfIyYs+gC3zi7G1/BZoF1oT4x5zQw/zmIDxUNgS6Q42ugNZ");
    byte[] recWrap = d.decode("UXLXM0jsykmn5/nsncuZ+AlFdrySjExZVxjYNqp4yhHUdeZud48M2XKPIdlgyftNJt9NvmINUzek2kF5");

    byte[] dk1 = open(wrapKey("sek-device", salt), devWrap, wrapAAD("device:dev1", salt));
    System.out.println("device-decrypt:   " + new String(open(dk1, blob, blobAAD(1, salt)), StandardCharsets.UTF_8));
    byte[] dk2 = open(wrapKey("alpha bravo charlie", salt), recWrap, wrapAAD("recovery", salt));
    System.out.println("recovery-decrypt: " + new String(open(dk2, blob, blobAAD(1, salt)), StandardCharsets.UTF_8));

    byte[] h = MessageDigest.getInstance("SHA-256").digest("apple:000123.abc".getBytes(StandardCharsets.UTF_8));
    StringBuilder sb=new StringBuilder(); for(byte b: h) sb.append(String.format("%02x", b));
    System.out.println("accountId:        " + sb);
  }
}
