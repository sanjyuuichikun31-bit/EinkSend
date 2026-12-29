package local.einksend.preview;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.MessageDigest;
import javax.net.ssl.*;
import java.util.*;
import java.util.concurrent.*;

/** HTTPS-only HTTP/1.1 receiver. Management endpoints require separate per-client authorization. */
public final class LanServer implements AutoCloseable {
    public static final long LIMIT = 64L * 1024 * 1024 * 1024;
    static final String DEFAULT_BOOKS="Books/EinkSend";
    enum Category {
        BOOKS("books","电子书",DEFAULT_BOOKS,"epub pdf txt mobi azw azw3 fb2 djvu cbz cbr umd chm"),
        DOCUMENTS("documents","办公文档","Documents/EinkSend","doc docx ppt pptx xls xlsx rtf md csv odt ods odp"),
        PICTURES("pictures","图片","Pictures","jpg jpeg png gif webp heic heif bmp tif tiff avif svg"),
        MUSIC("music","音乐与音频","Music","mp3 flac wav m4a aac ogg oga opus wma ape aiff alac m4b"),
        FONTS("fonts","字体","Fonts","ttf otf ttc otc woff woff2"),
        OTHER("other","其他文件","Download","");
        final String key,label,initial,extensions;
        Category(String key,String label,String initial,String extensions){
            this.key=key; this.label=label; this.initial=initial; this.extensions=extensions;
        }
        static Category of(String name){
            int dot=name.lastIndexOf('.');
            if(dot<0||dot==name.length()-1)return OTHER;
            String ext=name.substring(dot+1).toLowerCase(Locale.ROOT);
            for(Category c:values())if(Arrays.asList(c.extensions.split(" ")).contains(ext))return c;
            return OTHER;
        }
    }
    interface Routes {
        default String device(){return "EinkSend";}
        default String receipt(String id){return null;}
        default void record(String id,String response,String path,long size,String client){}
        default void working(boolean active){}

        String get(Category category);
        boolean save(Category category,String path);
        default String get(){return get(Category.BOOKS);}
        default boolean save(String path){return save(Category.BOOKS,path);}
    }
    private final Routes books;
    private final File root;
    private final Pairing pairing;
    private final ServerSocket listener;
    private final Set<Socket> clients = Collections.synchronizedSet(new HashSet<Socket>());
    private final ThreadPoolExecutor pool = new ThreadPoolExecutor(2,2,4,TimeUnit.SECONDS,new ArrayBlockingQueue<Runnable>(2),job->{
        Thread t=new Thread(job,"EinkSend-HTTPS");
        t.setPriority(Thread.NORM_PRIORITY-1);
        return t;
    });
    private volatile boolean stopped;
    static volatile String tlsStatus="";
    public LanServer(InetAddress bind, int port, File root, Pairing pairing, Routes books, SSLContext tls) throws IOException {
        pool.allowCoreThreadTimeOut(true);
        this.root=root.getCanonicalFile(); this.pairing=pairing; this.books=books;
        if(tls==null) throw new IllegalArgumentException("TLS required");
        SSLServerSocket secure=(SSLServerSocket)tls.getServerSocketFactory().createServerSocket();
        secure.setEnabledProtocols(Arrays.stream(secure.getSupportedProtocols()).filter(x->x.equals("TLSv1.2")||x.equals("TLSv1.3")).toArray(String[]::new));
        listener = secure;
        try{listener.setReuseAddress(true); listener.bind(new InetSocketAddress(bind,port));}
        catch(IOException ex){try{listener.close();}catch(IOException ignored){}throw ex;}
        Thread t = new Thread(this::accept,"einkmate-listener"); t.setDaemon(true); t.setPriority(Thread.NORM_PRIORITY-1); t.start();
    }
    boolean healthy(){return !stopped&&!listener.isClosed();}
    public int port() { return listener.getLocalPort(); }
    private void accept() {
        while (!stopped) {
            try {
                Socket s = listener.accept();
                try{s.setSoTimeout(6000);}
                catch(IOException ex){try{s.close();}catch(IOException ignored){}continue;}
                clients.add(s);
                try { pool.execute(() -> serve(s)); } catch (RejectedExecutionException e) { clients.remove(s);try{s.close();}catch(IOException ignored){} }
            } catch (IOException e) { if (!stopped){try{listener.close();}catch(IOException ignored){}break;} }
        }
    }
    // Do not accept new work during sleep. Finish already accepted requests if Wi-Fi survives.
    void drain(){
        stopped=true;
        try {listener.close();}catch(IOException ignored){}
        pool.shutdown();
    }
    boolean drained(){return pool.isTerminated();}
    public void close() {
        stopped=true; try { listener.close(); } catch (IOException ignored) {}
        synchronized(clients) { for(Socket s:clients) try {s.close();} catch(IOException ignored){} }
        pool.shutdownNow();
    }
    static String safeName(String n) throws Bad {
        if(n.isEmpty() || n.startsWith(".") || n.contains("/") || n.contains("\\") || n.getBytes(StandardCharsets.UTF_8).length>200) throw new Bad(400,"invalid filename");
        for(int i=0;i<n.length();i++) if(Character.isISOControl(n.charAt(i))) throw new Bad(400,"invalid filename");
        return n;
    }
    static class Bad extends IOException { final int status; Bad(int s,String m){super(m);status=s;} }
    static String line(InputStream in,int max) throws IOException {
        ByteArrayOutputStream b=new ByteArrayOutputStream();
        while(b.size()<=max) { int c=in.read(); if(c<0) throw new EOFException(); if(c=='\r') {if(in.read()!='\n') throw new Bad(400,"invalid line"); return b.toString("US-ASCII");} if(c=='\n') throw new Bad(400,"invalid line"); b.write(c); }
        throw new Bad(400,"header too long");
    }
    static String json(String x) { return "\""+x.replace("\\","\\\\").replace("\"","\\\"").replace("\n","\\n").replace("\r","\\r")+"\""; }
    static void reply(OutputStream out,int status,String body) throws IOException {
        byte[] b=body.getBytes(StandardCharsets.UTF_8);
        out.write(("HTTP/1.1 "+status+(status==200?" OK":" Error")+"\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: "+b.length+"\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n").getBytes(StandardCharsets.US_ASCII));out.write(b);out.flush();
    }
    private static long copy(InputStream in,OutputStream out,long len,MessageDigest md,long deadline) throws IOException {
        byte[] buf=new byte[65536]; long left=len;
        while(left>0) {if(System.nanoTime()>deadline)throw new Bad(408,"timeout");int n=in.read(buf,0,(int)Math.min(left,buf.length));if(n<0)throw new EOFException();out.write(buf,0,n);md.update(buf,0,n);left-=n;}
        return len;
    }
    static String hex(byte[] bytes) {StringBuilder b=new StringBuilder();for(byte x:bytes)b.append(String.format(Locale.ROOT,"%02x",x&255));return b.toString();}
    static synchronized File publish(File temp,File dir,String name) throws IOException {
        int dot=name.lastIndexOf('.');String stem=dot>0?name.substring(0,dot):name,ext=dot>0?name.substring(dot):"";
        for(int i=0;i<1000;i++) { File dst=new File(dir,i==0?name:stem+" ("+i+")"+ext);try {Files.move(temp.toPath(),dst.toPath());return dst;}catch(FileAlreadyExistsException e){} }
        throw new IOException("too many filename conflicts");
    }
    private void serve(Socket s) {

        try(Socket socket=s; InputStream in=new BufferedInputStream(s.getInputStream()); OutputStream out=new BufferedOutputStream(s.getOutputStream())) {
            try {
                ((SSLSocket)s).startHandshake();s.setSoTimeout(15000);
                tlsStatus="TLS 握手成功";
            } catch(IOException e) {
                Throwable cause=e;
                for(int i=0;i<5 && cause.getCause()!=null;i++)cause=cause.getCause();
                tlsStatus="TLS 握手失败 · "+cause.getClass().getSimpleName();
                return;
            }
            handle(s.getInetAddress(),in,out,root,pairing,books);
        } catch(IOException ignored) {} finally {clients.remove(s);}
    }
    static void handle(InetAddress peer,InputStream in,OutputStream out,File root,Pairing pairing,Routes books) throws IOException {
        File temp=null; boolean working=false;
        try {
            try {
                if(!(peer.isSiteLocalAddress()||peer.isLoopbackAddress())) throw new Bad(403,"private LAN only");
                String[] r=line(in,4096).split(" ", -1);if(r.length!=3||!r[2].equals("HTTP/1.1"))throw new Bad(400,"invalid request");
                Map<String,String> h=new HashMap<>();int total=0;
                for(int count=0;;count++){String l=line(in,4096);total+=l.length();if(total>16384||count>64)throw new Bad(400,"too many headers");if(l.isEmpty())break;int p=l.indexOf(':');if(p<=0)throw new Bad(400,"invalid header");String key=l.substring(0,p).toLowerCase(Locale.ROOT);if(h.put(key,l.substring(p+1).trim())!=null)throw new Bad(400,"duplicate header");}
                if(r[0].equals("POST")&&r[1].equals("/pair")){
                    String token=pairing.claim(h.getOrDefault("x-pair-code",""),h.getOrDefault("x-client","Mac"),h.getOrDefault("x-einkmate-token",""));
                    if(token==null) throw new Bad(403,"pairing denied");
                    reply(out,200,"{\"token\":"+json(token)+"}");return;
                }
                if(!pairing.allowed(h.getOrDefault("x-einkmate-token","")))throw new Bad(401,"unauthorized");
                String token=h.get("x-einkmate-token");
                if(r[1].startsWith("/files/")||h.containsKey("x-folder")){
                    if(!pairing.manager(token))throw new Bad(403,"management permission required");
                    if(r[1].startsWith("/files/")){
                        Storage.handle(root,r[0],r[1].substring(7),h,out,books);return;
                    }
                }
                if(r[0].equals("GET")&&r[1].equals("/health")){reply(out,200,"{\"ok\":true,\"service\":\"einkmate-receiver\",\"version\":30,\"resume\":true,\"device\":"+json(books.device())+",\"manager\":"+pairing.manager(token)+",\"bookFolder\":"+json(books.get())+",\"client\":"+json(pairing.label(token))+"}");return;}
                if((!r[0].equals("POST")&&!h.containsKey("x-task"))||!r[1].startsWith("/upload?name="))throw new Bad(404,"not found");
                String name=safeName(URLDecoder.decode(r[1].substring(13),"UTF-8"));
                if(!h.getOrDefault("content-encoding","identity").equalsIgnoreCase("identity"))throw new Bad(400,"unsupported content encoding");
                String transfer=h.getOrDefault("transfer-encoding","");boolean chunked=transfer.equalsIgnoreCase("chunked");long len=-1;
                if(!transfer.isEmpty()&&!chunked)throw new Bad(400,"unsupported encoding");
                if(h.containsKey("x-task")){}else if(h.containsKey("content-length")){if(chunked)throw new Bad(400,"ambiguous length");try{len=Long.parseLong(h.get("content-length"));}catch(NumberFormatException e){throw new Bad(400,"invalid length");}if(len<0||len>LIMIT)throw new Bad(413,"file too large");}else if(!chunked)throw new Bad(411,"length required");
                if(h.getOrDefault("content-type","").toLowerCase(Locale.ROOT).startsWith("multipart/"))throw new Bad(400,"send raw file body");
                String expected=h.get("x-einkmate-sha256");
                if(expected==null||!expected.matches("(?i)[0-9a-f]{64}"))throw new Bad(400,"SHA-256 required");
                Category type=Category.of(name);
                boolean manual=h.containsKey("x-folder");
                String folder=manual?Storage.field(h,"x-folder"):books.get(type);
                File dir=Storage.destination(root,folder);
                if(manual&&!dir.isDirectory())throw new Bad(404,"folder missing");
                if(!manual&&type.initial.equals(folder)&&!dir.exists())dir.mkdirs();
                if(!dir.isDirectory()||!dir.canWrite())throw new Bad(412,"folder unavailable");
                if(h.containsKey("x-task")){
                    boolean post=r[0].equals("POST");
                    if(post)books.working(true);
                    try{Resume.process(root,dir,name,expected,r[0],h,in,out,pairing,books);}
                    finally{if(post)books.working(false);}
                    return;
                }
                books.working(true);working=true;
                temp=File.createTempFile(".einkmate-",".part",dir);MessageDigest md=MessageDigest.getInstance("SHA-256");long size=0;
                if("100-continue".equalsIgnoreCase(h.get("expect"))){out.write("HTTP/1.1 100 Continue\r\n\r\n".getBytes(StandardCharsets.US_ASCII));out.flush();}
                long deadline=System.nanoTime()+TimeUnit.MINUTES.toNanos(15);
                try(FileOutputStream f=new FileOutputStream(temp)){
                    if(chunked){while(true){String raw=line(in,128).split(";",2)[0];long n;try{n=Long.parseLong(raw,16);}catch(NumberFormatException e){throw new Bad(400,"invalid chunk");}if(n<0||n>LIMIT-size)throw new Bad(413,"file too large");if(n==0){if(!line(in,4096).isEmpty())throw new Bad(400,"trailers not supported");break;}size+=copy(in,f,n,md,deadline);if(!line(in,2).isEmpty())throw new Bad(400,"invalid chunk ending");if(System.nanoTime()>deadline)throw new Bad(408,"timeout");}}
                    else {size=copy(in,f,len,md,deadline);} f.getFD().sync();
                }
                String actual=hex(md.digest());
                if(!actual.equalsIgnoreCase(expected))throw new Bad(422,"SHA-256 mismatch");
                MessageDigest disk=MessageDigest.getInstance("SHA-256");
                try(InputStream read=new FileInputStream(temp)){byte[] buf=new byte[65536];int n;while((n=read.read(buf))!=-1)disk.update(buf,0,n);}
                if(!actual.equals(hex(disk.digest())))throw new Bad(422,"stored SHA-256 mismatch");
                if(h.containsKey("x-folder")?!pairing.manager(token):!pairing.allowed(token))throw new Bad(403,"revoked");
                File saved=publish(temp,dir,name);temp=null;
                books.record("", "",Storage.relative(root,saved),size,pairing.label(token));
                reply(out,200,"{\"ok\":true,\"status\":\"saved\",\"path\":"+json((folder.isEmpty()?"":folder+"/")+saved.getName())+",\"bytes\":"+size+",\"sha256\":"+json(actual)+"}");
            } catch(Bad e){reply(out,e.status,"{\"ok\":false,\"error\":"+json(e.getMessage())+"}");}
            catch(Exception e){reply(out,500,"{\"ok\":false,\"error\":\"upload failed or result uncertain\"}");}
        } finally {if(temp!=null)temp.delete();if(working)books.working(false);}
    }
}
