package za.co.joolay.companion;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import java.io.*;

/** Makes the console's menu forget its copy of the game list and read the card again. */
class Reload {
    static final String MENU = "com.xugame.gameconsoleMenu";

    /** The console maker's menu. An installed update sits on top of it; this file is never changed. */
    static final String FACTORY = "/system/vendor/operator/app/GameCenter_Launcher.apk";

    /** True when a changed menu is installed over the maker's one. */
    static boolean changed(Context c) {
        try { return c.getPackageManager().getApplicationInfo(MENU, 0).sourceDir.startsWith("/data/"); }
        catch (Exception e) { return false; }
    }

    /** Puts the maker's menu back. Returns null on success, otherwise what went wrong. */
    static synchronized String restore() {
        try {
            if (!new File(FACTORY).exists()) return "The original menu isn't where it was expected.";
            String out = command("pm", "install", "-r", "-d", FACTORY);
            return out.contains("Success") ? null : "The console wouldn't put the original back: " + out;
        } catch (Exception e) {
            return "Couldn't restore the menu: " + e.getMessage();
        }
    }

    private static String command(String... words) throws IOException, InterruptedException {
        Process p = new ProcessBuilder(words).redirectErrorStream(true).start();
        BufferedReader in = new BufferedReader(new InputStreamReader(p.getInputStream()));
        StringBuilder out = new StringBuilder();
        for (String line; (line = in.readLine()) != null; ) out.append(line).append(' ');
        p.waitFor();
        return out.toString().trim();
    }

    static File flag(File root) { return new File(root, "gameconsole.db.state"); }

    /** Returns null when the menu has been restarted, otherwise what went wrong. */
    static synchronized String run(Context c, File root) {
        try {
            if (!new File(root, "gameconsole.db").exists()) return "There is no game list on the card.";
            // The menu reads the card when this marker is there, and deletes it when it opens.
            new FileOutputStream(flag(root)).close();
            String out = command("pm", "clear", MENU);
            if (!out.contains("Success")) return "The console refused to reset its menu: " + out;
            Intent menu = new Intent().setComponent(new ComponentName(MENU, "com.xugame.gameconsole.activity.CheckActivity"));
            menu.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            c.startActivity(menu);
            return null;
        } catch (Exception e) {
            return "Couldn't reload the menu: " + e.getMessage();
        }
    }
}
