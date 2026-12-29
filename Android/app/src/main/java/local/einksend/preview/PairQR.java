package local.einksend.preview;
// QR Model 2, version 4-L, alphanumeric or byte, mask 0.
final class PairQR {
    private final boolean[][] used=new boolean[33][33], grid=new boolean[33][33];
    private final int[] data=new int[100];
    private int bit;
    private void put(int v,int n){
        while(n-->0){data[bit/8]|=((v>>>n)&1)<<(7-bit%8);bit++;}
    }
    private static int mul(int a,int b){
        int v=0;
        for(;b!=0;b>>=1){if((b&1)!=0)v^=a;a<<=1;if(a>=256)a^=0x11d;}
        return v;
    }
    static String payload(String ip,String fingerprint,String code){
        if(!fingerprint.matches("[0-9A-F]{64}")||!code.matches("[0-9]{6}"))throw new IllegalArgumentException();
        byte[] cert=new byte[32];
        for(int i=0;i<32;i++)cert[i]=(byte)Integer.parseInt(fingerprint.substring(2*i,2*i+2),16);
        return "ES3:"+ip+":"+java.util.Base64.getEncoder().encodeToString(cert)+":"+code;
    }
    private void encode(String s){
        put(4,4);put(s.length(),8);
        for(int i=0;i<s.length();i++)put(s.charAt(i),8);
        put(0,4);put(0,(8-bit%8)%8);
        for(int pad=236;bit<640;pad^=253)put(pad,8);
        int[] g=new int[21];g[0]=1;
        for(int i=0,r=1;i<20;i++,r=mul(r,2))
            for(int k=i+1;k>0;k--)g[k]^=mul(g[k-1],r);
        int[] a=data.clone();
        for(int i=0;i<80;i++)for(int k=1;k<=20;k++)a[i+k]^=mul(a[i],g[k]);
        System.arraycopy(a,80,data,80,20);
    }
    private void set(int x,int y,boolean v){
        if(x>=0&&y>=0&&x<33&&y<33){used[y][x]=true;grid[y][x]=v;}
    }
    private void target(int x,int y,int r){
        for(int i=-r;i<=r;i++)for(int j=-r;j<=r;j++){
            int d=Math.max(Math.abs(i),Math.abs(j));set(x+i,y+j,d!=r-2&&d!=r&&r==4 || r==2&&d!=1);
        }
    }
    boolean[][] make(String s){
        if(!s.matches("ES3:[0-9.]{7,15}:[A-Za-z0-9+/]{43}=:[0-9]{6}"))throw new IllegalArgumentException();
        encode(s);
        for(int i=0;i<33;i++){set(6,i,i%2==0);set(i,6,i%2==0);}
        target(3,3,4);target(29,3,4);target(3,29,4);target(26,26,2);
        for(int i=0;i<15;i++){
            boolean v=(0x77c4>>i&1)!=0;
            if(i<8)set(8,i<6?i:i+1,v);else set(i==8?7:14-i,8,v);
            if(i<8)set(32-i,8,v);else set(8,18+i,v);
        }
        set(8,25,true);
        int n=0;boolean up=true;
        for(int x=32;x>0;x-=2,up=!up){
            if(x==6)x--;
            for(int row=0;row<33;row++)for(int j=0;j<2;j++){
                int y=up?32-row:row,c=x-j;
                if(used[y][c])continue;
                grid[y][c]=(n<800&&(data[n/8]>>(7-n%8)&1)!=0)^((y+c)%2==0);n++;
            }
        }
        return grid;
    }
}
