package za.co.joolay.companion;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.widget.TextView;

/** Opened once by the Mac to pair and start the companion. */
public class MainActivity extends Activity {
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        String token = getIntent().getStringExtra("token");
        if (token != null) getSharedPreferences("pairing", MODE_PRIVATE).edit().putString("token", token).commit();
        String mac = getIntent().getStringExtra("mac");
        if (mac != null) getSharedPreferences("pairing", MODE_PRIVATE).edit().putString("mac", mac).commit();
        startService(new Intent(this, CompanionService.class));
        final TextView text = new TextView(this);
        text.setTextSize(20);
        text.setPadding(30, 30, 30, 30);
        text.setText("JoolzArcade companion is running.\n\nCard can be written over Wi-Fi: "
                + (CompanionService.server(this).writable() ? "yes" : "no")
                + "\n\nIt starts by itself with the console. Press back to leave.");
        setContentView(text);
        text.postDelayed(new Runnable() {
            public void run() { text.append("\n\nWaiting for the Mac: " + (CompanionService.listening ? "yes" : "no")); }
        }, 1500);
    }
}
