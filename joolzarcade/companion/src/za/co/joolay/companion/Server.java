package za.co.joolay.companion;

import java.io.*;
import java.net.*;
import java.security.SecureRandom;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * Serves the console's card to the paired Mac. Plain Java, so the build can test it without a console.
 * Each connection: server sends "JA1 nonce", the client sends "CMD hexPath length signature" and any body,
 * the server answers "OK length" and bytes, or "ERR reason". The signature proves the client knows the pairing code.
 */
public class Server {
    public interface Token { String get(); }

    private final File root, crashFile;
    private final Token token;
    private final String version;
    private final SecureRandom random = new SecureRandom();

    public Server(File root, Token token, File crashFile, String version) {
        this.root = root; this.token = token; this.crashFile = crashFile; this.version = version;
    }

    /** Other paths to the same card. The first that can be written is used; Android 4.4 has two views of it. */
    public File[] views;

    /** Told the address of a Mac that has proved it knows the pairing code. */
    public interface Peer { void seen(String address); }
    public Peer peer;

    /** Restarts the console's menu. Returns null on success, otherwise what went wrong. */
    public interface Reloader { String reload(File root); String restore(); }
    public Reloader reloader;

    public File root() {
        if (views != null) for (File f : views) if (new File(f, "gameconsole.db").canWrite()) return f;
        return root;
    }

    public void serve(ServerSocket server) throws IOException {
        while (!server.isClosed()) {
            final Socket s = server.accept();
            new Thread() {
                public void run() {
                    try { handle(s); } catch (Exception ignored) { }
                    try { s.close(); } catch (IOException ignored) { }
                }
            }.start();
        }
    }

    public boolean writable() {
        File probe = new File(root(), ".joolzarcade-test");
        try {
            new FileOutputStream(probe).close();
            return probe.delete();
        } catch (IOException e) { return false; }
    }

    private static String hex(byte[] b) {
        StringBuilder s = new StringBuilder();
        for (byte x : b) s.append(String.format("%02x", x & 255));
        return s.toString();
    }

    private static String unhex(String h) throws IOException {
        byte[] b = new byte[h.length() / 2];
        for (int i = 0; i < b.length; i++) b[i] = (byte) Integer.parseInt(h.substring(i * 2, i * 2 + 2), 16);
        return new String(b, "UTF-8");
    }

    private static String line(InputStream in) throws IOException {
        StringBuilder s = new StringBuilder();
        for (int c = in.read(); c != '\n'; c = in.read()) {
            if (c < 0 || s.length() > 8000) throw new IOException("bad request");
            s.append((char) c);
        }
        return s.toString();
    }

    private static void transfer(InputStream in, OutputStream out, long length) throws IOException {
        byte[] buf = new byte[65536];
        while (length > 0) {
            int n = in.read(buf, 0, (int) Math.min(buf.length, length));
            if (n < 0) throw new IOException("connection lost");
            if (out != null) out.write(buf, 0, n);
            length -= n;
        }
    }

    /** A path on the card. Anything that would step outside the card is refused. */
    private File file(String rel) throws IOException {
        if (rel.startsWith("/")) throw new IOException("bad path");
        for (String part : rel.split("/")) if (part.equals("..")) throw new IOException("bad path");
        return new File(root(), rel);
    }

    private static void reply(OutputStream out, byte[] body) throws IOException {
        out.write(("OK " + body.length + "\n").getBytes("UTF-8"));
        out.write(body);
        out.flush();
    }

    private void handle(Socket s) throws Exception {
        s.setSoTimeout(60000);
        InputStream in = new BufferedInputStream(s.getInputStream());
        OutputStream out = new BufferedOutputStream(s.getOutputStream());
        byte[] nonceBytes = new byte[16];
        random.nextBytes(nonceBytes);
        String nonce = hex(nonceBytes);
        out.write(("JA1 " + nonce + "\n").getBytes("UTF-8"));
        out.flush();

        String[] f = line(in).split(" ");
        String code = token.get();
        if (f.length != 4 || code.length() < 16) { out.write("ERR not paired\n".getBytes("UTF-8")); out.flush(); return; }
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(code.getBytes("UTF-8"), "HmacSHA256"));
        String expected = hex(mac.doFinal((nonce + "\n" + f[0] + " " + f[1] + " " + f[2]).getBytes("UTF-8")));
        if (!expected.equals(f[3])) { out.write("ERR wrong pairing code\n".getBytes("UTF-8")); out.flush(); return; }

        if (peer != null) peer.seen(s.getInetAddress().getHostAddress());

        long length = Long.parseLong(f[2]);
        try {
            String cmd = f[0], rel = f[1].equals("-") ? "" : unhex(f[1]);
            if (cmd.equals("INFO")) {
                reply(out, ("version=" + version + ";writable=" + (writable() ? "yes" : "no")).getBytes("UTF-8"));
            } else if (cmd.equals("EXISTS")) {
                reply(out, (file(rel).exists() ? "YES" : "NO").getBytes("UTF-8"));
            } else if (cmd.equals("GET")) {
                File source = file(rel);
                long size = source.length();
                InputStream data = new FileInputStream(source);
                try {
                    out.write(("OK " + size + "\n").getBytes("UTF-8"));
                    transfer(data, out, size);
                    out.flush();
                } finally { data.close(); }
            } else if (cmd.equals("PUT")) {
                File dest = file(rel), temp = new File(dest.getPath() + ".new");
                dest.getParentFile().mkdirs();
                OutputStream data = new FileOutputStream(temp);
                try { transfer(in, data, length); } finally { data.close(); }
                if (temp.length() != length || !(temp.renameTo(dest) || (dest.delete() && temp.renameTo(dest)))) {
                    temp.delete();
                    throw new IOException("couldn't save the file");
                }
                reply(out, new byte[0]);
            } else if (cmd.equals("DELETE")) {
                if (!file(rel).delete()) throw new IOException("couldn't remove the file");
                reply(out, new byte[0]);
            } else if (cmd.equals("RELOAD") && reloader != null) {
                String problem = reloader.reload(root());
                if (problem != null) throw new IOException(problem);
                reply(out, new byte[0]);
            } else if (cmd.equals("RESTORE") && reloader != null) {
                String problem = reloader.restore();
                if (problem != null) throw new IOException(problem);
                reply(out, new byte[0]);
            } else if (cmd.equals("CRASH")) {
                ByteArrayOutputStream text = new ByteArrayOutputStream();
                if (crashFile.exists()) {
                    InputStream data = new FileInputStream(crashFile);
                    try { transfer(data, text, crashFile.length()); } finally { data.close(); }
                    crashFile.delete();
                }
                reply(out, text.toByteArray());
            } else {
                throw new IOException("unknown request");
            }
        } catch (IOException e) {
            // Take in whatever is still being sent, so that the Mac gets to read the reason.
            try { s.setSoTimeout(2000); byte[] rest = new byte[65536]; while (length > 0 && in.read(rest) >= 0) { } } catch (IOException ignored) { }
            out.write(("ERR " + String.valueOf(e.getMessage()).replace('\n', ' ') + "\n").getBytes("UTF-8"));
            out.flush();
        }
    }
}
