package app.diptych.android;

import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.net.wifi.WifiManager;
import android.os.Bundle;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.ViewConfiguration;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;

import java.io.BufferedInputStream;
import java.io.DataInputStream;
import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.NetworkInterface;
import java.net.ServerSocket;
import java.net.Socket;
import java.nio.ByteBuffer;
import java.util.Collections;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

public class MainActivity extends Activity implements SurfaceHolder.Callback {
    static final int PORT = 9000;
    private static final int BG = 0xFF0F1115, CARD = 0xFF1A1D24, ACCENT = 0xFF3B82F6,
            TEXT = 0xFFF2F4F8, MUTED = 0xFF9AA3B2;

    private SharedPreferences prefs;
    private TextView status;
    private boolean streaming;
    private AtomicBoolean running;
    private volatile ServerSocket server;
    private volatile Socket client;
    private WifiManager.WifiLock wifiLock;
    /** Everything sent to the Mac goes through this one thread, so lines never mix. */
    private final ExecutorService uplink = Executors.newSingleThreadExecutor();
    private volatile int viewW, viewH;
    private View blank;
    private View logoWaiting;
    private final long[] inT = new long[256];
    private final AtomicInteger stRx = new AtomicInteger(), stDec = new AtomicInteger(),
            stDrop = new AtomicInteger(), stLatN = new AtomicInteger(), stLatMax = new AtomicInteger();
    private final AtomicLong stLatSum = new AtomicLong();

    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        prefs = getSharedPreferences("settings", MODE_PRIVATE);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        WifiManager wm = (WifiManager) getApplicationContext().getSystemService(WIFI_SERVICE);
        wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "screenshare");
        wifiLock.acquire();
        if (!applyIntent(getIntent())) {
            if (prefs.getBoolean("auto", false)) showStream(); else showHome();
        }
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        applyIntent(intent);
    }

    /** The Mac app can launch us with --es mode usb to start right away. */
    private boolean applyIntent(Intent intent) {
        String mode = intent.getStringExtra("mode");
        if (mode == null) return false;
        boolean usb = mode.equals("usb");
        if (streaming && usb == usb()) return true;
        prefs.edit().putBoolean("usb", usb).apply();
        showStream();
        return true;
    }

    private boolean usb() {
        return prefs.getBoolean("usb", true);
    }

    private void showHome() {
        streaming = false;
        wakeWithMac(false);
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(dp(32), dp(32), dp(32), dp(32));

        android.widget.ImageView logo = new android.widget.ImageView(this);
        logo.setImageResource(R.drawable.ic_launcher);
        col.addView(logo, new LinearLayout.LayoutParams(dp(96), dp(96)));
        col.addView(text("Diptych", 34, TEXT, true), spaced(16));
        col.addView(text("Use this tablet as a second display", 16, MUTED, false));

        LinearLayout modes = new LinearLayout(this);
        modes.addView(choice("USB", usb(), v -> setUsb(true)), weight());
        modes.addView(choice("Wi-Fi", !usb(), v -> setUsb(false)), weight());
        col.addView(modes, spaced(24));

        col.addView(text(usb()
                ? "Connect the cable, then press Connect in the Mac menu bar."
                : "Enter this address in the Mac app: " + ips(), 16, MUTED, false), spaced(12));

        col.addView(toggle("Start automatically when the app opens", "auto"), spaced(24));
        col.addView(toggle("Show performance statistics", "stats"), spaced(8));
        col.addView(choice("Start", true, v -> showStream()), spaced(24));

        FrameLayout center = new FrameLayout(this);
        center.addView(col, new FrameLayout.LayoutParams(dp(520),
                FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.CENTER));
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setBackground(new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                new int[] {BG, 0xFF171A2B}));
        scroll.addView(center);
        col.setAlpha(0f);
        col.animate().alpha(1f).setDuration(250);
        setContentView(scroll);
    }

    private void showStream() {
        streaming = true;
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(0xFF000000);
        SurfaceView sv = new SurfaceView(this);
        sv.getHolder().addCallback(this);
        root.addView(sv, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT));
        android.widget.ImageView logo = new android.widget.ImageView(this);
        logo.setImageResource(R.drawable.ic_launcher);
        FrameLayout.LayoutParams above = new FrameLayout.LayoutParams(dp(112), dp(112), Gravity.CENTER);
        above.bottomMargin = dp(180);
        root.addView(logo, above);
        android.view.animation.AlphaAnimation breathe = new android.view.animation.AlphaAnimation(1f, 0.35f);
        breathe.setDuration(1100);
        breathe.setRepeatMode(android.view.animation.Animation.REVERSE);
        breathe.setRepeatCount(android.view.animation.Animation.INFINITE);
        logo.startAnimation(breathe);
        logoWaiting = logo;
        status = text("", 20, TEXT, false);
        status.setGravity(Gravity.CENTER);
        root.addView(status, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT, FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER));
        blank = new View(this);
        blank.setBackgroundColor(0xFF000000);
        blank.setVisibility(View.GONE);
        root.addView(blank);
        root.setOnTouchListener(new Touch());
        setContentView(root);
        wakeWithMac(true);
    }

    /** Lets the Mac switch this screen back on, and asks the panel for its fastest refresh. */
    private void wakeWithMac(boolean on) {
        setShowWhenLocked(on);
        setTurnScreenOn(on);
        WindowManager.LayoutParams p = getWindow().getAttributes();
        p.preferredRefreshRate = on ? 120f : 0f;
        getWindow().setAttributes(p);
        if (!on) setBlank(false);
    }

    /** Black screen with the backlight at minimum while the Mac is locked or asleep. */
    private void setBlank(boolean on) {
        View b = blank;
        runOnUiThread(() -> {
            if (b != null) b.setVisibility(on ? View.VISIBLE : View.GONE);
            WindowManager.LayoutParams p = getWindow().getAttributes();
            p.screenBrightness = on ? 0f : WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE;
            getWindow().setAttributes(p);
        });
    }

    private void send(String line) {
        Socket s = client;
        if (s == null || s.isClosed()) return;
        uplink.execute(() -> {
            try {
                s.getOutputStream().write((line + "\n").getBytes("US-ASCII"));
            } catch (Exception ignored) { }
        });
    }

    private void sendSize() {
        if (viewW > 0 && viewH > 0) send("O " + viewW + " " + viewH);
    }

    /** One finger: click, drag, long press = right click. Two fingers: scroll. */
    private final class Touch implements View.OnTouchListener {
        private static final int PENDING = 0, DRAG = 1, SCROLL = 2, DONE = 3;
        private final int slop = ViewConfiguration.get(MainActivity.this).getScaledTouchSlop();
        private int state;
        private float x0, y0, lastX, lastY;
        private Runnable longPress;

        private String at(View v, float x, float y) {
            return Math.round(x / Math.max(1, v.getWidth()) * 10000) + " "
                    + Math.round(y / Math.max(1, v.getHeight()) * 10000);
        }

        @Override
        public boolean onTouch(View v, MotionEvent e) {
            float x = e.getX(), y = e.getY();
            if (e.getPointerCount() > 1) {
                x = (x + e.getX(1)) / 2;
                y = (y + e.getY(1)) / 2;
            }
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN:
                    state = PENDING;
                    x0 = x;
                    y0 = y;
                    String start = at(v, x, y);
                    longPress = () -> {
                        if (state == PENDING) {
                            state = DONE;
                            send("T R " + start);
                        }
                    };
                    v.postDelayed(longPress, ViewConfiguration.getLongPressTimeout());
                    break;
                case MotionEvent.ACTION_POINTER_DOWN:
                    v.removeCallbacks(longPress);
                    if (state == DRAG) send("T U " + at(v, lastX, lastY));
                    state = SCROLL;
                    lastX = x;
                    lastY = y;
                    break;
                case MotionEvent.ACTION_POINTER_UP:
                    state = DONE;
                    break;
                case MotionEvent.ACTION_MOVE:
                    if (state == PENDING && Math.hypot(x - x0, y - y0) > slop) {
                        v.removeCallbacks(longPress);
                        state = DRAG;
                        send("T D " + at(v, x0, y0));
                    }
                    if (state == DRAG) {
                        send("T M " + at(v, x, y));
                    } else if (state == SCROLL && e.getPointerCount() > 1) {
                        int dx = Math.round(x - lastX), dy = Math.round(y - lastY);
                        if (dx != 0 || dy != 0) send("T S " + at(v, x, y) + " " + dx + " " + dy);
                    }
                    lastX = x;
                    lastY = y;
                    break;
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    v.removeCallbacks(longPress);
                    if (state == DRAG) {
                        send("T U " + at(v, x, y));
                    } else if (state == PENDING && e.getActionMasked() == MotionEvent.ACTION_UP) {
                        send("T D " + at(v, x0, y0));
                        send("T U " + at(v, x0, y0));
                    }
                    state = DONE;
                    break;
            }
            return true;
        }
    }

    private void setUsb(boolean usb) {
        prefs.edit().putBoolean("usb", usb).apply();
        showHome();
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }

    private TextView text(String s, int size, int color, boolean bold) {
        TextView t = new TextView(this);
        t.setText(s);
        t.setTextSize(size);
        t.setTextColor(color);
        if (bold) t.setTypeface(Typeface.DEFAULT_BOLD);
        return t;
    }

    private Button choice(String label, boolean selected, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(label);
        b.setAllCaps(false);
        b.setTextSize(18);
        b.setTextColor(TEXT);
        GradientDrawable bg = new GradientDrawable();
        bg.setOrientation(GradientDrawable.Orientation.LEFT_RIGHT);
        bg.setColors(selected ? new int[] {ACCENT, 0xFF8B5CF6} : new int[] {CARD, CARD});
        bg.setCornerRadius(dp(12));
        b.setBackground(bg);
        b.setMinHeight(dp(56));
        b.setOnClickListener(l);
        return b;
    }

    private Switch toggle(String label, String key) {
        Switch s = new Switch(this);
        s.setText(label);
        s.setTextSize(16);
        s.setTextColor(TEXT);
        s.setChecked(prefs.getBoolean(key, false));
        s.setOnCheckedChangeListener((v, on) -> prefs.edit().putBoolean(key, on).apply());
        return s;
    }

    private LinearLayout.LayoutParams weight() {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0,
                LinearLayout.LayoutParams.WRAP_CONTENT, 1);
        p.setMargins(dp(4), 0, dp(4), 0);
        return p;
    }

    private LinearLayout.LayoutParams spaced(int top) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        p.topMargin = dp(top);
        return p;
    }

    /** Back leaves the stream and returns to the settings screen. */
    @Override
    public void onBackPressed() {
        if (streaming) showHome(); else super.onBackPressed();
    }

    @Override
    public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) {
            getWindow().setDecorFitsSystemWindows(false);
            WindowInsetsController c = getWindow().getInsetsController();
            if (c != null) {
                c.hide(WindowInsets.Type.systemBars());
                c.setSystemBarsBehavior(
                        WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
            }
        }
    }

    @Override
    public void surfaceCreated(SurfaceHolder h) {
        AtomicBoolean run = new AtomicBoolean(true);
        running = run;
        viewW = 0;
        Surface surface = h.getSurface();
        boolean usb = usb();
        new Thread(() -> serve(surface, usb, run), "server").start();
    }

    @Override
    public void surfaceChanged(SurfaceHolder h, int f, int w, int hh) {
        viewW = w;
        viewH = hh;
        sendSize();     // the Mac turns its display to match
    }

    @Override
    public void surfaceDestroyed(SurfaceHolder h) {
        if (running != null) running.set(false);
        try { if (server != null) server.close(); } catch (Exception ignored) { }
        try { if (client != null) client.close(); } catch (Exception ignored) { }
    }

    private void setStatus(String s) {
        TextView t = status;
        View logo = logoWaiting;
        runOnUiThread(() -> {
            t.setText(s);
            if (logo != null) {
                boolean waiting = s.startsWith("Waiting");
                if (!waiting) logo.clearAnimation();
                logo.setVisibility(waiting ? View.VISIBLE : View.GONE);
            }
        });
    }

    private String ips() {
        StringBuilder sb = new StringBuilder();
        try {
            for (NetworkInterface ni : Collections.list(NetworkInterface.getNetworkInterfaces())) {
                for (InetAddress a : Collections.list(ni.getInetAddresses())) {
                    if (a instanceof Inet4Address && a.isSiteLocalAddress()) {
                        sb.append(a.getHostAddress()).append(' ');
                    }
                }
            }
        } catch (Exception ignored) { }
        return sb.toString().trim();
    }

    private void serve(Surface surface, boolean usb, AtomicBoolean run) {
        try (ServerSocket ss = new ServerSocket()) {
            ss.setReuseAddress(true);
            // USB mode listens on loopback only, so nothing on the network can connect.
            ss.bind(usb ? new InetSocketAddress(InetAddress.getByName("127.0.0.1"), PORT)
                    : new InetSocketAddress(PORT));
            server = ss;
            while (run.get()) {
                setStatus(usb ? "Waiting for Mac (USB)" : "Waiting for Mac\n" + ips() + " : " + PORT);
                Socket sock = ss.accept();
                client = sock;
                sock.setTcpNoDelay(true);
                setStatus("");
                setBlank(false);
                sendSize();
                handle(sock, surface, run);
            }
        } catch (Exception e) {
            if (run.get()) setStatus("Server error: " + e);
        }
    }

    private static boolean hasSps(byte[] d) {
        return d.length > 4 && (d[4] & 0x1F) == 7;
    }

    private void handle(Socket s, Surface surface, AtomicBoolean run) {
        MediaCodec codec = null;
        try (Socket sock = s) {
            DataInputStream in = new DataInputStream(
                    new BufferedInputStream(sock.getInputStream(), 1 << 16));

            // The Mac streams at 3/4 of this window's pixels.
            MediaFormat fmt = MediaFormat.createVideoFormat("video/avc",
                    viewW > 0 ? viewW * 3 / 4 / 8 * 8 : 1920, viewH > 0 ? viewH * 3 / 4 / 8 * 8 : 1200);
            fmt.setInteger(MediaFormat.KEY_LOW_LATENCY, 1);
            fmt.setInteger(MediaFormat.KEY_PRIORITY, 0);
            fmt.setInteger(MediaFormat.KEY_OPERATING_RATE, 120);
            fmt.setInteger("vendor.qti-ext-dec-low-latency.enable", 1);
            codec = MediaCodec.createDecoderByType("video/avc");
            codec.configure(fmt, surface, null, 0);
            codec.start();

            final MediaCodec c = codec;
            Thread drain = new Thread(() -> {
                MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
                try {
                    while (true) {
                        int idx = c.dequeueOutputBuffer(info, 10000);
                        if (idx >= 0) {
                            int k = (int) ((info.presentationTimeUs / 16667) & 255);
                            int l = (int) ((System.nanoTime() - inT[k]) / 1_000_000);
                            stLatSum.addAndGet(l); stLatN.incrementAndGet(); stDec.incrementAndGet();
                            if (l > stLatMax.get()) stLatMax.set(l);
                            c.releaseOutputBuffer(idx, true);
                        }
                    }
                } catch (Exception ignored) { }
            }, "drain");
            drain.start();

            boolean overlay = prefs.getBoolean("stats", false);
            Thread stats = new Thread(() -> {
                try {
                    while (!sock.isClosed()) {
                        Thread.sleep(1000);
                        int n = Math.max(1, stLatN.getAndSet(0));
                        int rx = stRx.getAndSet(0), dec = stDec.getAndSet(0), drop = stDrop.getAndSet(0);
                        long avg = stLatSum.getAndSet(0) / n;
                        int max = stLatMax.getAndSet(0);
                        // One line per second back to the computer, shown in its Statistics tab.
                        send("S " + rx + " " + dec + " " + drop + " " + avg + " " + max);
                        if (overlay) setStatus("rx " + rx + " | decoded " + dec + " | dropped " + drop
                                + " | decode latency avg " + avg + " ms, max " + max + " ms");
                    }
                } catch (Exception ignored) { }
            }, "stats");
            stats.start();

            boolean gotKey = false;
            long pts = 0;
            while (run.get()) {
                int len = in.readInt();
                if (len <= 0 || len > 8_000_000) break;
                byte[] data = new byte[len];
                in.readFully(data);
                if (len == 2 && data[0] == 'C') {
                    setBlank(true);
                    continue;
                }
                stRx.incrementAndGet();
                if (!gotKey) {
                    if (!hasSps(data)) continue;
                    gotKey = true;
                }
                if (hasSps(data)) {
                    data = SpsPatcher.patchFrame(data);
                    len = data.length;
                }
                int idx = codec.dequeueInputBuffer(20000);
                if (idx < 0) { stDrop.incrementAndGet(); continue; }
                ByteBuffer buf = codec.getInputBuffer(idx);
                buf.clear();
                buf.put(data);
                pts += 16667;
                inT[(int) ((pts / 16667) & 255)] = System.nanoTime();
                codec.queueInputBuffer(idx, 0, len, pts, 0);
            }
        } catch (Exception e) {
            if (run.get()) setStatus("Connection ended");
        } finally {
            setBlank(false);
            if (codec != null) {
                try { codec.stop(); codec.release(); } catch (Exception ignored) { }
            }
        }
    }

    @Override
    protected void onDestroy() {
        uplink.shutdown();
        if (wifiLock != null && wifiLock.isHeld()) wifiLock.release();
        super.onDestroy();
    }
}
