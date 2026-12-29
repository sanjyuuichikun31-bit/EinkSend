package local.einksend.preview;
import static local.einksend.preview.ReceivePolicy.*;
import static local.einksend.preview.ReceivePolicy.Mode.*;
import java.net.*;
import java.util.*;
class SleepTest{
 public static void main(String[] args)throws Exception{
    for(int i=0;i<16;i++){
        boolean enabled=(i&1)!=0,awake=(i&2)!=0,permission=(i&4)!=0,wifi=(i&8)!=0;
        Mode m=mode(enabled,awake,permission,wifi);
        assert (m==LISTEN)==(i==15);
        if(!enabled)assert m==STOPPED;
        else if(!awake)assert m==SLEEP;
        else if(!permission)assert m==PERMISSION;
        else if(!wifi)assert m==WAIT_NETWORK;
    }
    System.out.println("PASS 16 states, including manual stop, screen off, Wi-Fi restore");
}}
