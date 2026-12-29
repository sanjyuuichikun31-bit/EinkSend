package local.einksend.preview;
import android.app.*;
import android.content.*;
import android.os.*;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.view.*;
import android.widget.*;
import android.provider.Settings;
import android.net.Uri;
import java.util.*;

public class MainActivity extends Activity {
 final Handler h=new Handler(Looper.getMainLooper());
 SharedPreferences cfg,clients;
 boolean details,grant;
 boolean showingPair;
 final Runnable expirePair=()->{if(showingPair)leavePair(true);};
 void leavePair(boolean render){
    if(!showingPair)return;
    showingPair=false;
    h.removeCallbacks(expirePair);
    ReceiverService.pairing(this).close();
    if(render)home();
 }
 @Override public void onBackPressed(){
    if(showingPair)leavePair(true);else super.onBackPressed();
 }
 int dp(int n){return Math.round(getResources().getDisplayMetrics().density*n);}
 LinearLayout box(boolean row){LinearLayout b=new LinearLayout(this);b.setOrientation(row?0:1);b.setGravity(Gravity.CENTER_VERTICAL);return b;}
 TextView txt(String s,int sp,boolean bold){
    TextView v=new TextView(this);v.setText(s);v.setTextSize(sp);v.setTextColor(Color.BLACK);
    if(bold)v.setTypeface(Typeface.DEFAULT_BOLD);v.setPadding(0,dp(6),0,dp(6));v.setGravity(Gravity.CENTER_VERTICAL);return v;
 }
 void stretch(LinearLayout b,View v){b.addView(v,new LinearLayout.LayoutParams(0,-2,1));}
 void line(LinearLayout b){View v=new View(this);v.setBackgroundColor(0xff888888);b.addView(v,-1,dp(1));}
 TextView action(String title,boolean primary,View.OnClickListener click){
    TextView v=txt(title,16,true);v.setGravity(Gravity.CENTER);v.setMinHeight(dp(50));v.setOnClickListener(click);
    GradientDrawable bg=new GradientDrawable();bg.setCornerRadius(dp(10));bg.setColor(primary?0xff202020:Color.WHITE);bg.setStroke(dp(1),Color.BLACK);
    v.setBackground(bg);v.setTextColor(primary?Color.WHITE:Color.BLACK);return v;
 }
 void row(LinearLayout b,String title,String sub,View.OnClickListener click){
    line(b);LinearLayout r=box(true);stretch(r,txt(title,18,true));r.addView(txt(sub+"    〉",15,false));r.setMinimumHeight(dp(65));r.setOnClickListener(click);b.addView(r);
 }
 void start(){
    if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)!=0)requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS},102);
    startForegroundService(new Intent(this,ReceiverService.class));
 }
 void permission(){
    grant=true;
    if(Build.VERSION.SDK_INT>=30){
        try{startActivity(new Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,Uri.parse("package:"+getPackageName())));}
        catch(Exception e){startActivity(new Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION));}
    }else requestPermissions(new String[]{android.Manifest.permission.WRITE_EXTERNAL_STORAGE},101);
 }
 void rename(){
    EditText t=new EditText(this);t.setSingleLine();t.setText(ReceiverService.name(this));
    new AlertDialog.Builder(this).setTitle("阅读器名称").setView(t).setPositiveButton("保存",(d,w)->{
        String s=t.getText().toString().trim();if(!s.isEmpty()&&s.length()<=32&&s.chars().noneMatch(Character::isISOControl)){cfg.edit().putString("name",s).apply();home();}
        else Toast.makeText(this,"请输入 1 至 32 个字符",0).show();
    }).setNegativeButton("取消",null).show();
 }
 void pair(){
    String endpoint=ReceiverService.address;
    if(endpoint.isEmpty()){leavePair(true);return;}
    Pairing state=ReceiverService.pairing(this);
    String code;
    synchronized(state){state.open();code=state.current();}
    showingPair=true;statusTitle=null;
    h.removeCallbacks(redraw);
    h.removeCallbacks(expirePair);
    TextView pin=txt(code.substring(0,3)+"  "+code.substring(3),36,true);pin.setGravity(Gravity.CENTER);
    LinearLayout page=box(false);page.setBackgroundColor(Color.WHITE);
    page.setPadding(dp(22),dp(14),dp(22),dp(12));
    LinearLayout title=box(true);
    stretch(title,txt("添加设备",23,true));
    TextView cancel=action("取消",false,v->leavePair(true));
    title.addView(cancel,dp(86),dp(44));page.addView(title);line(page);
    ScrollView scroll=new ScrollView(this);
    scroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
    scroll.setVerticalScrollBarEnabled(false);
    page.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
    LinearLayout panel=box(false);panel.setGravity(Gravity.CENTER_HORIZONTAL);panel.setPadding(0,dp(12),0,dp(12));scroll.addView(panel);
    String fp=TlsIdentity.fingerprint;
    String ip=Uri.parse(endpoint).getHost();
    if(ip!=null && fp.matches("[A-F0-9]{64}")){
        String payload=PairQR.payload(ip,fp,code);
        boolean[][] qr=new PairQR().make(payload);
        int scale=Math.max(3,Math.min(dp(215),getResources().getDisplayMetrics().widthPixels-dp(64))/41);
        Bitmap img=Bitmap.createBitmap(scale*41,scale*41,Bitmap.Config.RGB_565);
        Canvas canvas=new Canvas(img);canvas.drawColor(Color.WHITE);Paint ink=new Paint();ink.setColor(Color.BLACK);
        for(int y=0;y<33;y++)for(int x=0;x<33;x++)if(qr[y][x])
            canvas.drawRect((4+x)*scale,(4+y)*scale,(5+x)*scale,(5+y)*scale,ink);
        ImageView view=new ImageView(this);view.setImageBitmap(img);view.setContentDescription("一次性配对二维码");
        panel.addView(txt("iPhone 或 iPad · 打开 EinkSend，点右上角扫码",16,true));
        panel.addView(view);
    }
    panel.addView(txt("Mac 或手动配对 · 核对指纹后输入",15,true));panel.addView(pin);
    panel.addView(txt("两分钟内有效，离开此页即失效。",14,false));
    panel.addView(txt(fp,13,false));
    setContentView(page);
    h.postDelayed(expirePair,120100);
 }
 void devices(){
    String[] keys=clients.getAll().keySet().toArray(new String[0]),labels=new String[keys.length];
    for(int i=0;i<keys.length;i++){String s=clients.getString(keys[i],"");labels[i]=s.replace("+","")+(s.startsWith("+")?"    文件管理":"    仅传书");}
    AlertDialog.Builder b=new AlertDialog.Builder(this).setTitle("已授权设备").setNegativeButton("完成",null);
    if(keys.length==0)b.setMessage("还没有已授权设备");
    else b.setItems(labels,(a,i)->{
        String key=keys[i],s=clients.getString(key,""),name=s.replace("+","");boolean full=s.startsWith("+");
        new AlertDialog.Builder(this).setTitle(name).setMessage(full?"可以关闭文件管理，保留传书权限。":"允许这台设备查看、下载和修改共享存储中的文件，包括照片与文档。请先核对设备名称和编号。")
        .setPositiveButton(full?"改为仅传书":"允许文件管理",(d,w)->{synchronized(clients){String now=clients.getString(key,null);if(s.equals(now))clients.edit().putString(key,full?name:"+"+name).apply();else Toast.makeText(this,"设备信息已变化，请重新核对",0).show();}home();})
        .setNeutralButton("撤销授权",(d,w)->{synchronized(clients){clients.edit().remove(key).apply();}home();}).setNegativeButton("取消",null).show();
    });b.show();
 }
 void history(List<String> logs){
    new AlertDialog.Builder(this).setTitle("接收记录 · 最近 100 项").setItems(logs.isEmpty()?new String[]{"暂无记录"}:logs.toArray(new String[0]),null)
    .setNeutralButton("清空记录",(d,w)->{SharedPreferences.Editor e=cfg.edit();for(int i=0;i<100;i++)e.remove("log."+i);e.apply();home();}).setPositiveButton("完成",null).show();
 }
 DirectoryPicker picker;
 TextView statusTitle;
 String lastStatus,lastAddress;
 boolean visible;
 int lastCursor;
 void refresh(){
    if(!visible||isFinishing()||isDestroyed())return;
    if(showingPair||statusTitle==null||!Objects.equals(lastStatus,ReceiverService.status)
       ||!Objects.equals(lastAddress,ReceiverService.address)){
        home();return;
    }
    if(!ReceiverService.receiving && lastCursor!=cfg.getInt("cursor",0)){
        home();return;
    }
    if(!lastAddress.isEmpty()){
        String next=ReceiverService.receiving?"正在接收":"接收已开启";
        if(!next.contentEquals(statusTitle.getText()))statusTitle.setText(next);
    }
 }
 void home(){
    if(isFinishing()||isDestroyed())return;
    if(showingPair){
        if(!ReceiverService.pairing(this).current().isEmpty()&&!ReceiverService.address.isEmpty())return;
        leavePair(false);
    }

    lastStatus=ReceiverService.status;lastAddress=ReceiverService.address;
    boolean allowed=ReceiverService.storageAllowed(this),on=!ReceiverService.status.equals("未启动"),ready=!ReceiverService.address.isEmpty();
    ScrollView sc=new ScrollView(this);LinearLayout b=box(false);sc.setBackgroundColor(Color.WHITE);sc.addView(b);int g=dp(22);b.setPadding(g,g,g,g);
    LinearLayout top=box(true);stretch(top,txt("EinkSend",25,true));TextView name=txt(ReceiverService.name(this)+"  〉",15,false);name.setMaxWidth(getResources().getDisplayMetrics().widthPixels/2);name.setOnClickListener(v->rename());top.addView(name);b.addView(top);line(b);
    LinearLayout hero=box(true),info=box(false);hero.setMinimumHeight(dp(168));
    info.addView(statusTitle=txt(!allowed?"允许访问文件":ready?(ReceiverService.receiving?"正在接收":"接收已开启"):on?ReceiverService.status:"接收已关闭",23,true));
    info.addView(txt(!allowed?"用于保存文件和选择接收目录。新设备默认仅能传书。":ready?"熄屏暂停，亮屏联网后恢复\n连接详情  "+(details?"−":"＋"):on?"联网后自动恢复接收":"已配对的设备仍会保留",15,false));
    stretch(hero,info);ImageView art=new ImageView(this);art.setImageResource(getResources().getIdentifier("reading","drawable",getPackageName()));hero.addView(art,Math.min(dp(160),getResources().getDisplayMetrics().widthPixels/3),dp(130));b.addView(hero);
    if(ready){
        hero.setOnClickListener(v->{details=!details;home();});
        if(details){
            b.addView(txt(ReceiverService.address+"\n设备指纹  "+TlsIdentity.fingerprint,14,false));
        }
    }
    LinearLayout buttons=box(true);
    if(!allowed)stretch(buttons,action("授予文件权限并开启接收",true,v->permission()));
    else if(!on)stretch(buttons,action("开启接收",true,v->start()));
    else{
        if(ready){stretch(buttons,action("＋  添加设备",true,v->pair()));buttons.addView(new View(this),dp(12),1);}
        stretch(buttons,action("停止接收",false,v->stopService(new Intent(this,ReceiverService.class))));
    }
    b.addView(buttons);b.addView(new View(this),1,g);
    List<String> logs=new ArrayList<>();int pos=cfg.getInt("cursor",0);lastCursor=pos;
    for(int i=1;i<=100;i++){String s=cfg.getString("log."+((pos+100-i)%100),null);if(s!=null)logs.add(s);}
    row(b,"接收目录","6 类文件",v->{if(allowed){picker=new DirectoryPicker(this);picker.show();}else permission();});
    row(b,"已授权设备",clients.getAll().size()+" 台",v->devices());row(b,"接收记录",logs.size()+" 项",v->history(logs));line(b);
    if(allowed){
        StatFs fs=new StatFs(Environment.getExternalStorageDirectory().getAbsolutePath());
        b.addView(txt("内部存储    可用 "+android.text.format.Formatter.formatFileSize(this,fs.getAvailableBytes())+" / "+android.text.format.Formatter.formatFileSize(this,fs.getTotalBytes()),15,false));
        LinearLayout bar=box(true);int used=(int)(1000-1000*fs.getAvailableBytes()/fs.getTotalBytes());
        for(int n:new int[]{used,1000-used}){View v=new View(this);v.setBackgroundColor(bar.getChildCount()==0?Color.BLACK:0xffdddddd);bar.addView(v,new LinearLayout.LayoutParams(0,dp(6),n));}b.addView(bar);
        if(getResources().getConfiguration().screenHeightDp>=760&&!logs.isEmpty()){b.addView(txt("最近接收",16,true));for(int i=0;i<Math.min(2,logs.size());i++)b.addView(txt(logs.get(i),14,false));}
    }
    LinearLayout foot=box(true);
    stretch(foot,txt("EinkSend  1.0",13,false));
    b.addView(foot);setContentView(sc);
 }
 protected void onCreate(Bundle saved){super.onCreate(saved);cfg=getSharedPreferences("routing",0);clients=getSharedPreferences("clients",0);getWindow().setStatusBarColor(Color.WHITE);getWindow().setNavigationBarColor(Color.WHITE);getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);}
 final Runnable redraw=this::refresh;
 protected void onResume(){super.onResume();visible=true;ReceiverService.changed=()->{h.removeCallbacks(redraw);h.postDelayed(redraw,180);};if(grant&&ReceiverService.storageAllowed(this)){grant=false;start();}home();}
 protected void onPause(){visible=false;ReceiverService.changed=null;h.removeCallbacksAndMessages(null);leavePair(false);super.onPause();}
 @Override protected void onStop(){
    if(picker!=null){picker.close();picker=null;}
    super.onStop();
 }
}
