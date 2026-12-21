package app.diptych.android;

import java.io.ByteArrayOutputStream;

/**
 * Rewrites an H.264 SPS so it carries VUI bitstream_restriction with
 * max_num_reorder_frames=0 and max_dec_frame_buffering=max_num_ref_frames.
 * Hardware decoders (Qualcomm) otherwise buffer many frames before output.
 * Technique: same idea as low-latency game-streaming clients; implemented from the H.264 spec (clause 7.3.2.1).
 */
final class SpsPatcher {
    private SpsPatcher() { }

    /** Patch every SPS NAL (type 7) inside an Annex B buffer. Other NALs are copied untouched. */
    static byte[] patchFrame(byte[] d) {
        try {
            ByteArrayOutputStream out = new ByteArrayOutputStream(d.length + 16);
            int i = 0, n = d.length;
            while (i < n) {
                int sc = startCodeLen(d, i);
                if (sc == 0) { out.write(d, i, n - i); break; }
                int s = i + sc, e = s;
                while (e < n && startCodeLen(d, e) == 0) e++;
                out.write(d, i, sc);
                if ((d[s] & 0x1F) == 7) {
                    byte[] p;
                    try { p = patchSps(d, s, e); } catch (RuntimeException ex) { p = null; }
                    if (p != null) out.write(p, 0, p.length); else out.write(d, s, e - s);
                } else {
                    out.write(d, s, e - s);
                }
                i = e;
            }
            return out.toByteArray();
        } catch (RuntimeException ex) {
            return d;
        }
    }

    private static int startCodeLen(byte[] d, int i) {
        if (i + 3 < d.length && d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 0 && d[i + 3] == 1) return 4;
        if (i + 2 < d.length && d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1) return 3;
        return 0;
    }

    /** nal = d[s..e), first byte is the NAL header. Returns new NAL bytes (with header). */
    private static byte[] patchSps(byte[] d, int s, int e) {
        byte header = d[s];
        // remove emulation prevention bytes
        ByteArrayOutputStream rb = new ByteArrayOutputStream();
        int zeros = 0;
        for (int k = s + 1; k < e; k++) {
            int b = d[k] & 0xFF;
            if (zeros >= 2 && b == 3) { zeros = 0; continue; }
            rb.write(b);
            zeros = (b == 0) ? zeros + 1 : 0;
        }
        byte[] rbsp = rb.toByteArray();
        // drop trailing zero bytes and locate the stop bit
        int len = rbsp.length;
        while (len > 0 && rbsp[len - 1] == 0) len--;
        int lastByte = rbsp[len - 1] & 0xFF;
        int tz = Integer.numberOfTrailingZeros(lastByte);
        int totalBits = len * 8 - tz - 1; // bits before the stop bit

        Bits r = new Bits(rbsp, totalBits);
        W w = new W();

        int profile = r.copy(w, 8);
        r.copy(w, 8);
        r.copy(w, 8);
        r.copyUe(w);
        if (profile == 100 || profile == 110 || profile == 122 || profile == 244 || profile == 44
                || profile == 83 || profile == 86 || profile == 118 || profile == 128
                || profile == 138 || profile == 139 || profile == 134 || profile == 135) {
            int chroma = r.copyUe(w);
            if (chroma == 3) r.copy(w, 1);
            r.copyUe(w);
            r.copyUe(w);
            r.copy(w, 1);
            if (r.copy(w, 1) == 1) {
                int cnt = (chroma != 3) ? 8 : 12;
                for (int i = 0; i < cnt; i++) {
                    if (r.copy(w, 1) == 1) {
                        int size = i < 6 ? 16 : 64, last = 8, next = 8;
                        for (int j = 0; j < size; j++) {
                            if (next != 0) {
                                int delta = r.copySe(w);
                                next = (last + delta + 256) % 256;
                            }
                            last = (next == 0) ? last : next;
                        }
                    }
                }
            }
        }
        r.copyUe(w);
        int poc = r.copyUe(w);
        if (poc == 0) {
            r.copyUe(w);
        } else if (poc == 1) {
            r.copy(w, 1);
            r.copySe(w);
            r.copySe(w);
            int c = r.copyUe(w);
            for (int i = 0; i < c; i++) r.copySe(w);
        }
        int numRef = r.copyUe(w);
        r.copy(w, 1);
        r.copyUe(w);
        r.copyUe(w);
        if (r.copy(w, 1) == 0) r.copy(w, 1);
        r.copy(w, 1);
        if (r.copy(w, 1) == 1) { r.copyUe(w); r.copyUe(w); r.copyUe(w); r.copyUe(w); }

        boolean hadVui = r.read(1) == 1;
        w.put(1, 1); // vui_parameters_present_flag
        if (hadVui) {
            if (r.copy(w, 1) == 1) { if (r.copy(w, 8) == 255) r.copy(w, 32); } // aspect ratio
            if (r.copy(w, 1) == 1) r.copy(w, 1);                              // overscan
            if (r.copy(w, 1) == 1) {                                          // video signal type
                r.copy(w, 4);
                if (r.copy(w, 1) == 1) r.copy(w, 24);
            }
            if (r.copy(w, 1) == 1) { r.copyUe(w); r.copyUe(w); }              // chroma loc
            if (r.copy(w, 1) == 1) { r.copy(w, 32); r.copy(w, 32); r.copy(w, 1); } // timing
            int nal = r.copy(w, 1);
            if (nal == 1) copyHrd(r, w);
            int vcl = r.copy(w, 1);
            if (vcl == 1) copyHrd(r, w);
            if (nal == 1 || vcl == 1) r.copy(w, 1);
            r.copy(w, 1);                                                     // pic_struct_present
            if (r.read(1) == 1) {                                             // old bitstream_restriction: skip
                r.read(1); r.readUe(); r.readUe(); r.readUe(); r.readUe(); r.readUe(); r.readUe();
            }
        } else {
            w.put(0, 1); w.put(0, 1); w.put(0, 1); w.put(0, 1); w.put(0, 1);  // aspect, overscan, signal, chroma, timing
            w.put(0, 1); w.put(0, 1);                                         // nal_hrd, vcl_hrd
            w.put(0, 1);                                                      // pic_struct_present
        }
        w.put(1, 1);       // bitstream_restriction_flag
        w.put(1, 1);       // motion_vectors_over_pic_boundaries_flag
        w.ue(2); w.ue(1);  // max_bytes_per_pic_denom, max_bits_per_mb_denom
        w.ue(16); w.ue(16);// log2_max_mv_length_horizontal / vertical
        w.ue(0);           // max_num_reorder_frames
        w.ue(Math.max(1, numRef)); // max_dec_frame_buffering
        w.put(1, 1);       // rbsp stop bit
        byte[] body = w.toBytes();

        // re-add emulation prevention
        ByteArrayOutputStream o = new ByteArrayOutputStream(body.length + 8);
        o.write(header);
        int z = 0;
        for (byte b : body) {
            int v = b & 0xFF;
            if (z >= 2 && v <= 3) { o.write(3); z = 0; }
            o.write(v);
            z = (v == 0) ? z + 1 : 0;
        }
        return o.toByteArray();
    }

    private static void copyHrd(Bits r, W w) {
        int cnt = r.copyUe(w) + 1;
        r.copy(w, 8);
        for (int i = 0; i < cnt; i++) { r.copyUe(w); r.copyUe(w); r.copy(w, 1); }
        r.copy(w, 20);
    }

    private static final class Bits {
        final byte[] b; final int end; int pos;
        Bits(byte[] b, int end) { this.b = b; this.end = end; }
        int read(int n) {
            int v = 0;
            for (int i = 0; i < n; i++) {
                if (pos >= end) throw new IllegalStateException("eof");
                v = (v << 1) | ((b[pos >> 3] >> (7 - (pos & 7))) & 1);
                pos++;
            }
            return v;
        }
        int readUe() {
            int z = 0;
            while (read(1) == 0) { if (++z > 31) throw new IllegalStateException("ue"); }
            return z == 0 ? 0 : ((1 << z) - 1 + read(z));
        }
        int copy(W w, int n) {
            int v = 0;
            for (int done = 0; done < n; ) {
                int c = Math.min(16, n - done);
                int x = read(c);
                w.put(x, c);
                v = (c == 32) ? x : (v << c) | x;
                done += c;
            }
            return v;
        }
        int copyUe(W w) { int v = readUe(); w.ue(v); return v; }
        int copySe(W w) {
            int v = readUe(); w.ue(v);
            return (v & 1) == 1 ? (v + 1) / 2 : -(v / 2);
        }
    }

    private static final class W {
        private final ByteArrayOutputStream o = new ByteArrayOutputStream();
        private int cur, n;
        void put(int v, int bits) {
            for (int i = bits - 1; i >= 0; i--) {
                cur = (cur << 1) | ((v >> i) & 1);
                if (++n == 8) { o.write(cur); cur = 0; n = 0; }
            }
        }
        void ue(int v) {
            int x = v + 1, len = 32 - Integer.numberOfLeadingZeros(x);
            put(0, len - 1);
            put(x, len);
        }
        byte[] toBytes() {
            while (n != 0) put(0, 1);
            return o.toByteArray();
        }
    }
}
