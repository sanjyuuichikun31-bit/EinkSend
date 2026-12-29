package local.einksend.preview;
import java.io.*;
import java.net.*;
import java.nio.file.*;
import java.util.*;
class Test {
 static Set<String> grants=new HashSet<>();
 static Set<String> managers=new HashSet<>();
 static String enc(String s)throws Exception{return Base64.getEncoder().encodeToString(("/"+s).getBytes("UTF-8"));}
 static String path(String s)throws Exception{return "\r\nX-Path: "+enc(s);}
 static String to(String s)throws Exception{return "\r\nX-Target: "+enc(s);}
 static Pairing auth=new Pairing(new Pairing.Store(){
    public boolean manager(String h){return managers.contains(h);}
    public String label(String h){return "Mac";}
    public boolean contains(String key){return grants.contains(key);}
    public boolean save(String key,String label){return grants.add(key);}
 });
 static class Pref implements LanServer.Routes {
   Map<String,String> values=new HashMap<>();
   public String receipt(String id){return values.get("saved."+id);}
   public void record(String id,String response,String path,long size,String client){values.put("saved."+id,response);}
   public String get(LanServer.Category c){return values.getOrDefault(c.key,c.initial);}
   public boolean save(LanServer.Category c,String path){values.put(c.key,path);return true;}
 }
 static Pref han=new Pref(),ocean=new Pref(),books=han;
 static File root;
 static String send(String request,int status)throws Exception {
   ByteArrayOutputStream out=new ByteArrayOutputStream();
   LanServer.handle(InetAddress.getLoopbackAddress(),new ByteArrayInputStream(request.getBytes("UTF-8")),out,root,auth,books);
   String body=out.toString("UTF-8");
   if(!body.startsWith("HTTP/1.1 "+status+" "))throw new AssertionError(status+" got "+body.split("\r")[0]);
   return body;
 }
 public static void main(String[] args)throws Exception {
   root=new File(args[0]).getCanonicalFile();
   String claim="POST /pair HTTP/1.1\r\nX-Pair-Code: ";
   String end="\r\n\r\n";
   send(claim+"000000"+end,403);
   auth.open();String code=auth.current();
   for(int i=0;i<5;i++)send(claim+"wrong"+end,403);
   send(claim+code+end,403);
   auth.open();code=auth.current();
   java.lang.reflect.Field f=Pairing.class.getDeclaredField("deadline");f.setAccessible(true);f.setLong(auth,System.nanoTime()-1);
   send(claim+code+end,403);
   auth.open();code=auth.current();
   String key=send(claim+code+end,200).split("\"token\":\"")[1].split("\"")[0];
   send(claim+code+end,403);
   if(grants.contains(key))throw new AssertionError();
   String h=" HTTP/1.1\r\nX-EinkMate-Token: "+key;
   send("GET /health"+h+end,200);
   String chunk=" /upload?name=resume.pdf"+h+"\r\nX-Total: 3\r\nX-EinkMate-SHA256: "+Resume.hash("abc")+"\r\nX-Task: ";
   String track=chunk+UUID.randomUUID();
   String a="\r\nX-Offset: 0\r\nContent-Length: 1"+end+"a";
   String bc="\r\nX-Offset: 1\r\nContent-Length: 2"+end+"bc";
   send("POST"+track+a,200);
   send("POST"+track+a,409);
   if(!send("GET"+track+end,200).contains("\"offset\":1"))throw new AssertionError();
   send("POST"+track+bc,200);
   if(!send("GET"+track+end,200).contains("saved"))throw new AssertionError();
   send("POST"+track+bc,200);
   if(new File(root,"Books/EinkSend/resume (1).pdf").exists())throw new AssertionError();
   send("GET"+chunk+UUID.randomUUID()+"\r\nX-Conflict: ask"+end,409);
   String another=chunk+UUID.randomUUID();
   send("POST"+another+a,200);
   send("DELETE"+another+end,200);
   if(!send("GET"+another+end,200).contains("\"offset\":0"))throw new AssertionError();
   send("POST"+another+a,200);
   send("POST"+another+"\r\nX-Conflict: replace"+bc,403);
   managers.add(Pairing.hash(key));
   send("POST"+another+"\r\nX-Conflict: replace\r\nX-Offset: 3\r\nContent-Length: 0"+end,200);
   managers.clear();
   if(!Files.readString(root.toPath().resolve("EinkSend Trash/resume.pdf")).equals("abc"))throw new AssertionError();
   System.out.println("PASS resume, wrong offset, lost receipt, cancel, conflict, authorized replacement");
   String upload="POST /upload?name=test.epub"+h+"\r\nContent-Length: 3\r\nX-EinkMate-SHA256: ";
   send(upload+"0".repeat(64)+end+"abc",422);
   send(upload+"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"+end+"abc",200);
   if(!Files.readString(root.toPath().resolve("Books/EinkSend/test.epub")).equals("abc"))throw new AssertionError();
   String list="GET /files/list"+h;
   String folder="资料 + 2026";
   String source="Books/EinkSend/test.epub";
   String target=folder+"/论文 1.epub";
   String mkdir="POST /files/mkdir"+h;
   String move="POST /files/move"+h;
   String copy="POST /files/copy"+h;
   String download="GET /files/download"+h;
   String trash="POST /files/trash"+h;
   send(list+path("")+end,403);
   send(mkdir+path(folder)+end,403);
   send(upload.replace("Content-Length","X-Folder: "+enc("")+"\r\nContent-Length")+"0".repeat(64)+end+"abc",403);
   managers.add(Pairing.hash(key));
   send(mkdir+path(folder)+end,200);
   send(mkdir+path(folder)+end,409);
   if(!send(list+path("")+end,200).contains(folder))throw new AssertionError();
   send(copy+path(source)+to(target)+end,200);
   send(copy+path(source)+to(target)+end,409);
   if(!send(download+path(target)+end,200).endsWith("\r\n\r\nabc"))throw new AssertionError();
   send(move+path(target)+to("论文.epub")+end,200);
   send(trash+path("论文.epub")+end,200);
   send(move+path("EinkSend Trash/论文.epub")+to(target)+end,200);
   send(copy+path(folder)+to(folder+"/nested")+end,400);
   send(copy+path(folder)+to("备份")+end,200);
   send(download+path("备份/论文 1.epub")+end,200);
   send(move+path(folder)+to("备份")+end,409);
   send(trash+path("")+end,400);
   send(list+path("../outside")+end,400);
   send(list+path("Android/data")+end,400);
   Files.createSymbolicLink(root.toPath().resolve("link"),root.toPath().getParent());
   send(list+path("link")+end,400);
   send(upload.replace("Content-Length","X-Folder: "+enc(folder)+"\r\nContent-Length")+"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"+end+"abc",200);
   send(download+path(folder+"/test.epub")+end,200);
   String set="POST /files/books"+h;
   String data="ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"+end+"abc";
   send(set+path("Android/data")+end,400);
   send(set+path("EinkSend Trash")+end,400);
   send(set+path("../outside")+end,400);
   send(set+path("missing")+end,412);
   send(set+path(folder)+end,200);
   if(!send(list+path("")+end,200).contains("\"bookFolder\":\""+folder+"\""))throw new AssertionError();
   books=ocean;
   if(!books.get().equals("Books/EinkSend"))throw new AssertionError();
   send(set+path("备份")+end,200);
   send(upload.replace("test.epub","ocean.PDF")+data,200);
   send(download+path("备份/ocean.PDF")+end,200);
   books=han;
   send(upload.replace("test.epub","han.epub")+data,200);
   send(download+path(folder+"/han.epub")+end,200);
   send(upload.replace("test.epub","manual.txt").replace("Content-Length","X-Folder: "+enc("Books")+"\r\nContent-Length")+data,200);
   send(download+path("Books/manual.txt")+end,200);
   send(upload.replace("test.epub","update.apk")+data,200);
   send(download+path("Download/update.apk")+end,200);
   send(move+path(folder)+to("renamed")+end,200);
   send(upload.replace("test.epub","missing.epub")+data,412);
   send(set+path("Books/EinkSend")+end,200);
   send(upload.replace("test.epub","default.epub")+data,200);
   send(download+path("Books/EinkSend/default.epub")+end,200);
   if(!ocean.get().equals("备份"))throw new AssertionError();
   managers.clear();
   send(set+path("备份")+end,403);
   String[] examples={"书.EPUB","资料.DOCX","图片.HeIc","有声书.m4b","字库.otc","归档.zip"};
   String[] defaults={"Books/EinkSend","Documents/EinkSend","Pictures","Music","Fonts","Download"};
   for(LanServer.Category c:LanServer.Category.values()){
       String file=examples[c.ordinal()];
       if(LanServer.Category.of(file)!=c || !c.initial.equals(defaults[c.ordinal()]))throw new AssertionError(c);
       String encoded=URLEncoder.encode(file,"UTF-8");
       String request=upload.replace("test.epub",encoded)+data;
       send(request,200);
       if(!Files.exists(root.toPath().resolve(c.initial+"/"+file)))throw new AssertionError(file);
       String custom="自定义/"+c.label;
       Files.createDirectories(root.toPath().resolve(custom));
       han.save(c,custom);
       send(request,200);
       if(!Files.exists(root.toPath().resolve(custom+"/"+file)))throw new AssertionError(custom);
       if(ocean.get(c).equals(custom))throw new AssertionError("shared");
       han.save(c,c.initial);
   }
   if(LanServer.Category.of("README")!=LanServer.Category.OTHER)throw new AssertionError();
   for(LanServer.Category c:LanServer.Category.values()){
       if(c.extensions.isEmpty())continue;
       for(String ext:c.extensions.split(" "))if(LanServer.Category.of("file."+ext)!=c)throw new AssertionError(ext);
   }
   System.out.println("PASS six categories, extensions, default and custom uploads without manager access");
   System.out.println("PASS independent reader folders, explicit override, fallback reset, missing folder, routing, permissions");
   send(download+path(target)+end,403);
   send(trash+path(target)+end,403);
   send("GET /health"+h+end,200);
   System.out.println("PASS permissions, unicode, list, mkdir, copy tree, move, trash/restore, collision, paths, upload/download");
   auth.open();String key2=auth.claim(auth.current(),"Mac");
   grants.remove(Pairing.hash(key));
   send("GET /health"+h+end,401);
   if(!auth.allowed(key2))throw new AssertionError();
   System.out.println("PASS pairing, expiry, lockout, replay, health, checksum, upload, individual revocation");
 }
}
