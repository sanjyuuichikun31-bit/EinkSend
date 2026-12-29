package local.einksend.preview;

import android.app.*;
import android.content.*;
import android.net.*;
import android.net.nsd.*;
import android.os.*;
import java.net.*;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.*;

public class ReceiverService extends Service {
    static volatile Runnable changed;
    static volatile boolean receiving;
    static int active;
    static final Handler main=new Handler(Looper.getMainLooper());
    static final Runnable idle=()->{receiving=false;emit();};
    static void emit(){Runnable r=changed;if(r!=null)r.run();}
    static String name(Context c){return c.getSharedPreferences("routing",0).getString("name",Build.MODEL);}
    static final int PORT=8788;
    static volatile String status="未启动";
    static volatile String address="";
    private volatile ScheduledThreadPoolExecutor worker;
    private final AtomicBoolean queued=new AtomicBoolean();
    private boolean watching;
    private ScheduledFuture<?> retryStart,retryAdvertise;
    private int startFailures;
    private final java.util.List<LanServer> finishing=new java.util.ArrayList<>();
    private final BroadcastReceiver display=new BroadcastReceiver(){
        @Override public void onReceive(Context c,Intent intent){update();}
    };
    private LanServer server;

    private InetAddress bound;
    private Network boundNetwork,selectedNetwork;
    static LanServer.Routes folders(Context c){
        SharedPreferences settings=c.getSharedPreferences("routing",MODE_PRIVATE);
        if(!settings.getBoolean("v3",false)){
            SharedPreferences.Editor e=settings.edit().putBoolean("v3",true);
            for(LanServer.Category type:LanServer.Category.values())
                if(type.initial.endsWith("/EinkSend")&&settings.getString(type.key,"").equals(type.initial.replace("EinkSend","EinkMate")))e.remove(type.key);
            e.apply();
        }
        return new LanServer.Routes(){
            public void working(boolean start){
                synchronized(ReceiverService.class){
                    if(start){active++;main.removeCallbacks(idle);if(!receiving){receiving=true;emit();}}
                    else if(--active==0)main.postDelayed(idle,1200);
                }
            }
            public String device(){return name(c);}
            public String receipt(String id){return settings.getString("receipt."+id,null);}
            public void record(String id,String response,String path,long size,String client){
                synchronized(ReceiverService.class){
                    int i=settings.getInt("cursor",0);
                    SharedPreferences.Editor e=settings.edit().remove("receipt."+settings.getString("id."+i,""));
                    if(!id.isEmpty())e.putString("receipt."+id,response);
                    String stamp=new java.text.SimpleDateFormat("MM-dd HH:mm",java.util.Locale.CHINA).format(new java.util.Date());
                    e.putString("id."+i,id).putString("log."+i,path+"\n"+stamp+"    "+client+"    "+android.text.format.Formatter.formatFileSize(c,size)).putInt("cursor",(i+1)%100).commit();
                }
                emit();
            }
            public String get(LanServer.Category c){return settings.getString(c.key,c.initial);}
            public boolean save(LanServer.Category c,String path){return settings.edit().putString(c.key,path).commit();}
        };
    }
    static Pairing auth;
    static synchronized Pairing pairing(Context c){
        if(auth==null){
            SharedPreferences prefs=c.getApplicationContext().getSharedPreferences("clients",MODE_PRIVATE);
            auth=new Pairing(new Pairing.Store(){
                public String label(String h){return prefs.getString(h,"").replace("+","");}
                public boolean manager(String h){return prefs.getString(h,"").startsWith("+");}
                public boolean contains(String h){return prefs.contains(h);}
                public void ended(){main.post(ReceiverService::emit);}
                public boolean save(String h,String name){boolean ok=prefs.edit().putString(h,name).commit();return ok;}
            });
        }
        return auth;
    }
    private NsdManager.RegistrationListener listener;
    private synchronized void retry(NsdManager.RegistrationListener who){
        if(worker!=null&&listener==who&&server!=null){
            listener=null;
            if(retryAdvertise!=null)retryAdvertise.cancel(false);
            retryAdvertise=worker.schedule(()->{
                synchronized(this){retryAdvertise=null;tick();}
            },Math.min(120,6 << Math.min(5,adFailures++)),TimeUnit.SECONDS);
        }
    }
    private int adFailures;
    private void advertise(){
        NsdServiceInfo info=new NsdServiceInfo();
        info.setServiceType("_einksend._tcp.");
        info.setServiceName("EinkSend-"+TlsIdentity.fingerprint.substring(0,6));
        info.setPort(PORT);
        listener=new NsdManager.RegistrationListener(){
            public void onRegistrationFailed(NsdServiceInfo i,int code){retry(this);}
            public void onUnregistrationFailed(NsdServiceInfo i,int code){}
            public void onServiceRegistered(NsdServiceInfo i){synchronized(ReceiverService.this){if(listener==this)adFailures=0;}}
            public void onServiceUnregistered(NsdServiceInfo i){}
        };
        try{getSystemService(NsdManager.class).registerService(info,NsdManager.PROTOCOL_DNS_SD,listener);}
        catch(RuntimeException ignored){retry(listener);}
    }
    private void reset(boolean graceful){
        adFailures=0;
        if(retryStart!=null){retryStart.cancel(false);retryStart=null;}
        if(retryAdvertise!=null){retryAdvertise.cancel(false);retryAdvertise=null;}

        boundNetwork=null;
        if(listener!=null)try{getSystemService(NsdManager.class).unregisterService(listener);}catch(RuntimeException ignored){}
        listener=null;
        if(server!=null){
            if(graceful){server.drain();if(!server.drained())finishing.add(server);}
            else server.close();
        }
        finishing.removeIf(LanServer::drained);
        if(!graceful){for(LanServer previous:finishing)previous.close();finishing.clear();}
        server=null;bound=null;address="";pairing(this).close();
    }
    private final ConnectivityManager.NetworkCallback callback=new ConnectivityManager.NetworkCallback(){
        public void onAvailable(Network n){networkUpdate();}
        public void onLost(Network n){update();}
        public void onLinkPropertiesChanged(Network n,LinkProperties l){networkUpdate();}
    };
    private final AtomicBoolean networkQueued=new AtomicBoolean();
    private void networkUpdate(){

        ScheduledThreadPoolExecutor w=worker;
        if(w==null||!networkQueued.compareAndSet(false,true))return;
        try{w.schedule(()->{networkQueued.set(false);if(!queued.get())tick();},450,TimeUnit.MILLISECONDS);}
        catch(RejectedExecutionException ex){networkQueued.set(false);}
    }
    private void update(){
        ScheduledThreadPoolExecutor w=worker;
        if(w==null||!queued.compareAndSet(false,true))return;
        try{w.execute(()->{queued.set(false);tick();});}catch(RejectedExecutionException ignored){queued.set(false);}
    }
    private void watch(boolean enable){
        if(watching==enable)return;
        ConnectivityManager cm=getSystemService(ConnectivityManager.class);
        if(enable)cm.registerNetworkCallback(new NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),callback);
        else try{cm.unregisterNetworkCallback(callback);}catch(RuntimeException ignored){}
        watching=enable;
    }
    static boolean storageAllowed(Context c){return Build.VERSION.SDK_INT>=30?Environment.isExternalStorageManager():c.checkSelfPermission(android.Manifest.permission.WRITE_EXTERNAL_STORAGE)==android.content.pm.PackageManager.PERMISSION_GRANTED;}
    private InetAddress wifiAddress() {
        selectedNetwork=null;
        ConnectivityManager cm=(ConnectivityManager)getSystemService(CONNECTIVITY_SERVICE);
        for(Network n:cm.getAllNetworks()){
            NetworkCapabilities caps=cm.getNetworkCapabilities(n);if(caps==null||!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI))continue;
            LinkProperties lp=cm.getLinkProperties(n);if(lp==null)continue;
            for(LinkAddress a:lp.getLinkAddresses()) if(a.getAddress() instanceof Inet4Address&&a.getAddress().isSiteLocalAddress()){selectedNetwork=n;return a.getAddress();}
        }
        return null;
    }
    private synchronized void tick(){
        if(worker==null)return;

        String was=status,oldAddress=address;
        try {
            boolean awake=getSystemService(PowerManager.class).isInteractive();
            watch(awake);
            boolean allowed=awake&&storageAllowed(this);
            InetAddress ip=allowed?wifiAddress():null;
            ReceivePolicy.Mode mode=ReceivePolicy.mode(worker!=null,awake,allowed,ip!=null);
            if(mode!=ReceivePolicy.Mode.LISTEN){

                reset(mode==ReceivePolicy.Mode.SLEEP);
                status=mode==ReceivePolicy.Mode.SLEEP?"熄屏已暂停":mode==ReceivePolicy.Mode.PERMISSION?"需要存储权限":"等待 Wi-Fi";
                return;
            }
            finishing.removeIf(LanServer::drained);
            if(server!=null&&(!ip.equals(bound)||!selectedNetwork.equals(boundNetwork)||!server.healthy()))reset(false);
            if(server==null){
                LanServer.tlsStatus="";
                server=new LanServer(ip,PORT,Environment.getExternalStorageDirectory(),pairing(this),folders(this),TlsIdentity.load());
                bound=ip;boundNetwork=selectedNetwork;startFailures=0;
            }
            if(retryStart!=null){retryStart.cancel(false);retryStart=null;}
            if(listener==null&&(retryAdvertise==null||retryAdvertise.isDone()))advertise();

            address="https://"+ip.getHostAddress()+":"+PORT;status="接收服务已启动";
        } catch(Exception e){
            reset(false);status="启动失败 · "+e.getClass().getSimpleName();
            if(getSystemService(PowerManager.class).isInteractive())retryStart=worker.schedule(this::tick,Math.min(120,10 << Math.min(4,startFailures++)),TimeUnit.SECONDS);
        }finally{
            if(!was.equals(status)||!oldAddress.equals(address))emit();
        }
    }
    @Override public int onStartCommand(Intent intent,int flags,int id){
        NotificationManager nm=(NotificationManager)getSystemService(NOTIFICATION_SERVICE);
        nm.createNotificationChannel(new NotificationChannel("receiver","电纸书接收服务",NotificationManager.IMPORTANCE_LOW));
        PendingIntent pi=PendingIntent.getActivity(this,0,new Intent(this,MainActivity.class),PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
        startForeground(71,new Notification.Builder(this,"receiver").setSmallIcon(android.R.drawable.ic_menu_save).setContentTitle("EinkSend").setContentText("亮屏联网时接收，熄屏暂停").setContentIntent(pi).setOngoing(true).build());
        if(worker==null){
            worker=new ScheduledThreadPoolExecutor(1,r->new Thread(()->{
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_BACKGROUND);
                r.run();
            },"EinkSend-state"));
            worker.setRemoveOnCancelPolicy(true);
            worker.setExecuteExistingDelayedTasksAfterShutdownPolicy(false);
            IntentFilter events=new IntentFilter(Intent.ACTION_SCREEN_OFF);
            events.addAction(Intent.ACTION_SCREEN_ON);
            if(Build.VERSION.SDK_INT>=33)registerReceiver(display,events,Context.RECEIVER_NOT_EXPORTED);
            else registerReceiver(display,events);
        }
        update();
        return START_STICKY;
    }
    @Override public synchronized void onDestroy(){
        ScheduledThreadPoolExecutor w=worker;
        worker=null;
        if(w!=null){
            unregisterReceiver(display);
            watch(false);
            w.shutdownNow();
        }
        reset(false);status="未启动";emit();super.onDestroy();
    }
    @Override public IBinder onBind(Intent intent){return null;}
}
