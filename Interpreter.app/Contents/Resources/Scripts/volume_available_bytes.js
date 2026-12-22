// volume_available_bytes.js - run as: /usr/bin/osascript -l JavaScript volume_available_bytes.js <path>
//
// Prints the bytes the volume holding <path> has for a file the user asked for: the figure Finder
// shows (NSURLVolumeAvailableCapacityForImportantUsageKey). It counts space macOS frees on demand
// - local Time Machine snapshots, caches, iCloud files it can evict - which df leaves out: on a
// Mac with 20 local snapshots df said 38 GB where Finder said 205 GB.
//
// Prints nothing when the figure cannot be read; some sandboxes answer 0, which is treated the
// same. The caller then falls back to df. Foundation only: no Apple Events, no permission prompt.
ObjC.import("Foundation");

function run(argv) {
    if (argv.length < 1) {
        return "";
    }
    var url = $.NSURL.fileURLWithPath(argv[0]);
    var value = Ref();
    var ok = url.getResourceValueForKeyError(value, $.NSURLVolumeAvailableCapacityForImportantUsageKey, null);
    if (!ok) {
        return "";
    }
    var bytes = ObjC.unwrap(value[0]);
    if (typeof bytes !== "number" || !(bytes > 0)) {
        return "";
    }
    return String(Math.floor(bytes));
}
