package id.equinox.tune;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.widget.Toast;

/** am broadcast -n id.equinox.tune/.ToastReceiver -a id.equinox.tune.TOAST --es text "..." */
public class ToastReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context context, Intent intent) {
        String text = intent.getStringExtra("text");
        if (text == null || text.isEmpty()) return;
        if (text.length() > 120) text = text.substring(0, 120);
        Toast.makeText(context.getApplicationContext(), text, Toast.LENGTH_SHORT).show();
    }
}
