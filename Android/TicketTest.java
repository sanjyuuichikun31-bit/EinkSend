package local.einksend.preview;
import java.util.*;
class TicketTest {
 public static void main(String[] args)throws Exception{
    Map<String,String> labels=new HashMap<>();
    Pairing auth=new Pairing(new Pairing.Store(){
        public boolean manager(String h){return labels.getOrDefault(h,"").startsWith("+");}
        public String label(String h){return labels.get(h);}
        public boolean contains(String h){return labels.containsKey(h);}
        public boolean save(String h,String n){labels.put(h,n);return true;}
    });
    auth.open();String c=auth.current();
    String first=auth.claim(c,"iPhone","");
    assert auth.allowed(first)&&!auth.manager(first)&&auth.label(first).startsWith("iPhone");
    assert auth.claim(c,"iPhone","")==null;
    labels.put(Pairing.hash(first),"+iPhone");
    auth.open();assert first.equals(auth.claim(auth.current(),"iPhone",first))&&labels.size()==1&&auth.manager(first);
    auth.open();String second=auth.claim(auth.current(),"iPad","");assert auth.label(second).startsWith("iPad")&&!auth.manager(second);
    auth.open();String third=auth.claim(auth.current(),"Mac-ABCDEF");assert auth.label(third).equals("Mac-ABCDEF");
    auth.open();c=auth.current();for(int i=0;i<5;i++)assert auth.claim("x","iPad")==null;
    assert auth.claim(c,"iPad")==null;
    auth.open();c=auth.current();auth.close();assert auth.claim(c,"iPhone")==null;
    System.out.println("PASS reuse, privileges, labels, single use, lockout, cancel");
    System.out.println(PairQR.payload("192.168.123.254","DEADBEEF".repeat(8),"001234"));
 }
}
