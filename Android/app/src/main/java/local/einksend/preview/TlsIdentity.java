package local.einksend.preview;
import android.security.keystore.*;
import javax.net.ssl.*;
import java.security.*;
import java.util.*;
import java.net.Socket;
import java.security.cert.X509Certificate;
import javax.security.auth.x500.X500Principal;

final class TlsIdentity {
    static volatile String fingerprint="";
    static synchronized SSLContext load() throws Exception {

        KeyStore ks=KeyStore.getInstance("AndroidKeyStore");
        ks.load(null);
        // Conscrypt signs the precomputed TLS handshake digest with NONEwithECDSA.
        String alias=ks.containsAlias("einksend-v3") && canSign(ks,"einksend-v3")
            ? "einksend-v3" : "einksend-v3-tls";
        if(!ks.containsAlias(alias)){
            KeyPairGenerator gen=KeyPairGenerator.getInstance("EC","AndroidKeyStore");
            gen.initialize(new KeyGenParameterSpec.Builder(alias,KeyProperties.PURPOSE_SIGN|KeyProperties.PURPOSE_VERIFY)
                .setAlgorithmParameterSpec(new java.security.spec.ECGenParameterSpec("secp256r1"))
                .setDigests(KeyProperties.DIGEST_NONE,KeyProperties.DIGEST_SHA256,KeyProperties.DIGEST_SHA384,KeyProperties.DIGEST_SHA512)
                .setCertificateSubject(new X500Principal("CN=EinkSend"))
                .setCertificateNotAfter(new Date(System.currentTimeMillis()+20L*365*86400000)).build());
            gen.generateKeyPair();
        }
        if(!canSign(ks,alias))throw new InvalidKeyException("TLS signing unavailable");
        byte[] hash=MessageDigest.getInstance("SHA-256").digest(ks.getCertificate(alias).getEncoded());
        StringBuilder b=new StringBuilder();
        for(int i=0;i<hash.length;i++) b.append(String.format(Locale.ROOT,"%02X",hash[i]&255));
        fingerprint=b.toString();
        PrivateKey key=(PrivateKey)ks.getKey(alias,null);
        X509Certificate cert=(X509Certificate)ks.getCertificate(alias);
        cert.checkValidity();
        return context(alias,key,new X509Certificate[]{cert});
    }
    static SSLContext context(String alias,PrivateKey key,X509Certificate[] chain)throws Exception{
        X509ExtendedKeyManager km=new X509ExtendedKeyManager(){
            public String[] getClientAliases(String type,Principal[] issuers){return null;}
            public String chooseClientAlias(String[] types,Principal[] issuers,Socket s){return null;}
            public String[] getServerAliases(String type,Principal[] issuers){
                return "EC".equals(type)?new String[]{alias}:null;
            }
            public String chooseServerAlias(String type,Principal[] issuers,Socket s){
                return "EC".equals(type)?alias:null;
            }
            public String chooseEngineServerAlias(String type,Principal[] issuers,SSLEngine engine){
                return chooseServerAlias(type,issuers,null);
            }
            public X509Certificate[] getCertificateChain(String id){
                return alias.equals(id)?chain:null;
            }
            public PrivateKey getPrivateKey(String id){return alias.equals(id)?key:null;}
        };
        SSLContext ctx=SSLContext.getInstance("TLS");
        ctx.init(new KeyManager[]{km},null,new SecureRandom());
        return ctx;
    }
    private static boolean canSign(KeyStore ks,String alias){
        try {
            byte[] challenge=new byte[32];new SecureRandom().nextBytes(challenge);
            Signature signer=Signature.getInstance("NONEwithECDSA");
            signer.initSign((PrivateKey)ks.getKey(alias,null));
            signer.update(challenge);
            byte[] sig=signer.sign();
            Signature verify=Signature.getInstance("NONEwithECDSA");
            verify.initVerify(ks.getCertificate(alias).getPublicKey());
            verify.update(challenge);
            return verify.verify(sig);
        } catch(GeneralSecurityException|RuntimeException e){return false;}
    }
}
