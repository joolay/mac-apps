package za.co.joolay.companion;

import android.app.Notification;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.net.wifi.WifiManager;
import android.os.IBinder;
import java.io.File;
import java.io.PrintWriter;
import java.net.*;
import java.util.Enumeration;

/** Keeps the card server running and announces the console on the local network every few seconds. */
public class CompanionService extends Service {
    static final File CARD = new File("/storage/sdcard1");
    static final int BEACON_PORT = 47850, SERVER_PORT = 47851;
    private boolean started;
    static volatile boolean listening;
    private WifiManager.WifiLock lock;

    public IBinder onBind(Intent intent) { return null; }

    static String version(Context c) {
        try { return c.getPackageManager().getPackageInfo(c.getPackageName(), 0).versionName; }
        catch (Exception e) { return "?"; }
    }

    static Server server(final Context c) {
        Server server = new Server(CARD, new Server.Token() {
            public String get() { return c.getSharedPreferences("pairing", MODE_PRIVATE).getString("token", ""); }
        }, new File(c.getFilesDir(), "crash.txt"), version(c));
        server.peer = new Server.Peer() {
            public void seen(String address) { c.getSharedPreferences("pairing", MODE_PRIVATE).edit().putString("mac", address).commit(); }
        };
        server.reloader = new Server.Reloader() {
            public String reload(File root) { return Reload.run(c, root); }
            public String restore() { return Reload.restore(); }
        };
        server.views = new File[] { CARD, new File("/mnt/media_rw/sdcard1") };
        return server;
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (!started) { started = true; begin(); }
        return START_STICKY;
    }

    private void begin() {
        final File crash = new File(getFilesDir(), "crash.txt");
        final Thread.UncaughtExceptionHandler next = Thread.getDefaultUncaughtExceptionHandler();
        Thread.setDefaultUncaughtExceptionHandler(new Thread.UncaughtExceptionHandler() {
            public void uncaughtException(Thread t, Throwable e) {
                try { PrintWriter w = new PrintWriter(crash); e.printStackTrace(w); w.close(); } catch (Exception ignored) { }
                if (next != null) next.uncaughtException(t, e);
            }
        });

        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), 0);
        startForeground(1, new Notification.Builder(this).setSmallIcon(android.R.drawable.stat_sys_upload_done)
                .setContentTitle("JoolzArcade companion").setContentText("Your Mac can see this console").setContentIntent(open).build());
        lock = ((WifiManager) getSystemService(WIFI_SERVICE)).createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "joolzarcade");
        lock.acquire();

        new Thread() {
            public void run() {
                // If the server ever stops, start it again.
                while (true) {
                    ServerSocket s = null;
                    try {
                        s = new ServerSocket();
                        s.setReuseAddress(true);
                        s.bind(new InetSocketAddress(SERVER_PORT));
                        listening = true;
                        server(CompanionService.this).serve(s);
                    } catch (Throwable e) { android.util.Log.e("joolzarcade", "server", e); }
                    listening = false;
                    try { if (s != null) s.close(); } catch (Exception ignored) { }
                    try { Thread.sleep(3000); } catch (InterruptedException e) { return; }
                }
            }
        }.start();
        new Thread() {
            public void run() {
                byte[] hello = ("JOOLZ1 " + SERVER_PORT).getBytes();
                while (true) {
                    try {
                        DatagramSocket s = new DatagramSocket();
                        s.setBroadcast(true);
                        Enumeration<NetworkInterface> all = NetworkInterface.getNetworkInterfaces();
                        while (all != null && all.hasMoreElements()) {
                            for (InterfaceAddress a : all.nextElement().getInterfaceAddresses()) {
                                if (a.getBroadcast() != null) s.send(new DatagramPacket(hello, hello.length, a.getBroadcast(), BEACON_PORT));
                            }
                        }
                        // Also straight to the Mac: some routers stop the Mac finding the console until the console speaks first.
                        for (String mac : getSharedPreferences("pairing", MODE_PRIVATE).getString("mac", "").split(",")) {
                            if (mac.length() == 0 || mac.equals("none")) continue;
                            try { s.send(new DatagramPacket(hello, hello.length, InetAddress.getByName(mac), BEACON_PORT)); } catch (Exception ignored) { }
                        }
                        s.close();
                    } catch (Exception ignored) { }
                    try { Thread.sleep(3000); } catch (InterruptedException e) { return; }
                }
            }
        }.start();
    }

    @Override public void onDestroy() { if (lock != null && lock.isHeld()) lock.release(); }
}
