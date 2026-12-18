package com.nightmare.fastshare;

import android.annotation.SuppressLint;
import android.content.ClipboardManager;
import android.content.ClipData;
import android.content.Context;
import android.content.Intent;
import android.database.Cursor;
import android.graphics.PixelFormat;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Parcelable;
import android.os.PowerManager;
import android.provider.OpenableColumns;
import android.util.Log;
import android.view.DragEvent;
import android.view.View;
import android.view.Window;
import android.view.WindowManager;
import android.webkit.MimeTypeMap;
import androidx.annotation.NonNull;
import androidx.core.view.WindowCompat;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.android.FlutterSurfaceView;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.platform.PlatformPlugin;

public class MainActivity extends FlutterActivity {
    MethodChannel channel;
    PowerManager.WakeLock wakeLock = null;
    static String TAG = "Nightmare";

    /** 分享进来、还没交给 Dart 的内容，见 deliverShare。只在主线程读写 */
    private final List<Map<String, Object>> pendingShares = new ArrayList<>();
    /** Dart 已经来取过分享（见 configureFlutterEngine），之后的分享直接交过去 */
    private boolean dartReady = false;
    /** 复制分享进来的文件。视频之类的大文件要复制好一会儿，不能放在主线程；一次处理一个分享，保持先后顺序 */
    private final ExecutorService shareExecutor = Executors.newSingleThreadExecutor();

    public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        Log.d(TAG, "申请wakelock");
        FlutterEngine engine = new FlutterEngine(this);
// Aligns the Flutter view vertically with the window.
        WindowCompat.setDecorFitsSystemWindows(getWindow(), false);

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Disable the Android splash screen fade out animation to avoid
            // a flicker before the similar frame is drawn in Flutter.
//            getSplashScreen().setOnExitAnimationListener(SplashScreenView::remove);
        }

//        FlutterLoader flutterLoader = FlutterInjector.instance().flutterLoader();
////        DartExecutor.DartEntrypoint.createDefault()
//        engine.getDartExecutor().executeDartEntrypoint(
//                new DartExecutor.DartEntrypoint(flutterLoader.findAppBundlePath(), "constIsland")
//        );
//        FlutterEngineCache
//                .getInstance()
//                .put("my_engine_id", engine);
        acquireWakeLock();
        // 下面代码会防止应用打开的时候，状态栏会先是灰色，再是透明的情况
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
            Window window = getWindow();
            window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
            window.setStatusBarColor(0x00000000);
            window.getDecorView().setSystemUiVisibility(PlatformPlugin.DEFAULT_SYSTEM_UI);
        }
        // 应用没在运行时被分享拉起走这里，已经在运行时走 onNewIntent。
        // 被系统回收后重建时（savedInstanceState 不为空）系统会把当初的分享再给一遍，不能再发一次
        if (savedInstanceState == null) {
            handleShareIntent(getIntent());
        }
        final ClipboardManager manager = (ClipboardManager) getSystemService(CLIPBOARD_SERVICE);

        manager.addPrimaryClipChangedListener(new ClipboardManager.OnPrimaryClipChangedListener() {

            @Override

            public void onPrimaryClipChanged() {
                // 判断剪切板内容不为空
                if (manager.hasPrimaryClip() && manager.getPrimaryClip().getItemCount() > 0) {
                    CharSequence addedText = manager.getPrimaryClip().getItemAt(0).getText();
                    if (addedText != null) {
                        runOnUiThread(() -> {
                            channel.invokeMethod("clip_changed", addedText);
                        });
                        Log.d(TAG, "copied text: " + addedText);
                    }
                }
            }
        });

        WindowManager.LayoutParams params = new WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE |
                        WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
                PixelFormat.TRANSLUCENT);
        params.width=200;
        params.height=200;
        WindowManager windowManager = (WindowManager) getSystemService(Context.WINDOW_SERVICE);
//        View floatingView = new LinearLayout(this);
//        floatingView.setOnDragListener(new View.OnDragListener() {
//            @Override
//            public boolean onDrag(View v, DragEvent event) {
//                switch (event.getAction()) {
//                    case DragEvent.ACTION_DROP:
//                        Log.d(TAG, "onDrag: " + event.getClipData().getItemCount());
//                        // 处理拖拽事件
//                        ClipData clipData = event.getClipData();
//                        if (clipData != null && clipData.getItemCount() > 0) {
//                            Uri uri = clipData.getItemAt(0).getUri();
//                            // 处理文件
//                        }
//                        return true;
//                    default:
//                        return false;
//                }
//            }
//        });
//        floatingView.setBackgroundColor(0x55ff0000);
//        // 添加悬浮窗
//        windowManager.addView(floatingView, params);

    }


    @Override
    public void onFlutterSurfaceViewCreated(@NonNull FlutterSurfaceView flutterSurfaceView) {
        super.onFlutterSurfaceViewCreated(flutterSurfaceView);
        flutterSurfaceView.setOnDragListener(new View.OnDragListener() {
            @Override
            public boolean onDrag(View v, DragEvent event) {
                switch (event.getAction()) {
                    case DragEvent.ACTION_DROP:
                        Log.d(TAG, "onDrag: " + event.getClipData().getItemCount());
                        // 处理拖拽事件
                        ClipData clipData = event.getClipData();
                        if (clipData != null && clipData.getItemCount() > 0) {
                            Uri uri = clipData.getItemAt(0).getUri();
                            // 处理文件
                        }
                        return true;
                    default:
                        return false;
                }
            }
        });
    }

    @Override
    protected void onDestroy() {
        releaseWakeLock();
        Log.d(TAG, "释放wakelock");
        shareExecutor.shutdown();
        super.onDestroy();
    }

    //获取电源锁，保持该服务在屏幕熄灭时仍然获取CPU时，保持运行
    @SuppressLint("InvalidWakeLockTag")
    private void acquireWakeLock() {
        if (null == wakeLock) {
            PowerManager pm = null;
            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                pm = (PowerManager) this.getSystemService(Context.POWER_SERVICE);
                wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK | PowerManager.ON_AFTER_RELEASE, "PostLocationService");
                if (null != wakeLock) {
                    wakeLock.acquire(10 * 60 * 1000L /*10 minutes*/);
                }
            }

        }
    }

    //释放设备电源锁
    private void releaseWakeLock() {
        if (null != wakeLock) {
            wakeLock.release();
            wakeLock = null;
        }
    }

    /**
     * 首页按返回键时，Flutter 默认会结束这个 Activity，FlutterEngine 跟着销毁，但进程还在，
     * Dart 里开的聊天服务、文件服务的端口不会释放：别的设备连上来没人应答，以为手机一直在线；
     * 再打开时又跑一遍 main，换一个端口重新开服务，连接断了，之前的消息也没了。
     * 改成和按 Home 键一样退到后台，引擎和连接都保留。
     */
    @Override
    public boolean popSystemNavigator() {
        moveTaskToBack(true);
        return true;
    }

    @Override
    protected void onNewIntent(@NonNull Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        handleShareIntent(intent);
    }

    /**
     * 别的应用「分享到速享」的文件和文字（AndroidManifest 里注册的 SEND、SEND_MULTIPLE），交给 Dart 发给已连接的设备。
     * 文件多是 content:// 地址，Dart 读不了，先在后台线程复制到缓存目录，再把路径交过去。
     */
    private void handleShareIntent(Intent intent) {
        if (intent == null) {
            return;
        }
        String action = intent.getAction();
        if (!Intent.ACTION_SEND.equals(action) && !Intent.ACTION_SEND_MULTIPLE.equals(action)) {
            return;
        }
        // 从最近任务里重新打开时，系统会把当初拉起速享的分享再给一遍
        if ((intent.getFlags() & Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) {
            return;
        }
        final List<Uri> uris = sharedUris(intent);
        // 只分享了文字（比如在浏览器里分享链接）时当成文字消息发出去。带了文件时，文字多是附带的说明，不单独发
        CharSequence extraText = uris.isEmpty() ? intent.getCharSequenceExtra(Intent.EXTRA_TEXT) : null;
        final String text = extraText == null ? null : extraText.toString();
        Log.d(TAG, "share " + action + ": " + uris.size() + " file(s), text: " + (text != null));
        shareExecutor.execute(() -> {
            ArrayList<String> files = new ArrayList<>();
            int failed = 0;
            for (Uri uri : uris) {
                try {
                    files.add(copyToCache(uri));
                } catch (Exception e) {
                    // 没有读取权限（SecurityException）、文件已经不在了，都只算这个文件没发出去，不能让应用崩掉
                    failed++;
                    Log.e(TAG, "copy shared file failed: " + uri, e);
                }
            }
            Map<String, Object> share = new HashMap<>();
            share.put("files", files);
            share.put("failed", failed);
            if (text != null) {
                share.put("text", text);
            }
            runOnUiThread(() -> deliverShare(share));
        });
    }

    /** 交给 Dart。Dart 还没准备好（冷启动时还在初始化）就先存着，等它来取。在主线程调用 */
    private void deliverShare(Map<String, Object> share) {
        if (dartReady && channel != null) {
            channel.invokeMethod("shared", share);
        } else {
            pendingShares.add(share);
        }
    }

    /** 分享里的文件地址：一个文件在 EXTRA_STREAM 里，多个文件是 EXTRA_STREAM 列表，有的应用只放在 ClipData 里 */
    @SuppressWarnings("deprecation")
    private static List<Uri> sharedUris(Intent intent) {
        List<Uri> uris = new ArrayList<>();
        try {
            if (Intent.ACTION_SEND_MULTIPLE.equals(intent.getAction())) {
                ArrayList<Parcelable> streams = intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM);
                if (streams != null) {
                    for (Parcelable stream : streams) {
                        if (stream instanceof Uri) {
                            uris.add((Uri) stream);
                        }
                    }
                }
            } else {
                Parcelable stream = intent.getParcelableExtra(Intent.EXTRA_STREAM);
                if (stream instanceof Uri) {
                    uris.add((Uri) stream);
                }
            }
        } catch (RuntimeException e) {
            // 别的应用在 EXTRA_STREAM 里放了不是地址的东西
            Log.e(TAG, "read EXTRA_STREAM failed", e);
        }
        ClipData clip = intent.getClipData();
        if (uris.isEmpty() && clip != null) {
            for (int i = 0; i < clip.getItemCount(); i++) {
                Uri uri = clip.getItemAt(i).getUri();
                if (uri != null) {
                    uris.add(uri);
                }
            }
        }
        return uris;
    }

    /** 把分享进来的文件复制到缓存目录，返回复制出来的文件路径 */
    private String copyToCache(Uri uri) throws IOException {
        String name = sharedFileName(uri);
        // 每个文件放进单独的目录：同名文件不会互相覆盖，文件名也和原来一样
        File dir = new File(new File(getCacheDir(), "shared"), UUID.randomUUID().toString());
        if (!dir.mkdirs()) {
            throw new IOException("cannot create " + dir);
        }
        File target = new File(dir, name);
        try (InputStream input = getContentResolver().openInputStream(uri);
             OutputStream output = new FileOutputStream(target)) {
            if (input == null) {
                throw new FileNotFoundException("cannot open " + uri);
            }
            byte[] buffer = new byte[64 * 1024];
            int read;
            while ((read = input.read(buffer)) != -1) {
                output.write(buffer, 0, read);
            }
        } catch (IOException | RuntimeException e) {
            target.delete();
            dir.delete();
            throw e;
        }
        return target.getAbsolutePath();
    }

    /** 分享进来的文件的名字。相册给的地址最后一段只是个编号，要向提供方查显示的名字；没有扩展名时按类型补上 */
    private String sharedFileName(Uri uri) {
        String name = null;
        try (Cursor cursor = getContentResolver().query(uri, new String[]{OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (cursor != null && cursor.moveToFirst()) {
                int index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME);
                if (index >= 0) {
                    name = cursor.getString(index);
                }
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "query display name failed: " + uri, e);
        }
        if (name == null || name.trim().isEmpty()) {
            name = uri.getLastPathSegment();
        }
        // 文件名里不能有路径分隔符
        name = name == null ? "" : name.replace('/', '_').replace('\\', '_').trim();
        if (name.isEmpty() || name.equals(".") || name.equals("..")) {
            name = "shared";
        }
        if (name.lastIndexOf('.') <= 0) {
            String extension = null;
            try {
                String type = getContentResolver().getType(uri);
                if (type != null) {
                    extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(type);
                }
            } catch (RuntimeException e) {
                Log.w(TAG, "get type failed: " + uri, e);
            }
            if (extension != null && !extension.isEmpty()) {
                name = name + "." + extension;
            }
        }
        // 文件名太长建不出来（一般上限 255 字节，一个汉字占 3 字节）
        if (name.length() > 80) {
            int dot = name.lastIndexOf('.');
            String extension = dot > 0 && name.length() - dot <= 10 ? name.substring(dot) : "";
            name = name.substring(0, 80 - extension.length()) + extension;
        }
        return name;
    }

    @Override
    public void configureFlutterEngine(@NonNull FlutterEngine flutterEngine) {
        super.configureFlutterEngine(flutterEngine);
        channel = new MethodChannel(flutterEngine.getDartExecutor().getBinaryMessenger(), "send_channel");
        // Dart 开好文件服务、能发文件之后来取冷启动时攒下的分享（见 lib/services/share_intent_service.dart），
        // 之后的分享直接交过去
        channel.setMethodCallHandler((call, result) -> {
            if ("take_shares".equals(call.method)) {
                dartReady = true;
                result.success(new ArrayList<>(pendingShares));
                pendingShares.clear();
            } else {
                result.notImplemented();
            }
        });
    }
}
