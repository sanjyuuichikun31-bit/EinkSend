package local.einksend.preview;

import java.io.*;
import java.nio.file.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.*;
import static local.einksend.preview.LanServer.*;

final class Storage {
    static final String BIN="EinkSend Trash";
    static String field(Map<String,String> h,String k)throws Bad {
        try {
            if(!h.containsKey(k))throw new Bad(400,"missing field");
            String value=new String(Base64.getDecoder().decode(h.get(k)),StandardCharsets.UTF_8);
            if(!value.startsWith("/"))throw new Bad(400,"missing root");
            return value.substring(1);
        } catch(IllegalArgumentException e){throw new Bad(400,"encoding");}
    }
    static File resolve(File root,String rel)throws IOException {
        if(rel.isEmpty())return root;
        String[] parts=rel.split("/",-1);
        if(parts.length>64||parts[0].equalsIgnoreCase("Android"))throw new Bad(400,"restricted");
        File f=root;
        for(String part:parts){
            f=new File(f,safeName(part));
            if(Files.isSymbolicLink(f.toPath())||!f.equals(f.getCanonicalFile()))throw new Bad(400,"restricted");
        }
        return f;
    }
    static File destination(File root,String rel)throws IOException {
        if(rel.split("/",-1)[0].equalsIgnoreCase(BIN))throw new Bad(400,"trash");
        return resolve(root,rel);
    }
    static String relative(File root,File f){return root.toPath().relativize(f.toPath()).toString();}
    static void list(File root,File dir,OutputStream out,Routes books)throws IOException{

        File[] entries=dir.listFiles();
        if(entries==null)throw new Bad(404,"unavailable");
        StringBuilder b=new StringBuilder("{\"bookFolder\":"+json(books.get())+",\"free\":"+root.getUsableSpace()+",\"total\":"+root.getTotalSpace()+",\"items\":[");
        boolean comma=false;
        for(File f:entries){
            try {resolve(root,relative(root,f));}catch(IOException e){continue;}
            boolean directory=f.isDirectory();
            if(!directory&&!f.isFile())continue;
            if(comma)b.append(',');
            comma=true;
            b.append("{\"name\":").append(json(f.getName())).append(",\"dir\":").append(directory)
                .append(",\"size\":").append(directory?0:f.length()).append(",\"modified\":").append(f.lastModified()).append('}');
        }
        reply(out,200,b.append("]}").toString());
    }
    static void download(File file,OutputStream out)throws Exception{
        if(!file.isFile())throw new Bad(404,"file");
        MessageDigest md=MessageDigest.getInstance("SHA-256");
        byte[] buffer=new byte[65536];
        try(FileInputStream in=new FileInputStream(file)){
            long size=in.getChannel().size();
            for(int n;(n=in.read(buffer))!=-1;)md.update(buffer,0,n);
            in.getChannel().position(0);
            String header="HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: "+size+
                "\r\nX-EinkMate-SHA256: "+hex(md.digest())+"\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
            out.write(header.getBytes(StandardCharsets.US_ASCII));
            for(int n;(n=in.read(buffer))!=-1;)out.write(buffer,0,n);
            out.flush();
        }
    }
    private static void duplicate(File root,File from,File to)throws IOException{
        resolve(root,relative(root,from));
        if(from.isDirectory()){
            Files.createDirectory(to.toPath());
            File[] items=from.listFiles();
            if(items==null)throw new Bad(400,"unreadable");
            for(File item:items)duplicate(root,item,new File(to,item.getName()));
        } else if(from.isFile())Files.copy(from.toPath(),to.toPath());
        else throw new Bad(400,"unsupported");
    }
    private static void cleanup(File temp){
        if(!Files.isSymbolicLink(temp.toPath())&&temp.isDirectory()){
            File[] files=temp.listFiles();
            if(files!=null)for(File f:files)cleanup(f);
        }
        temp.delete();
    }
    static void handle(File root,String method,String action,Map<String,String> h,OutputStream out,Routes books)throws Exception{
        String path=field(h,"x-path");
        File from=resolve(root,path);
        if(method.equals("GET")&&action.equals("list")){list(root,from,out,books);return;}
        if(method.equals("GET")&&action.equals("download")){download(from,out);return;}
        if(method.equals("POST") && action.equals("books")){
            if(path.split("/",-1)[0].equalsIgnoreCase(BIN))throw new Bad(400,"trash");
            synchronized(LanServer.class){
                if(!DEFAULT_BOOKS.equals(path)&&(!from.isDirectory()||!from.canWrite()))throw new Bad(412,"book folder unavailable");
                if(DEFAULT_BOOKS.equals(path)&&from.exists()&&!from.isDirectory())throw new Bad(412,"invalid folder");
                if(!books.save(path))throw new Bad(500,"save failed");
            }
            reply(out,200,"{\"ok\":true,\"bookFolder\":"+json(path)+"}");return;
        }
        if(!method.equals("POST")||from.equals(root)||path.equalsIgnoreCase(BIN))throw new Bad(400,"restricted");
        synchronized(LanServer.class){
            if(action.equals("mkdir")){
                if(from.exists())throw new Bad(409,"exists");
                Files.createDirectory(from.toPath());
            }else{
                if(!from.exists())throw new Bad(404,"missing");
                if(action.equals("trash")){
                    if(path.toLowerCase(Locale.ROOT).startsWith(BIN.toLowerCase(Locale.ROOT)+"/"))throw new Bad(400,"already trashed");
                    File bin=resolve(root,BIN);
                    if(!bin.exists())Files.createDirectory(bin.toPath());
                    publish(from,bin,from.getName());
                }else if(action.equals("move")||action.equals("copy")){
                    String dest=field(h,"x-target");
                    File to=resolve(root,dest);
                    if(to.exists())throw new Bad(409,"exists");
                    if(dest.equalsIgnoreCase(BIN)||!to.getParentFile().isDirectory())throw new Bad(400,"destination");
                    for(File parent=to.getParentFile();!parent.equals(root);parent=parent.getParentFile()){
                        if(Files.isSameFile(from.toPath(),parent.toPath()))throw new Bad(400,"recursive");
                    }
                    if(action.equals("move"))Files.move(from.toPath(),to.toPath());
                    else {
                        File stage=Files.createTempDirectory(to.getParentFile().toPath(),".eink-copy-").toFile();
                        try {
                            File data=new File(stage,"data");
                            duplicate(root,from,data);
                            Files.move(data.toPath(),to.toPath());
                        } finally {cleanup(stage);}
                    }
                }else throw new Bad(400,"action");
            }
        }
        reply(out,200,"{\"ok\":true}");
    }
}
