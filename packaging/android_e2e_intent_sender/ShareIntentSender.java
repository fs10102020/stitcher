package com.stitcher.e2esender;

import android.app.Activity;
import android.content.ClipData;
import android.content.Intent;
import android.net.Uri;
import android.os.Bundle;
import java.util.ArrayList;

/** Sends real OS share intents whose URI-array extras cannot be expressed by `am start`. */
public final class ShareIntentSender extends Activity {
  @Override
  public void onCreate(Bundle state) {
    super.onCreate(state);
    ArrayList<String> rawUris = getIntent().getStringArrayListExtra("uris");
    if (rawUris == null || rawUris.isEmpty()) {
      finish();
      return;
    }
    ArrayList<Uri> uris = new ArrayList<>();
    for (String raw : rawUris) uris.add(Uri.parse(raw));

    Intent send = new Intent(
        uris.size() == 1 ? Intent.ACTION_SEND : Intent.ACTION_SEND_MULTIPLE);
    send.setType("image/png");
    send.setClassName("com.stitcher.stitcher", "com.stitcher.stitcher.MainActivity");
    send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
    ClipData clip = ClipData.newUri(getContentResolver(), "Stitcher e2e share", uris.get(0));
    for (int index = 1; index < uris.size(); index++) {
      clip.addItem(new ClipData.Item(uris.get(index)));
    }
    send.setClipData(clip);
    if (uris.size() == 1) {
      send.putExtra(Intent.EXTRA_STREAM, uris.get(0));
    } else {
      send.putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris);
    }
    startActivity(send);
    finish();
  }
}
