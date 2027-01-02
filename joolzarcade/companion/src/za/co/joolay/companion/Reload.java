package za.co.joolay.companion;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import java.io.*;

/** Makes the console's menu forget its copy of the game list and read the card again. */
class Reload {
    static final String MENU = "com.xugame.gameconsoleMenu";

    static File flag(File root) { return new File(root, "gameconsole.db.state"); }

    /** Returns null when the menu has been restarted, otherwise what went wrong. */
    static synchronized String run(Context c, File root) {
        try {
            if (!new File(root, "gameconsole.db").exists()) return "There is no game list on the card.";
            // The menu reads the card when this marker is there, and deletes it when it opens.
            new FileOutputStream(flag(root)).close();
            Process p = new ProcessBuilder("pm", "clear", MENU).redirectErrorStream(true).start();
            BufferedReader in = new BufferedReader(new InputStreamReader(p.getInputStream()));
            StringBuilder out = new StringBuilder();
            for (String line; (line = in.readLine()) != null; ) out.append(line).append(' ');
            p.waitFor();
            if (!out.toString().contains("Success")) return "The console refused to reset its menu: " + out.toString().trim();
            Intent menu = new Intent().setComponent(new ComponentName(MENU, "com.xugame.gameconsole.activity.CheckActivity"));
            menu.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
            c.startActivity(menu);
            return null;
        } catch (Exception e) {
            return "Couldn't reload the menu: " + e.getMessage();
        }
    }
}
