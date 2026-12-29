package local.einksend.preview;
import java.util.*;
import java.security.*;
import java.nio.charset.StandardCharsets;

final class Pairing {
    interface Store { default void ended(){} String label(String hash); boolean manager(String hash); boolean save(String hash,String name); boolean contains(String hash); }
    private final Store store;
    private final SecureRandom random=new SecureRandom();
    private String code="";
    private int attempts;
    private long deadline;
    Pairing(Store store){ this.store=store; }
    synchronized void open(){
        code=String.format(Locale.ROOT,"%06d",random.nextInt(1000000));
        deadline=System.nanoTime()+120000000000L;
        attempts=5;
    }
    synchronized void close(){ code=""; attempts=0; }
    synchronized String current(){
        if(System.nanoTime()-deadline>=0)close();
        return code;
    }
    static String hash(String value) throws Exception {
        byte[] bytes=MessageDigest.getInstance("SHA-256").digest(value.getBytes(StandardCharsets.UTF_8));
        return Base64.getEncoder().encodeToString(bytes);
    }
    synchronized String claim(String input,String name) throws Exception {
        return claim(input,name,"");
    }
    synchronized String claim(String input,String name,String existing) throws Exception {
        if(current().isEmpty())return null;
        if(!MessageDigest.isEqual(code.getBytes(StandardCharsets.UTF_8),input.getBytes(StandardCharsets.UTF_8))){
            if(--attempts==0){close();store.ended();}
            return null;
        }
        close();store.ended();
        if(isApple(name)&&allowed(existing))return existing;
        byte[] bytes=new byte[32];random.nextBytes(bytes);
        String token=Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
        if(!name.matches("[a-zA-Z0-9-]{1,32}"))name="Mac";
        if(isApple(name))name=display(name);
        return store.save(hash(token),name)?token:null;
    }
    static boolean isApple(String type){return "iPhone".equals(type)||"iPad".equals(type);}
    private String display(String type){return type+" · "+String.format(Locale.ROOT,"%04d",random.nextInt(10000));}
    String label(String token)throws Exception{return store.label(hash(token));}
    boolean manager(String token)throws Exception{return allowed(token)&&store.manager(hash(token));}
    boolean allowed(String token) throws Exception { return token.length()==43 && store.contains(hash(token)); }
}
