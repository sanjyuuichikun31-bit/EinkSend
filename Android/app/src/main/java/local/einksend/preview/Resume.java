package local.einksend.preview;

import java.io.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.ConcurrentHashMap;
import static local.einksend.preview.LanServer.*;

final class Resume {
    static final Set<String> live=ConcurrentHashMap.newKeySet();
    static String hash(String s)throws Exception{return hex(MessageDigest.getInstance("SHA-256").digest(s.getBytes(StandardCharsets.UTF_8)));}
    static String digest(File f)throws Exception {
        MessageDigest md=MessageDigest.getInstance("SHA-256");
        try(InputStream in=new FileInputStream(f)){
            byte[] b=new byte[65536];
            for(int n;(n=in.read(b))!=-1;)md.update(b,0,n);
        }
        return hex(md.digest());
    }
    static void process(File root,File dir,String name,String sha,String method,Map<String,String> h,
                        InputStream in,OutputStream out,Pairing auth,Routes routes)throws Exception{
        String token=h.get("x-einkmate-token"),task=h.get("x-task");
        if(!task.matches("[a-fA-F0-9-]{36}"))throw new Bad(400,"task");
        long total=Long.parseLong(h.get("x-total"));
        if(total<0||total>LIMIT)throw new Bad(413,"size");
        String id=hash(token+"|"+task+"|"+sha+"|"+total+"|"+name);
        if(!live.add(id))throw new Bad(423,"busy");
        try{
            String saved=routes.receipt(id);
            if(saved!=null){reply(out,200,saved);return;}
            File part=new File(dir,".einksend-"+id+".part");
            if(Files.isSymbolicLink(part.toPath())||!part.equals(part.getCanonicalFile()))throw new Bad(400,"path");
            if(method.equals("DELETE")){Files.deleteIfExists(part.toPath());reply(out,200,"{\"ok\":true}");return;}
            long offset=part.length();
            if(offset>total)throw new Bad(409,"invalid length");
            String policy=h.getOrDefault("x-conflict","rename");
            File dst=new File(dir,name);
            if(method.equals("GET")){
                if(dst.exists()&&policy.equals("ask"))throw new Bad(409,"exists");
                if(total-offset>dir.getUsableSpace())throw new Bad(507,"space");
                reply(out,200,"{\"offset\":"+offset+"}");return;
            }
            if(!method.equals("POST")||h.containsKey("transfer-encoding"))throw new Bad(400,"method");
            long len=Long.parseLong(h.get("content-length"));
            if(len<0||len>16L*1024*1024||len>total-offset||offset!=Long.parseLong(h.get("x-offset")))throw new Bad(409,"offset");
            if(len>dir.getUsableSpace())throw new Bad(507,"space");
            if("100-continue".equalsIgnoreCase(h.get("expect"))){out.write("HTTP/1.1 100 Continue\r\n\r\n".getBytes("US-ASCII"));out.flush();}
            try(RandomAccessFile f=new RandomAccessFile(part,"rw")){
                f.seek(offset);byte[] b=new byte[65536];
                long remain=len;
                try{
                    while(remain>0){int n=in.read(b,0,(int)Math.min(b.length,remain));if(n<0)throw new EOFException();f.write(b,0,n);remain-=n;}
                    f.getFD().sync();
                }catch(IOException e){f.setLength(offset);throw e;}
            }
            if(offset+len<total){reply(out,200,"{\"offset\":"+(offset+len)+"}");return;}
            if(!digest(part).equalsIgnoreCase(sha)){part.delete();throw new Bad(422,"checksum");}
            String response;
            synchronized(LanServer.class){
                if(!auth.allowed(token)||(h.containsKey("x-folder")&&!auth.manager(token)))throw new Bad(403,"revoked");
                File result;
                if(dst.exists()&&policy.equals("ask"))throw new Bad(409,"exists");
                if(dst.exists()&&policy.equals("replace")){
                    if(!auth.manager(token)||!dst.isFile()||Files.isSymbolicLink(dst.toPath()))throw new Bad(403,"replace");
                    File trash=Storage.resolve(root,Storage.BIN);
                    if(!trash.exists())Files.createDirectory(trash.toPath());
                    File backup=publish(dst,trash,name);
                    try{Files.move(part.toPath(),dst.toPath());}catch(IOException e){Files.move(backup.toPath(),dst.toPath());throw e;}
                    result=dst;
                }else result=publish(part,dir,name);
                String path=Storage.relative(root,result);
                response="{\"ok\":true,\"status\":\"saved\",\"path\":"+json(path)+",\"bytes\":"+total+",\"sha256\":"+json(sha)+"}";
                routes.record(id,response,path,total,auth.label(token));
            }
            reply(out,200,response);
        }finally{live.remove(id);}
    }
}
