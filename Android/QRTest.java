package local.einksend.preview;
class QRTest {
 public static void main(String[] a)throws Exception{
    boolean[][] g=new PairQR().make(a.length>0?a[0]:"ES1:01234567:"+"ABCD0123".repeat(8)+":012345");
    for(int y=0;y<410;y++)for(int x=0;x<410;x++){
        int i=x/10-4,j=y/10-4;
        System.out.write(i>=0&&i<33&&j>=0&&j<33&&g[j][i]?0:255);
    }
    System.out.flush();
 }
}
