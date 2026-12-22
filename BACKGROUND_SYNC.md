# Background Sync Guide

How to run the offline queue (and periodic pulls) when your app is **not in
the foreground** — and the one hazard that can lose data if you skip this
guide.

`flutter_api_client` is pure Dart with zero native dependencies, so it never
executes while the OS has your process suspended. Everything below is
app-level wiring on top of the package's existing pieces.

---

## 1. What you get without any of this

The built-in pipeline already covers deferred delivery:

| Moment | Mechanism |
|---|---|
| Write fails offline | `OfflineQueueInterceptor` persists it to Hive |
| Connectivity returns (app open) | `OfflineSyncManager` bound to a connectivity stream replays it |
| App relaunched | `OfflineSyncManager(replayOnStart: true)` drains writes queued in a previous session |
| App foregrounded | call `syncNow()` from your lifecycle observer |

For most apps this is enough: the user reopens the app and the queue drains.
Add OS-level background sync only when writes must land **while the app stays
closed** (field-service uploads, messaging, compliance timestamps).

```dart
// App-foregrounded trigger — no plugins needed:
class SyncOnResume extends WidgetsBindingObserver {
  SyncOnResume(this.sync);
  final OfflineSyncManager sync;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) sync.syncNow();
  }
}
```

---

## 2. THE HAZARD — read this before adding workmanager

**Hive boxes are not isolate-safe.** A `workmanager` / `background_fetch`
callback runs in a **separate Dart isolate** with its own memory. If that
isolate opens the same queue box while your main app is also running (the OS
absolutely will fire a background task while the app is foregrounded), two
isolates hold the same file with independent in-memory state. Writes from one
silently overwrite or corrupt the other's — this is exactly the kind of loss
the offline queue exists to prevent.

**The fix is ownership hand-off, not locking.** The background isolate first
asks "is the main app alive?" via `IsolateNameServer`. If yes, it *delegates*
(the main isolate already has the box open and a sync manager running) **and
waits for the result**; only if the app is dead does it open Hive itself.

Waiting matters on iOS: the system suspends the app the moment the task
reports completion, so a task that pokes the app and returns at once cuts the
sync off before anything is sent.

```dart
// ---- main isolate (app startup) ----
const kSyncPort = 'fac.offline.syncNow';

// Call this BEFORE opening the queue box: a task that fires during startup
// must find the port, or it opens the box from a second isolate. `run` can
// await your (still initialising) sync manager, e.g.
// `() async => (await syncManager).runOnce()`.
void serveBackgroundSync(Future<bool> Function() run) {
  final port = ReceivePort();
  IsolateNameServer.removePortNameMapping(kSyncPort); // stale from hot-restart
  IsolateNameServer.registerPortWithName(port.sendPort, kSyncPort);
  port.listen((reply) async {
    var done = false;
    try {
      done = await run();
    } catch (_) {} // report "work left"
    (reply as SendPort).send(done);
  });
}
// On logout/teardown: IsolateNameServer.removePortNameMapping(kSyncPort);
```

Define the sync once, so the foreground app and the background task send and
fetch in the same order:

```dart
// ---- shared by both isolates ----
// The client's `offlineQueue` slot holds the store; the sync manager replays
// it from there.
ApiClient buildApiClient(OfflineQueueStore store) => ApiClient(
  ApiClientConfig(
    baseUrl: 'https://api.example.com', // plus your auth, retries, ...
    offlineQueue: OfflineQueueInterceptor(store: store),
  ),
);

OfflineSyncManager buildSync(ApiClient client, {Stream<bool>? onlineStream}) =>
    OfflineSyncManager(
      client: client,
      haltOnFailure: true, // dependent writes keep their order
      onlineStream: onlineStream,
      replayOnStart: onlineStream != null,
      fetchSteps: [
        // after the uploads, in this order
        () async => saveProfile(await client.get('profile')),
        () async => saveOrders(await client.get('orders')),
      ],
    );
```

```dart
// ---- background isolate (inside the task callback) ----
Future<bool> runBackgroundSync() async {
  final mainApp = IsolateNameServer.lookupPortByName(kSyncPort);
  if (mainApp != null) {
    // App is alive — IT owns the box. Ask it to sync and wait for the answer,
    // staying under the ~30 s iOS gives a refresh task.
    final reply = ReceivePort();
    mainApp.send(reply.sendPort);
    try {
      return await reply.first.timeout(const Duration(seconds: 25)) as bool;
    } on TimeoutException {
      return false;
    } finally {
      reply.close();
    }
  }
  // App is terminated: this isolate is the sole owner. Safe to open Hive.
  final dir = await getApplicationDocumentsDirectory();
  Hive.init(dir.path);
  final box = await Hive.openBox<String>('offline_queue');
  // The same factory as the app, with the store in the offlineQueue slot.
  final client = buildApiClient(HiveOfflineQueueStore(box));
  final sync = buildSync(client);
  try {
    // Uploads, then the fetch steps. `false` asks the OS to retry later.
    return await sync.runOnce();
  } finally {
    await sync.dispose();
    client.close();
    await box.close(); // release the file for the next owner
  }
}
```

Notes:
- `runOnce()` needs no `start()` and no connectivity stream, and leaves no
  timer behind, so the isolate can exit as soon as it returns.
- Whatever the fetch steps write to (a Hive box, a database) is opened by this
  isolate too: the same single-owner rule applies, which the hand-off above
  already guarantees.
- `IsolateNameServer` is in `dart:ui`, available in plugin-spawned background
  isolates.
- Your auth `TokenStorage` must work from a background isolate.
  `flutter_secure_storage` and `shared_preferences` do (the plugin engine is
  up); anything cached purely in main-isolate memory does not — construct the
  client fresh from persistent storage.
- Queued records deliberately persist **no** `Authorization` header; the
  sync manager's replay attaches a fresh token via your auth interceptor, so token refresh
  works normally in the background isolate.

---

## 3. Permissions and platform setup

The example app (`example/`, **Offline sync** tab) is this guide as running
code. What was run on it:

| Scenario | Android emulator (API 32) | iOS simulator |
|---|---|---|
| App open: queue offline, reconnect | uploads in order, then fetches | launches and syncs; offline flow not driven |
| Dependent writes while still offline | stops at the order, items not sent | — |
| Backgrounded, task fires | hands off to the running app | cannot be triggered on a simulator |
| Terminated, network returns | task uploads in order, then fetches | cannot be triggered on a simulator |

iOS background and terminated runs need a real device.

Checked against `workmanager` 0.10.x and `connectivity_plus` 7.x (November
2026). Neither platform shows the user a permission prompt for this.

| Platform | What | Where | Needed for |
|---|---|---|---|
| Android | `android.permission.INTERNET` | **main** `AndroidManifest.xml` (Flutter only adds it to debug/profile) | every API call, foreground or background |
| Android | `ACCESS_NETWORK_STATE`, `WAKE_LOCK`, `RECEIVE_BOOT_COMPLETED`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_SHORT_SERVICE` | nothing to add — merged in by the plugins (confirmed in the example's release APK) | network constraint, running and rescheduling the task |
| Android | `POST_NOTIFICATIONS` | declared by `workmanager`; ask for it at runtime (Android 13+) only if you opt into a foreground-service task | this guide does not use one |
| iOS | `UIBackgroundModes` → `fetch` | `Info.plist` (Xcode: Background Modes → Background fetch) | background task at all |
| iOS | `BGTaskSchedulerPermittedIdentifiers` → your task id | `Info.plist` | without it: `BGTaskSchedulerErrorDomain Code 3` |
| iOS | task registration at launch | `AppDelegate.swift` (below) | without it the app crashes when the task is scheduled |
| iOS | plugin registrant callback | `AppDelegate.swift` (below) | `path_provider`, secure storage etc. inside the task |
| iOS | deployment target 14.0+ | Xcode / `Podfile` | `workmanager` minimum |

Not covered by any permission, so plan for them:

- **Android battery optimisation.** Some vendors (Xiaomi, Oppo, Samsung
  "sleeping apps") stop background work for apps the user has not exempted.
- **iOS force-quit.** If the user swipes the app away, iOS runs no background
  task for it until they open it again. Background App Refresh switched off,
  or Low Power Mode, has the same effect.
- **Connectivity events stop in the background.** On Android 8+ the
  `connectivity_plus` stream is not delivered to a backgrounded app, so call
  `syncNow()` on resume (section 1) as well as listening to the stream.

---

## 4. Wiring the task — workmanager

```yaml
dependencies:
  workmanager: ^0.10.0
  path_provider: ^2.1.0
```

Use one identifier everywhere. On iOS the unique name is the BGTaskScheduler
identifier, so it must match `Info.plist` exactly.

```dart
const kSyncTask = 'dev.yourapp.offlineSync';

@pragma('vm:entry-point') // required: tree-shaking must keep this entry point
void callbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    return runBackgroundSync(); // section 2
  });
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  Workmanager().initialize(callbackDispatcher);
  Workmanager().registerPeriodicTask(
    kSyncTask, // unique name — re-registering does not duplicate it
    kSyncTask,
    frequency: const Duration(minutes: 15), // the floor on both platforms
    constraints: Constraints(
      networkType: NetworkType.connected, // don't wake up to fail offline
    ),
  );
  runApp(const MyApp());
}
```

**Android:** no native setup beyond `INTERNET` in the main manifest. The
15-minute frequency is a *minimum interval*, not a schedule: Doze batches and
defers. The `connected` constraint means the task tends to fire soon after
connectivity returns, which is what a replay wants. Returning `false` from
the task makes WorkManager retry with backoff.

**Android: do not wait for the periodic task.** It can be up to 15 minutes
away, and WorkManager will not run it early. Ask for one extra run as soon as
there is a network, every time a write is queued:

```dart
// In buildApiClient: the interceptor in the offlineQueue slot.
offlineQueue: OfflineQueueInterceptor(
  store: store,
  onQueued: (_) {
    // Android only: iOS has no network trigger, so there the task would run
    // at once, while still offline.
    if (!Platform.isAndroid) return;
    Workmanager().registerOneOffTask(
      'dev.yourapp.syncOnConnect',
      'dev.yourapp.syncOnConnect',
      constraints: Constraints(networkType: NetworkType.connected),
      // Safe to replace: while the app is alive a running task only asks it.
      existingWorkPolicy: ExistingWorkPolicy.replace,
    );
  },
),
```

On the emulator this uploaded a killed app's queue two seconds after the
network came back. iOS has no equivalent.

**iOS:** add to `Info.plist`:

```xml
<key>UIBackgroundModes</key>
<array>
  <string>fetch</string>
</array>
<key>BGTaskSchedulerPermittedIdentifiers</key>
<array>
  <string>dev.yourapp.offlineSync</string>
</array>
```

and two things in `AppDelegate.swift`:

- **Register the task before launch finishes.** The `workmanager` quick start
  calls this optional; it is not. Scheduling the task from Dart alone crashed
  the example app at launch with `No launch handler registered for task with
  identifier ...`.
- **Make plugins available to the background engine.** Without this,
  `getApplicationDocumentsDirectory()` and your token storage throw a channel
  error inside the task.

```swift
import workmanager_apple

// in application(_:didFinishLaunchingWithOptions:), before `return super...`
WorkmanagerPlugin.registerPeriodicTask(
  withIdentifier: "dev.yourapp.offlineSync", // same id as Info.plist and Dart
  earliestBeginInSeconds: NSNumber(value: 15 * 60)
)
WorkmanagerPlugin.registerLaunchHandlers() // needed once you adopt UIScene
WorkmanagerPlugin.setPluginRegistrantCallback { registry in
  GeneratedPluginRegistrant.register(with: registry)
}
```

On iOS the Dart `frequency` and `constraints` are ignored: the earliest next
run comes from the `AppDelegate` value above, and there is no network
constraint, so a run can start offline (`runOnce()` then returns `false`).

iOS is opportunistic: **you cannot make it run at a set time.** The system
decides from user habits, charging state and Low Power Mode, often about once
a day. It has no retry backoff either, so a task that returns `false` simply
waits for the next run. Treat iOS background sync as "sometimes sooner than
next launch", never as a guarantee.

The native API of `workmanager` has changed between releases; check these
steps against its quick start for the version you install.

---

## 5. Background pull (periodic GET refresh)

The same skeleton refreshes reads. In the background callback, after the
delegation check:

```dart
final client = ApiClient(ApiClientConfig(
  baseUrl: 'https://api.example.com', // plus your auth
  cache: CacheInterceptor(store: HiveCacheStore(cacheBox)),
));
await client.get<dynamic>(
  'todos',
  options: RequestOptions(
    // networkFirst: hit the origin, update the persistent cache on 2xx.
    cachePolicy: CachePolicy.networkFirst(ttl: Duration(minutes: 30)),
  ),
);
```

The response lands in `HiveCacheStore`, so the next app launch serves fresh
data instantly from `cacheFirst` — that's the entire "background pull"
feature. The same isolate rule applies to the **cache** box: delegate when the
app is alive.

For *in-app* periodic refresh, skip the plugins entirely:

```dart
// ponytail: a Timer is the whole feature. Add a manager class only if you
// need per-endpoint intervals or circuit-breaker-aware pausing.
final refresh = Timer.periodic(const Duration(minutes: 5), (_) {
  client.get<dynamic>('todos',
      options: RequestOptions(cachePolicy: CachePolicy.networkFirst()));
});
// Pause in didChangeAppLifecycleState(paused), resume on resumed.
```

---

## 6. Checklist

- [ ] `replayOnStart: true` on your `OfflineSyncManager` (covers 90% of needs)
- [ ] `syncNow()` on app resume
- [ ] Only add `workmanager` if writes must land while the app stays closed
- [ ] Background callback **delegates via `IsolateNameServer`** when the app
      is alive, and waits for its result — never two isolates on one Hive box
- [ ] The port is registered before the queue box is opened
- [ ] Background isolate closes the box in a `finally`
- [ ] Return `runOnce()` from the task so the OS retries only when useful
- [ ] `INTERNET` permission in the main Android manifest (release builds)
- [ ] iOS: task registered and plugin registrant callback set in
      `AppDelegate.swift`
- [ ] Android: one-off "sync when connected" task from `onQueued`
- [ ] iOS: Background Modes capability + permitted identifier; expect
      opportunistic timing
- [ ] Test the real thing on a device: queue a write in airplane mode, kill
      the app, restore connectivity, wait for the OS task (or trigger it via
      `adb shell am broadcast` / Xcode's *Simulate Background Fetch*)
