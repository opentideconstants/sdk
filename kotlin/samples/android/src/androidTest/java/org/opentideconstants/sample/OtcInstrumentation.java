package org.opentideconstants.sample;

import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.os.StrictMode;
import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.lang.reflect.Method;
import java.nio.file.Files;
import java.time.Instant;
import java.util.Arrays;
import java.util.Map;
import java.util.TimeZone;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import kotlin.jvm.functions.Function0;
import kotlin.coroutines.Continuation;
import kotlin.coroutines.CoroutineContext;
import kotlin.coroutines.EmptyCoroutineContext;
import kotlin.coroutines.intrinsics.IntrinsicsKt;
import kotlin.ResultKt;
import org.opentideconstants.Cache;
import org.opentideconstants.Local;
import org.opentideconstants.Mode;
import org.opentideconstants.OpenTideConstants;

public final class OtcInstrumentation extends Instrumentation {
    private boolean mainOpen;
    private boolean mainRemote;
    @Override
    public void onCreate(Bundle arguments) {
        super.onCreate(arguments);
        mainOpen = "true".equals(arguments.getString("main_open"));
        mainRemote = "true".equals(arguments.getString("main_remote"));
        start();
    }

    @Override
    public void onStart() {
        StringBuilder checks = new StringBuilder();
        try {
            if (mainRemote) {
                checkMainRemote();
                Bundle result = new Bundle();
                result.putString("stream", "PASS public suspend remote open on main thread\nOTC_CHECKS_PASSED\n");
                finish(-1, result);
                return;
            }
            if (mainOpen) {
                checkMainOpen();
                Bundle result = new Bundle();
                result.putString("stream", "PASS public suspend file open on main thread\nOTC_CHECKS_PASSED\n");
                finish(-1, result);
                return;
            }
            Context context = getTargetContext();
            Class<?> sdk = Class.forName("org.opentideconstants.OpenTideConstants");
            try (InputStream resource = sdk.getResourceAsStream("/org/opentideconstants/supported-formats.json")) {
                check(resource != null && resource.read() != -1, "SDK resource missing");
            }
            checks.append("PASS installed SDK and resource\n");

            File cache = context.getCacheDir().getCanonicalFile();
            check(cache.equals(new File(System.getProperty("java.io.tmpdir")).getCanonicalFile()), "Android temp directory differs from app cache");
            Class<?> options = Class.forName("org.opentideconstants.ClientOptions");
            Object instance = options.getField("INSTANCE").get(null);
            Method root = options.getMethod("cacheRoot", String.class, Map.class, String.class, String.class, String.class, String.class);
            File actual = (File) root.invoke(instance, null, System.getenv(), System.getProperty("java.vm.name", ""), System.getProperty("java.io.tmpdir", ""), System.getProperty("user.home", ""), System.getProperty("os.name", ""));
            check(actual.getCanonicalFile().equals(new File(cache, "opentideconstants/v1").getCanonicalFile()), "SDK default cache differs from app cache");
            checks.append("PASS Android detection and default app cache\n");

            File directory = new File(cache, "otc-instrumentation-" + System.nanoTime());
            check(directory.mkdir(), "cache directory creation failed");
            File source = new File(directory, "source");
            File destination = new File(directory, "destination");
            try {
                writeAndSync(source, new byte[] { 1, 2, 3 });
                writeAndSync(destination, new byte[] { 9 });
                check(source.renameTo(destination), "rename over existing file failed");
                byte[] bytes = new byte[3];
                try (java.io.FileInputStream input = new java.io.FileInputStream(destination)) {
                    check(input.read(bytes) == 3 && input.read() == -1, "renamed file length differs");
                }
                check(Arrays.equals(bytes, new byte[] { 1, 2, 3 }), "renamed file content differs");
                File lock = new File(directory, "lock");
                check(lock.mkdir() && !lock.mkdir() && lock.delete(), "directory lock primitive failed");

                Cache sdkCache = new Cache(new File(directory, "sdk-cache"));
                File sdkDestination = new File(directory, "sdk-destination");
                String result = sdkCache.withReleaseLock("20991231", new Function0<String>() {
                    @Override
                    public String invoke() {
                        File heldLock = new File(sdkCache.releaseDir("20991231"), ".lock");
                        check(heldLock.isDirectory(), "SDK release lock missing inside callback");
                        try {
                            String owner = new String(Files.readAllBytes(new File(heldLock, "owner.json").toPath()), java.nio.charset.StandardCharsets.UTF_8);
                            check(new org.json.JSONObject(owner).getString("host").equals(android.system.Os.uname().nodename), "SDK lock hostname differs from kernel hostname");
                        } catch (java.io.IOException | org.json.JSONException error) {
                            throw new AssertionError("cannot read SDK lock owner", error);
                        }
                        sdkCache.atomicWrite(sdkDestination, new byte[] { 4 });
                        sdkCache.atomicWrite(sdkDestination, new byte[] { 5, 6 });
                        return "completed";
                    }
                });
                check(result.equals("completed"), "SDK lock callback result differs");
                check(!new File(sdkCache.releaseDir("20991231"), ".lock").exists(), "SDK release lock remains after callback");
                check(Arrays.equals(Files.readAllBytes(sdkDestination.toPath()), new byte[] { 5, 6 }), "SDK atomic write content differs");
                File staged = new File(directory, "sdk-staged");
                writeAndSync(staged, new byte[] { 7, 8, 9 });
                sdkCache.atomicPublish(staged, sdkDestination);
                check(!staged.exists() && Arrays.equals(Files.readAllBytes(sdkDestination.toPath()), new byte[] { 7, 8, 9 }), "SDK atomic publish content differs");
                checks.append("PASS SDK atomic write, publish and release lock\n");
            } finally {
                deleteTree(directory);
            }
            checks.append("PASS app cache fsync, replacement rename and directory lock\n");

            TimeZone zone = TimeZone.getTimeZone("America/New_York");
            check(zone.getID().equals("America/New_York"), "timezone unavailable");
            check(zone.getOffset(1577836800000L) == -18000000 && zone.getOffset(1593561600000L) == -14400000, "timezone offsets differ");
            checks.append("PASS timezone winter and summer offsets\n");
            Local.Zone sdkZone = Local.INSTANCE.resolve("America/New_York", "station");
            Local.Fields winter = Local.INSTANCE.fields(Instant.ofEpochSecond(1577836800L), sdkZone);
            Local.Fields summer = Local.INSTANCE.fields(Instant.ofEpochSecond(1593561600L), sdkZone);
            check(winter.getLocalTime().equals("2019-12-31T19:00:00-05:00") && winter.getOffsetSeconds() == -18000, "SDK winter timezone projection differs");
            check(summer.getLocalTime().equals("2020-06-30T20:00:00-04:00") && summer.getOffsetSeconds() == -14400, "SDK summer timezone projection differs");
            checks.append("PASS SDK timezone projection\n");
            checks.append("OTC_CHECKS_PASSED\n");
            Bundle result = new Bundle();
            result.putString("stream", checks.toString());
            finish(-1, result);
        } catch (Throwable error) {
            Bundle result = new Bundle();
            java.io.StringWriter trace = new java.io.StringWriter();
            error.printStackTrace(new java.io.PrintWriter(trace));
            result.putString("stream", checks + "FAIL " + error + "\n" + trace);
            finish(0, result);
        }
    }

    private void checkMainOpen() throws Exception {
        File file = new File(getTargetContext().getCacheDir(), "OTC_20991231.2.json");
        try (InputStream in = getContext().getAssets().open(file.getName()); FileOutputStream out = new FileOutputStream(file)) {
            byte[] buffer = new byte[8192];
            int count;
            while ((count = in.read(buffer)) != -1) out.write(buffer, 0, count);
        }
        CountDownLatch done = new CountDownLatch(1);
        Object[] outcome = new Object[1];
        Continuation<OpenTideConstants> completion = new Continuation<OpenTideConstants>() {
            @Override public CoroutineContext getContext() { return EmptyCoroutineContext.INSTANCE; }
            @Override public void resumeWith(Object value) { outcome[0] = value; done.countDown(); }
        };
        runOnMainSync(() -> {
            StrictMode.ThreadPolicy old = StrictMode.getThreadPolicy();
            StrictMode.setThreadPolicy(new StrictMode.ThreadPolicy.Builder().detectDiskReads().penaltyDeath().build());
            try {
                Object value = OpenTideConstants.Companion.open(null, file.getPath(), null, null, Mode.EAGER,
                    null, null, null, null, null, null, false, 86400.0, null, false, false, "strict", "fallback", completion);
                if (value != IntrinsicsKt.getCOROUTINE_SUSPENDED()) { outcome[0] = value; done.countDown(); }
            } finally {
                StrictMode.setThreadPolicy(old);
            }
        });
        check(done.await(30, TimeUnit.SECONDS), "public open did not complete");
        ResultKt.throwOnFailure(outcome[0]);
        OpenTideConstants client = (OpenTideConstants) outcome[0];
        check(client.getRelease().getDatestamp().equals("20991231.2"), "wrong release loaded");
        client.close();
        check(file.delete(), "fixture cleanup failed");
    }

    private void checkMainRemote() throws Exception {
        File cache = new File(getTargetContext().getCacheDir(), "otc-main-remote-" + System.nanoTime());
        try (LocalFixtureServer server = new LocalFixtureServer(getContext().getAssets())) {
            CountDownLatch done = new CountDownLatch(1);
            Object[] outcome = new Object[1];
            Continuation<OpenTideConstants> completion = new Continuation<OpenTideConstants>() {
                @Override public CoroutineContext getContext() { return EmptyCoroutineContext.INSTANCE; }
                @Override public void resumeWith(Object value) { outcome[0] = value; done.countDown(); }
            };
            runOnMainSync(() -> {
                StrictMode.ThreadPolicy old = StrictMode.getThreadPolicy();
                StrictMode.setThreadPolicy(new StrictMode.ThreadPolicy.Builder().detectNetwork().penaltyDeath().build());
                try {
                    Object value = OpenTideConstants.Companion.open("20991231.2", null, cache.getPath(), false, Mode.EAGER,
                        server.url(), null, null, null, null, null, false, 86400.0, null, false, false, "strict", "fallback", completion);
                    if (value != IntrinsicsKt.getCOROUTINE_SUSPENDED()) { outcome[0] = value; done.countDown(); }
                } finally {
                    StrictMode.setThreadPolicy(old);
                }
            });
            check(done.await(30, TimeUnit.SECONDS), "public remote open did not complete");
            ResultKt.throwOnFailure(outcome[0]);
            OpenTideConstants client = (OpenTideConstants) outcome[0];
            try {
                check(client.getRelease().getDatestamp().equals("20991231.2"), "wrong remote release loaded");
                check(client.station("OTC-T-0001") != null, "remote station missing");
                check(server.requested("OTC_20991231.2.sha256") && server.requested("OTC_20991231.2.json.gz"), "expected fixture files were not requested");
            } finally {
                client.close();
            }
        } finally {
            deleteTree(cache);
        }
    }

    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }

    private static void writeAndSync(File file, byte[] bytes) throws Exception {
        try (FileOutputStream output = new FileOutputStream(file)) {
            output.write(bytes);
            output.getFD().sync();
        }
    }

    private static void deleteTree(File file) {
        File[] children = file.listFiles();
        if (children != null) {
            for (File child : children) deleteTree(child);
        }
        file.delete();
    }
}
