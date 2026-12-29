package local.einksend.preview;

import android.app.*;
import android.os.Environment;
import android.view.*;
import android.widget.*;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;
import static local.einksend.preview.LanServer.*;

final class DirectoryPicker {
    private final Activity activity;
    private final Routes routes;
    private final ExecutorService worker=Executors.newSingleThreadExecutor(r->new Thread(()->{
        android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND);
        r.run();
    },"EinkSend-directories"));
    private final Dialog dialog;
    private final TextView title,description;
    private final LinearLayout actions;
    private final ListView list;
    private final File root;
    private String path="";
    private Category selected;
    private volatile int generation;

    DirectoryPicker(Activity activity){
        this.activity=activity;
        routes=ReceiverService.folders(activity);
        root=Environment.getExternalStorageDirectory();
        dialog=new Dialog(activity,android.R.style.Theme_Material_Light_NoActionBar);
        LinearLayout body=new LinearLayout(activity);
        body.setOrientation(LinearLayout.VERTICAL);
        int pad=(int)(16*activity.getResources().getDisplayMetrics().density);
        body.setPadding(pad,pad,pad,pad);
        title=new TextView(activity);
        title.setTextSize(23);title.setTextColor(0xff000000);
        body.addView(title);
        description=new TextView(activity);
        description.setTextSize(16);description.setPadding(0,pad,0,pad);
        description.setTextColor(0xff222222);
        body.addView(description);
        list=new ListView(activity);
        body.addView(list,new LinearLayout.LayoutParams(-1,0,1));
        actions=new LinearLayout(activity);
        actions.setOrientation(LinearLayout.VERTICAL);
        body.addView(actions);
        dialog.setContentView(body);
        dialog.setOnDismissListener(d->{generation++;worker.shutdownNow();});
        dialog.setOnKeyListener((d,k,e)->{
            if(k!=KeyEvent.KEYCODE_BACK||selected==null)return false;
            if(e.getAction()==KeyEvent.ACTION_UP)back();
            return true;
        });
    }
    void show(){dialog.show();categories();}
    void close(){generation++;worker.shutdownNow();if(dialog.isShowing())dialog.dismiss();}
    private void toast(String msg){Toast.makeText(activity,msg,Toast.LENGTH_LONG).show();}
    private void button(LinearLayout row,String text,Runnable click){
        Button b=new Button(activity);b.setText(text);b.setAllCaps(false);
        b.setOnClickListener(v->click.run());
        row.addView(b,new LinearLayout.LayoutParams(0,-2,1));
    }
    private LinearLayout row(){
        LinearLayout r=new LinearLayout(activity);actions.addView(r);return r;
    }
    private void categories(){
        generation++;selected=null;path="";
        title.setText("接收目录");
        description.setText("点按分类选择本机文件夹。只影响此后快速发送的文件，不移动已有文件。");
        List<String> labels=new ArrayList<>();
        for(Category c:Category.values())labels.add(c.label+"\n/"+routes.get(c));
        list.setAdapter(new ArrayAdapter<String>(activity,android.R.layout.simple_list_item_1,labels){
            public View getView(int pos,View old,ViewGroup parent){
                TextView v=(TextView)super.getView(pos,old,parent);
                v.setLayoutParams(new AbsListView.LayoutParams(-1,-2));
                v.setSingleLine(false);v.setTextSize(17);v.setPadding(16,18,16,18);
                v.setTextColor(0xff000000);return v;
            }
        });
        list.setOnItemClickListener((a,v,i,id)->{
            selected=Category.values()[i];browse("");
        });
        actions.removeAllViews();button(row(),"完成",dialog::dismiss);
    }
    private void back(){
        if(path.isEmpty())categories();
        else browse(path.substring(0,Math.max(0,path.lastIndexOf('/'))));
    }
    private String child(String name){return path.isEmpty()?name:path+"/"+name;}
    private void browse(String next){
        int ticket=++generation;
        path=next;
        title.setText(selected.label+" · 选择目录");
        String types=selected==Category.OTHER?"包括压缩包、安装包及未分类文件":selected.extensions.toUpperCase(Locale.ROOT);
        description.setText(types+"\n当前设置  /"+routes.get(selected)+"\n正在浏览  /"+path);
        list.setAdapter(null);
        actions.removeAllViews();
        LinearLayout nav=row();
        button(nav,path.isEmpty()?"返回分类":"上一级",this::back);
        button(nav,"新建文件夹",this::create);
        LinearLayout confirm=row();
        button(confirm,"恢复默认",()->new AlertDialog.Builder(activity).setTitle("恢复默认目录？")
            .setMessage(selected.label+"\n/"+selected.initial).setNegativeButton("取消",null)
            .setPositiveButton("恢复",(d,w)->save(selected.initial)).show());
        button(confirm,"选用此目录",()->save(path));

        worker.execute(()->{
            if(ticket!=generation)return;
            ArrayList<String> names=new ArrayList<>();
            boolean success=false;
            try{
                File base=root.getCanonicalFile();
                File[] dirs=Storage.destination(base,next).listFiles(f->ticket==generation&&f.isDirectory());
                if(dirs!=null){
                    for(File dir:dirs){
                        if(ticket!=generation)return;
                        try{Storage.destination(base,Storage.relative(base,dir));names.add(dir.getName());}
                        catch(IOException ignored){}
                    }
                    Collections.sort(names,String.CASE_INSENSITIVE_ORDER);
                    success=true;
                }
            }catch(IOException|SecurityException ignored){}
            boolean ok=success;
            activity.runOnUiThread(()->{
                if(ticket!=generation||!dialog.isShowing())return;
                if(!ok){toast("无法读取目录，请检查文件权限。");return;}
                if(names.isEmpty())description.append("\n没有子文件夹，可直接选用此目录。");
                list.setAdapter(new ArrayAdapter<>(activity,android.R.layout.simple_list_item_1,names));
                list.setOnItemClickListener((a,v,i,id)->browse(child(names.get(i))));
            });
        });
    }
    private void create(){
        EditText name=new EditText(activity);name.setSingleLine(true);
        new AlertDialog.Builder(activity).setTitle("新建文件夹").setView(name)
            .setNegativeButton("取消",null).setPositiveButton("创建并进入",(d,w)->{
                try{
                    String next=child(safeName(name.getText().toString().trim()));
                    File dir=Storage.destination(root.getCanonicalFile(),next);
                    if(!dir.mkdir()){toast("同名项目已存在或目录不可写。");return;}
                    browse(next);
                }catch(IOException|SecurityException e){toast("请检查文件夹名称及写入权限。");}
            }).show();
    }
    private void save(String value){
        try{
            File dir=Storage.destination(root.getCanonicalFile(),value);
            if(!(value.equals(selected.initial)&&!dir.exists())&&(!dir.isDirectory()||!dir.canWrite())){
                toast("目录不可用，请重新选择。");return;
            }
            if(!routes.save(selected,value)){toast("设置保存失败。");return;}
            categories();
        }catch(IOException|SecurityException e){toast("无法使用该目录。");}
    }
}
