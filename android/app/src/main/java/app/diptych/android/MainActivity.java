package app.diptych.android;

import android.app.Activity;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioTimestamp;
import android.media.AudioTrack;
import android.media.MediaCodec;
import android.media.MediaFormat;
import android.net.nsd.NsdManager;
import android.net.nsd.NsdServiceInfo;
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
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Collections;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicLong;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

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
                : "PIN for the Mac app: " + pin() + "\nThe Mac finds this tablet by itself. Address if needed: "
                        + ips(), 16, MUTED, false), spaced(12));

        col.addView(toggle("Start automatically when the app opens", "auto"), spaced(24));
        col.addView(toggle("Show performance statistics", "stats"), spaced(8));
        col.addView(toggle("Show shortcut bar", "bar"), spaced(8));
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
        if (prefs.getBoolean("bar", false)) addShortcutBar(root);
        blank = new View(this);
        blank.setBackgroundColor(0xFF000000);
        blank.setVisibility(View.GONE);
        root.addView(blank);
        root.setOnTouchListener(new Touch());
        setContentView(root);
        wakeWithMac(true);
    }

    /** A few Mac keys that are hard to do by touch. The Mac accepts only these names. */
    private void addShortcutBar(FrameLayout root) {
        String[][] keys = {{"Esc", "esc"}, {"Tab", "tab"}, {"\u2318C", "copy"}, {"\u2318V", "paste"},
                {"\u2318Z", "undo"}, {"Apps", "apps"}, {"Mission", "mission"}, {"Search", "search"}};
        LinearLayout bar = new LinearLayout(this);
        for (String[] key : keys) {
            Button b = choice(key[0], false, v -> send("B " + key[1]));
            b.setTextSize(13);
            b.setMinWidth(0);
            b.setMinimumWidth(0);
            bar.addView(b, weight());
        }
        bar.setAlpha(0.75f);
        FrameLayout.LayoutParams p = new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.WRAP_CONTENT, Gravity.BOTTOM);
        p.setMargins(dp(48), 0, dp(48), dp(8));
        root.addView(bar, p);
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

        private boolean penDown;

        /** The pen wins over any finger or palm that is also on the screen. */
        private boolean pen(View v, MotionEvent e) {
            int i = 0;
            while (i < e.getPointerCount() && e.getToolType(i) != MotionEvent.TOOL_TYPE_STYLUS) i++;
            if (i == e.getPointerCount()) return false;
            v.removeCallbacks(longPress);
            if (state == DRAG) send("T U " + at(v, lastX, lastY));
            state = DONE;
            int action = e.getActionMasked();
            boolean mine = e.getActionIndex() == i;
            String kind = null;
            if (action == MotionEvent.ACTION_DOWN || (action == MotionEvent.ACTION_POINTER_DOWN && mine)) {
                penDown = true;
                kind = "D";
            } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL
                    || (action == MotionEvent.ACTION_POINTER_UP && mine)) {
                penDown = false;
                kind = "U";
            } else if (action == MotionEvent.ACTION_MOVE && penDown) {
                kind = "M";
            }
            if (kind != null) {
                send("P " + kind + " " + at(v, e.getX(i), e.getY(i)) + " "
                        + Math.round(Math.min(1f, e.getPressure(i)) * 1000));
            }
            return true;
        }

        @Override
        public boolean onTouch(View v, MotionEvent e) {
            if (pen(v, e)) return true;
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

    /** Six digits, created once. Wi-Fi connections must prove they know it. */
    private String pin() {
        String p = prefs.getString("pin", null);
        if (p == null) {
            p = String.format(java.util.Locale.ROOT, "%06d", new SecureRandom().nextInt(1_000_000));
            prefs.edit().putString("pin", p).apply();
        }
        return p;
    }

    private static String hex(byte[] bytes) {
        StringBuilder sb = new StringBuilder();
        for (byte b : bytes) sb.append(String.format(java.util.Locale.ROOT, "%02x", b & 0xFF));
        return sb.toString();
    }

    private String proof(String text) throws Exception {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(pin().getBytes("US-ASCII"), "HmacSHA256"));
        return hex(mac.doFinal(text.getBytes("US-ASCII")));
    }

    /** Both sides prove they know the PIN without sending it. The stream itself is not encrypted. */
    private boolean authenticate(Socket sock) {
        try {
            byte[] random = new byte[16];
            new SecureRandom().nextBytes(random);
            String nonce = hex(random);
            sock.setSoTimeout(5000);
            sock.getOutputStream().write(("A " + nonce + "\n").getBytes("US-ASCII"));
            // Unbuffered on purpose: nothing after this packet may be consumed here.
            DataInputStream in = new DataInputStream(sock.getInputStream());
            if (in.readInt() != 97) return false;
            byte[] body = new byte[97];
            in.readFully(body);
            if (body[0] != 'H') return false;
            String theirs = new String(body, 1, 32, "US-ASCII");
            byte[] given = new String(body, 33, 64, "US-ASCII").getBytes("US-ASCII");
            if (!MessageDigest.isEqual(given, proof("mac" + nonce + theirs).getBytes("US-ASCII"))) return false;
            sock.getOutputStream().write(("K " + proof("tab" + theirs + nonce) + "\n").getBytes("US-ASCII"));
            sock.setSoTimeout(0);
            return true;
        } catch (Exception e) {
            return false;
        }
    }

    /** Announces the tablet on the network so the Mac can find it. */
    private NsdManager.RegistrationListener announce() {
        NsdServiceInfo info = new NsdServiceInfo();
        info.setServiceName("Diptych");
        info.setServiceType("_diptych._tcp");
        info.setPort(PORT);
        NsdManager.RegistrationListener listener = new NsdManager.RegistrationListener() {
            @Override public void onServiceRegistered(NsdServiceInfo s) { }
            @Override public void onRegistrationFailed(NsdServiceInfo s, int code) { }
            @Override public void onServiceUnregistered(NsdServiceInfo s) { }
            @Override public void onUnregistrationFailed(NsdServiceInfo s, int code) { }
        };
        ((NsdManager) getSystemService(NSD_SERVICE)).registerService(info, NsdManager.PROTOCOL_DNS_SD, listener);
        return listener;
    }

    private void serve(Surface surface, boolean usb, AtomicBoolean run) {
        NsdManager.RegistrationListener announced = null;
        try (ServerSocket ss = new ServerSocket()) {
            ss.setReuseAddress(true);
            // USB mode listens on loopback only, so nothing on the network can connect.
            ss.bind(usb ? new InetSocketAddress(InetAddress.getByName("127.0.0.1"), PORT)
                    : new InetSocketAddress(PORT));
            server = ss;
            if (!usb) announced = announce();
            while (run.get()) {
                setStatus(usb ? "Waiting for Mac (USB)" : "Waiting for Mac\nPIN " + pin() + "\n" + ips());
                Socket sock = ss.accept();
                sock.setTcpNoDelay(true);
                if (!usb && !authenticate(sock)) {
                    sock.close();
                    Thread.sleep(2000);     // slows down PIN guessing
                    continue;
                }
                client = sock;
                setStatus("");
                setBlank(false);
                sendSize();
                handle(sock, surface, run);
            }
        } catch (Exception e) {
            if (run.get()) setStatus("Server error: " + e);
        } finally {
            if (announced != null) {
                try {
                    ((NsdManager) getSystemService(NSD_SERVICE)).unregisterService(announced);
                } catch (Exception ignored) { }
            }
        }
    }

    /** Plays 48 kHz stereo PCM on its own thread and never lets more than a little of it pile up. */
    private static final class Player extends Thread {
        private static final int START = 1920;       // frames: 40 ms before playback begins
        private static final int HEADROOM = 2880;    // frames: 60 ms of slack, so the delay stays nearly constant
        private final ArrayBlockingQueue<byte[]> queue = new ArrayBlockingQueue<>(4);
        static volatile int latencyMs = -1;          // until new sound is heard, for the Mac

        /** Drops the oldest packet when behind, to keep the delay short. */
        void add(byte[] packet) {
            while (!queue.offer(packet)) queue.poll();
        }

        @Override
        public void run() {
            AudioTrack track = null;
            try {
                android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_URGENT_AUDIO);
                int min = AudioTrack.getMinBufferSize(48000, AudioFormat.CHANNEL_OUT_STEREO,
                        AudioFormat.ENCODING_PCM_16BIT);
                track = new AudioTrack.Builder()
                        .setAudioAttributes(new AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_MEDIA).build())
                        .setAudioFormat(new AudioFormat.Builder().setSampleRate(48000)
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setChannelMask(AudioFormat.CHANNEL_OUT_STEREO).build())
                        .setBufferSizeInBytes(Math.max(min * 2, 28800))     // room, not delay
                        .setPerformanceMode(AudioTrack.PERFORMANCE_MODE_LOW_LATENCY)
                        .build();
                // Without this, playback waits until the whole buffer is full.
                int start = track.getBufferSizeInFrames();
                if (android.os.Build.VERSION.SDK_INT >= 31) {
                    track.setStartThresholdInFrames(START);
                    start = START;
                }
                track.play();
                long written = 0;
                AudioTimestamp stamp = new AudioTimestamp();
                while (!isInterrupted()) {
                    byte[] p = queue.take();
                    long backlog = written - (track.getPlaybackHeadPosition() & 0xFFFFFFFFL);
                    if (backlog > start + HEADROOM) continue;    // too late: skip, do not fall behind
                    // The timestamp says what has really left the speaker, mixer and hardware included.
                    if (track.getTimestamp(stamp)) {
                        long heard = stamp.framePosition + (System.nanoTime() - stamp.nanoTime) * 48 / 1_000_000;
                        long ms = (written - heard) / 48;
                        if (ms > 0 && ms < 600) latencyMs = (int) ms;
                    }
                    int bytes = track.write(p, 1, (p.length - 1) & ~3);     // byte 0 is the marker
                    if (bytes < 0) break;
                    written += bytes / 4;
                }
            } catch (Exception ignored) {
            } finally {
                latencyMs = -1;
                if (track != null) track.release();
            }
        }
    }

    private static boolean hasSps(byte[] d) {
        return d.length > 4 && (d[4] & 0x1F) == 7;
    }

    private void handle(Socket s, Surface surface, AtomicBoolean run) {
        MediaCodec codec = null;
        Player player = null;
        try (Socket sock = s) {
            DataInputStream in = new DataInputStream(
                    new BufferedInputStream(sock.getInputStream(), 1 << 16));

            // The Mac streams at up to this window's own pixels.
            MediaFormat fmt = MediaFormat.createVideoFormat("video/avc",
                    viewW > 0 ? viewW / 8 * 8 : 2560, viewH > 0 ? viewH / 8 * 8 : 1600);
            fmt.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 4 << 20);    // large sharp keyframes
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
                        if (Player.latencyMs >= 0) send("L " + Player.latencyMs);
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
                if (len > 1 && data[0] == 'a') {
                    if (player == null) {
                        player = new Player();
                        player.start();
                    }
                    player.add(data);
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
            if (player != null) player.interrupt();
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
