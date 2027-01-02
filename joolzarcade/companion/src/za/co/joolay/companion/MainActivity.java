package za.co.joolay.companion;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.DialogInterface;
import android.content.Intent;
import android.os.Bundle;
import android.widget.Button;
import android.widget.LinearLayout;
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
        final Button reload = new Button(this);
        reload.setText("Reload game menu");
        reload.setTextSize(22);
        reload.setOnClickListener(new android.view.View.OnClickListener() {
            public void onClick(android.view.View v) {
                new AlertDialog.Builder(MainActivity.this)
                        .setTitle("Reload the game menu?")
                        .setMessage("The menu reads the card's game list again. Its favourites and recently played list are cleared.")
                        .setPositiveButton("Reload", new DialogInterface.OnClickListener() {
                            public void onClick(DialogInterface d, int which) { reload(reload, text); }
                        })
                        .setNegativeButton("Cancel", null)
                        .show();
            }
        });
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.addView(reload);
        final Button wifi = button("Wi-Fi settings", new Runnable() {
            public void run() { startActivity(new Intent(android.provider.Settings.ACTION_WIFI_SETTINGS)); }
        });
        page.addView(wifi, 0);
        if (Reload.changed(this)) page.addView(button("Restore original launcher", new Runnable() {
            public void run() { confirmRestore(text); }
        }));
        page.addView(text);
        setContentView(page);
        reload.setFocusableInTouchMode(true);
        reload.requestFocus();
        text.postDelayed(new Runnable() {
            public void run() { text.append("\n\nWaiting for the Mac: " + (CompanionService.listening ? "yes" : "no")); }
        }, 1500);
    }

    private Button button(String title, final Runnable action) {
        Button b = new Button(this);
        b.setText(title);
        b.setTextSize(22);
        b.setOnClickListener(new android.view.View.OnClickListener() {
            public void onClick(android.view.View v) { action.run(); }
        });
        return b;
    }

    private void confirmRestore(final TextView text) {
        new AlertDialog.Builder(this)
                .setTitle("Restore the original launcher?")
                .setMessage("The console maker's menu is put back. This takes a few minutes; leave the console on.")
                .setPositiveButton("Restore", new DialogInterface.OnClickListener() {
                    public void onClick(DialogInterface d, int which) {
                        text.setText("Restoring the original launcher...");
                        new Thread() {
                            public void run() {
                                final String problem = Reload.restore();
                                runOnUiThread(new Runnable() {
                                    public void run() { text.setText(problem == null ? "The original launcher is back." : problem); }
                                });
                            }
                        }.start();
                    }
                })
                .setNegativeButton("Cancel", null)
                .show();
    }

    private void reload(final Button button, final TextView text) {
        button.setEnabled(false);
        new Thread() {
            public void run() {
                final String problem = Reload.run(getApplicationContext(), CompanionService.server(MainActivity.this).root());
                if (problem != null) runOnUiThread(new Runnable() {
                    public void run() { button.setEnabled(true); text.setText(problem); }
                });
            }
        }.start();
    }
}
