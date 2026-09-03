import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "Model.js" as Model

// All interaction with the Tuple CLI/daemon lives here. The panel binds to
// the exposed state and calls the action functions.
Item {
  id: root

  property var settings: ({})

  // Contacts
  property var contacts: []
  property bool refreshing: false
  property bool daemonUp: false
  property bool everPolled: false
  property string lastError: ""
  property string actionStatus: ""
  readonly property int onlineCount: Model.onlineCount(contacts)

  // Call state. `callState` tracks the call lifecycle from the daemon log;
  // "off" is derived so a daemon restart never loses lifecycle bookkeeping.
  property string callState: "idle" // "idle" | "ringing" | "in-call"
  // Named `phase`, not `state` — QQuickItem.state already exists on Item.
  readonly property string phase: daemonUp ? callState : "off"

  // Set when a call attempt is silently dropped because another session of
  // this account (e.g. a Mac client) is already in a call. The daemon
  // swallows the server's rejection — no error, no log line — so this is
  // inferred from the CLI exiting instantly with no call progress output.
  property bool remoteBusy: false

  // Rooms come from widget settings: rooms: [{name, url}, ...] inline in
  // this widget's shell.json entry. The value arrives as a QVariantList
  // (not a JS Array), so coerce by index instead of Array.isArray.
  readonly property var rooms: {
    var raw = setting("rooms", [])
    var out = []
    if (raw && typeof raw.length === "number") {
      for (var i = 0; i < raw.length; i++) {
        var r = raw[i]
        if (r && r.url) out.push({ name: r.name ? String(r.name) : "", url: String(r.url) })
      }
    }
    return out
  }
  property bool sharing: false
  property bool muted: false
  property double callStartedAt: 0
  // [{id, color, local}] tracked from the daemon log while in a call.
  property var participants: []

  // Personal room link (captured from `tuple new` output, persisted), the
  // URL of the call we joined last, and a tuple.app/c/ link found on the
  // clipboard (probed when the panel opens).
  property string personalUrl: ""
  property string lastCallUrl: ""
  property string clipboardUrl: ""
  property bool _copyAfterNew: false

  readonly property int refreshIntervalSec: intSetting("refreshIntervalSec", 15, 5, 3600)
  readonly property int ringTimeoutSec: intSetting("ringTimeoutSec", 45, 5, 300)
  readonly property bool notifyOnIncoming: String(setting("notifyOnIncoming", "On")) !== "Off"
  readonly property bool eventSounds: String(setting("eventSounds", "On")) !== "Off"
  readonly property string soundsDir: Qt.resolvedUrl("assets/sounds").toString().replace("file://", "")
  readonly property string ringtonePath: {
    var custom = String(setting("ringtonePath", ""))
    return custom !== "" ? custom : soundsDir + "/ringtone.mp3"
  }
  readonly property string home: Quickshell.env("HOME")
  readonly property string stateDir: home + "/.local/state/omarchy/john.tuple"
  readonly property string avatarDir: home + "/.cache/omarchy/john.tuple/avatars"
  property int avatarsTick: 0
  readonly property string restorePath: stateDir + "/favorites-restore.json"
  readonly property bool busy: cmdProcess.running || _queue.length > 0

  property var _queue: []
  property var _current: null
  property var _pendingRestore: []
  property bool _pendingShare: false
  property double _pendingShareUntil: 0
  property bool _ringing: false
  property string _lsOutput: ""
  property string _lsError: ""
  property string _cmdOutput: ""
  property string _cmdError: ""

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function intSetting(name, fallback, min, max) {
    var n = parseInt(String(setting(name, fallback)), 10)
    if (!isFinite(n)) n = fallback
    if (n < min) n = min
    if (n > max) n = max
    return n
  }

  // ---- Contact polling -----------------------------------------------------

  // Any tuple command auto-starts the daemon, and a running daemon marks you
  // available — so a plain `tuple ls` poll would silently undo `tuple off`.
  // Probe for the daemon first and only list contacts when it's already up.
  function refresh() {
    if (lsProcess.running) return
    _lsOutput = ""
    _lsError = ""
    refreshing = true
    lsProcess.command = ["bash", "-lc", "if pgrep -x tuple >/dev/null 2>&1; then exec tuple ls; else echo __TUPLE_DAEMON_OFF__; fi"]
    lsProcess.running = true
    pollWatchdog.restart()
  }

  function applyContactList(exitCode, stdout, stderr) {
    refreshing = false
    everPolled = true
    if (stdout.indexOf("__TUPLE_DAEMON_OFF__") !== -1) {
      daemonUp = false
      lastError = ""
      return
    }
    if (exitCode !== 0) {
      daemonUp = false
      lastError = elide(stderr || stdout || "tuple ls failed")
      return
    }
    daemonUp = true
    lastError = ""
    contacts = Model.parseContacts(stdout)
    ensureAvatars()
  }

  // Tuple avatars are Gravatars keyed by md5(email) — the same URLs its own
  // contacts API hands out — so they can be derived locally and fetched
  // without touching any credentials. Missing gravatars get a .miss marker
  // that is retried daily.
  function avatarPath(email) {
    return avatarDir + "/" + Qt.md5(String(email).toLowerCase().trim()) + ".img"
  }

  function ensureAvatars() {
    if (avatarProcess.running || contacts.length === 0) return
    var argv = ["bash", "-lc", avatarScript, "bash", avatarDir]
    for (var i = 0; i < contacts.length; i++) {
      argv.push(Qt.md5(String(contacts[i].email).toLowerCase().trim()))
    }
    avatarProcess.command = argv
    avatarProcess.running = true
  }

  readonly property string avatarScript: '
    dir="$1"; shift
    mkdir -p "$dir"
    fetched=0
    for h in "$@"; do
      f="$dir/$h.img"; m="$f.miss"
      [ -s "$f" ] && continue
      if [ -f "$m" ] && [ -z "$(find "$m" -mmin +1440 2>/dev/null)" ]; then continue; fi
      rm -f "$m"
      if curl -fsS -m 10 -o "$f" "https://www.gravatar.com/avatar/$h?d=404&s=200"; then fetched=$((fetched+1)); else rm -f "$f"; touch "$m"; fi
    done
    echo "$fetched"'

  function elide(text) {
    var value = String(text || "").replace(/\s+/g, " ").trim()
    return value.length > 140 ? value.substring(0, 137) + "…" : value
  }

  // ---- Actions ---------------------------------------------------------------

  // Works both to start a call and to ring someone into the current one —
  // `tuple call` mid-call adds the online favorite to the call.
  //
  // `tuple call` is interactive: it prints a numbered list of online
  // favorites and reads the selection from stdin (and hangs forever if
  // nothing answers). The favorite dance guarantees the target is the only
  // online favorite, so the whole thing runs as one script that pipes "1"
  // into the prompt — on a dedicated process, because the CLI then blocks
  // until the call connects or fails and must not jam the command queue.
  function callContact(contact) {
    if (!contact) return
    if (!daemonUp) { flashStatus("Tuple daemon is off"); return }
    if (!contact.online) { flashStatus(contact.name + " is unavailable"); return }
    if (callState === "ringing") { flashStatus("Answer the incoming call first"); return }
    if (callProcess.running) { flashStatus("Already placing a call"); return }
    var adding = callState === "in-call"
    var dance = Model.favoriteDance(contacts, contact.id)
    _pendingRestore = dance.post
    if (dance.post.length > 0) writeRestoreFile(dance.post)
    var script = ""
    for (var i = 0; i < dance.pre.length; i++) script += dance.pre[i].join(" ") + " >/dev/null 2>&1; "
    // Run under a pty: the static tuple binary block-buffers stdout on
    // pipes, which would hide "calling X..." until the call resolves —
    // breaking ringback and tripping the no-progress probe on long rings.
    script += "printf '1\\n' | script -qec 'tuple call' /dev/null"
    runCall(["bash", "-lc", script])
    flashStatus((adding ? "Adding " : "Calling ") + contact.name + "…")
  }

  property string _callOut: ""
  property bool _callProgress: false
  property bool _dialedThisCall: false
  // True while an outgoing call is ringing the other side ("calling X..."
  // seen on the call CLI's stdout, not yet connected). Plays ringback.
  property bool dialing: false

  function runCall(argv) {
    _callOut = ""
    _callProgress = false
    _dialedThisCall = false
    dialing = false
    callProcess.command = argv
    callProcess.running = true
    callWatchdog.restart()
    callProbe.restart()
    if (_pendingRestore.length > 0) restoreTimer.restart()
  }

  function participantName(p) {
    if (p.local) return "You"
    for (var i = 0; i < contacts.length; i++) {
      if (String(contacts[i].id) === String(p.id)) return contacts[i].name
    }
    return "User " + p.id
  }

  function isParticipant(contactId) {
    for (var i = 0; i < participants.length; i++) {
      if (String(participants[i].id) === String(contactId)) return true
    }
    return false
  }

  // Keyed by id+color: the same user can be on the call from two sessions
  // (e.g. a Mac and this machine), each with its own color and both logged
  // as "(local)" when it's this account.
  function upsertParticipant(p) {
    var list = participants.slice()
    for (var i = 0; i < list.length; i++) {
      if (list[i].id === p.id && list[i].color === p.color) {
        list[i] = p
        participants = list
        return false
      }
    }
    list.push(p)
    // Local user first, then join order.
    list.sort(function(a, b) { return (b.local ? 1 : 0) - (a.local ? 1 : 0) })
    participants = list
    return true
  }

  // Leave lines carry no color, so drop the most recently added entry with
  // that id — exact for normal calls (one entry per id), and the sane
  // heuristic when the same user is on from several sessions.
  function removeParticipant(id) {
    var list = participants.slice()
    for (var i = list.length - 1; i >= 0; i--) {
      if (String(list[i].id) === String(id)) {
        list.splice(i, 1)
        break
      }
    }
    participants = list
  }

  function callAndShare(contact) {
    _pendingShare = true
    _pendingShareUntil = Date.now() + 60000
    callContact(contact)
  }

  function newCall() {
    if (callState !== "idle") { flashStatus("Already in a call"); return }
    if (callProcess.running) { flashStatus("Already placing a call"); return }
    _copyAfterNew = false
    runCall(["tuple", "new"])
    flashStatus("Entering your personal room…")
  }

  // "Enter personal room and copy link" in one action.
  function enterPersonalRoom() {
    if (callState !== "idle") { flashStatus("Already in a call"); return }
    if (callProcess.running) { flashStatus("Already placing a call"); return }
    _copyAfterNew = true
    runCall(["tuple", "new"])
    flashStatus("Entering your personal room…")
  }

  function joinUrl(url) {
    if (callState !== "idle") { flashStatus("Already in a call"); return }
    if (callProcess.running) { flashStatus("Already placing a call"); return }
    if (!url) return
    lastCallUrl = url
    runCall(["tuple", "join", String(url)])
    flashStatus("Joining call…")
  }

  function joinFromClipboard() { joinUrl(clipboardUrl) }

  function copyUrl(url) {
    if (!url) return
    Util.execArgv(["wl-copy", String(url)])
    flashStatus("Link copied")
  }

  function checkClipboard() {
    if (clipProcess.running) return
    clipProcess.running = true
  }

  function capturePersonalUrl(stdout) {
    var url = Model.personalUrlFrom(stdout)
    if (url === "") return
    personalUrl = url
    Quickshell.execDetached(["bash", "-lc", 'mkdir -p "$1" && printf %s "$2" > "$3"', "bash", stateDir, url, stateDir + "/personal-url"])
    if (_copyAfterNew) copyUrl(url)
    _copyAfterNew = false
  }

  function endCall() { enqueue(["tuple", "end"], "end") }
  function share() { enqueue(["tuple", "share"], "share-on") }
  function unshare() { enqueue(["tuple", "unshare"], "share-off") }
  function toggleShare() { sharing ? unshare() : share() }
  function mute() { enqueue(["tuple", "mute"], "mute-on") }
  function unmute() { enqueue(["tuple", "unmute"], "mute-off") }
  function toggleMute() { muted ? unmute() : mute() }
  function startDaemon() { enqueue(["tuple", "on"], "daemon"); flashStatus("Starting Tuple daemon…") }
  function stopDaemon() { enqueue(["tuple", "off"], "daemon"); flashStatus("Stopping Tuple daemon…") }

  // One-shot event cues (call connected/ended, peer join/leave, reactions).
  function playCue(name) {
    if (!eventSounds) return
    cueProcess.running = false
    cueProcess.command = ["pw-play", soundsDir + "/" + name]
    cueProcess.running = true
  }

  function speakerTest() {
    cueProcess.running = false
    cueProcess.command = ["pw-play", soundsDir + "/speaker-test.wav"]
    cueProcess.running = true
    flashStatus("Playing speaker test…")
  }

  function dismissRemoteBusy() {
    remoteBusy = false
    remoteBusyReset.stop()
  }

  function flashStatus(text) {
    actionStatus = text
    actionStatusTimer.restart()
  }

  // ---- Command queue ---------------------------------------------------------

  function enqueue(argv, tag) {
    _queue.push({ argv: argv, tag: tag })
    _queue = _queue // reassign so `busy` bindings see the change
    pump()
  }

  function pump() {
    if (cmdProcess.running || _queue.length === 0) return
    var next = _queue.shift()
    _queue = _queue
    _current = next
    _cmdOutput = ""
    _cmdError = ""
    cmdProcess.command = next.argv
    cmdProcess.running = true
  }

  function handleCommandExit(tag, exitCode, stdout, stderr) {
    var failed = exitCode !== 0
    if (failed && tag !== "fav" && tag !== "fav-restore") {
      lastError = elide(stderr || stdout || _current.argv.join(" ") + " failed")
    }
    if (tag === "end") {
      if (callState === "in-call") playCue("disconnected.mp3")
      callState = "idle"
      callStartedAt = 0
      lastCallUrl = ""
      participants = []
      sharing = false
      muted = false
      stopRing()
      delayedRefresh.restart()
    } else if (tag === "share-on" && !failed) sharing = true
    else if (tag === "share-off" && !failed) sharing = false
    else if (tag === "mute-on" && !failed) muted = true
    else if (tag === "mute-off" && !failed) muted = false
    else if (tag === "daemon") delayedRefresh.restart()
    else if (tag === "fav-restore" && _queue.length === 0) clearRestoreFile()
  }

  function runRestore() {
    var steps = _pendingRestore
    _pendingRestore = []
    for (var i = 0; i < steps.length; i++) enqueue(steps[i], "fav-restore")
    if (steps.length === 0) clearRestoreFile()
  }

  // ---- Favorite-dance crash insurance ---------------------------------------

  // If the shell dies between the dance and the restore, the favorites list
  // would stay mangled. Persist the restore steps first; replay them on the
  // next service start.
  function writeRestoreFile(steps) {
    Quickshell.execDetached(["bash", "-lc", 'mkdir -p "$1" && printf %s "$2" > "$3"', "bash", stateDir, JSON.stringify(steps), restorePath])
  }

  function clearRestoreFile() {
    Quickshell.execDetached(["rm", "-f", restorePath])
  }

  FileView {
    path: root.stateDir + "/personal-url"
    printErrors: false
    onLoaded: {
      var url = String(text() || "").trim()
      if (root.personalUrl === "" && url.indexOf("https://") === 0) root.personalUrl = url
    }
  }

  Process {
    id: clipProcess
    running: false
    command: ["bash", "-lc", "wl-paste -n 2>/dev/null | head -c 2048"]
    stdout: StdioCollector {
      id: clipStdout
      waitForEnd: true
    }
    onExited: root.clipboardUrl = Model.callUrlFrom(String(clipStdout.text || ""))
  }

  FileView {
    path: root.restorePath
    printErrors: false
    onLoaded: {
      try {
        var steps = JSON.parse(text())
        for (var i = 0; i < steps.length; i++) root.enqueue(steps[i], "fav-restore")
      } catch (e) {}
      if (root._queue.length === 0) root.clearRestoreFile()
    }
  }

  // ---- Incoming calls via the daemon log ------------------------------------

  function handleLogLine(line) {
    var joined = Model.participantFrom(line)
    if (joined) {
      var isNew = upsertParticipant(joined)
      // Join chime for peers arriving after us (not our own session rows,
      // which are covered by the connected tone).
      if (isNew && !joined.local && !_replaying && callState === "in-call") playCue("connected.mp3")
      return
    }
    var leftId = Model.participantLeftFrom(line)
    if (leftId) {
      removeParticipant(leftId)
      if (!_replaying && callState === "in-call") playCue("disconnected.mp3")
      return
    }
    if (String(line).indexOf("OnCallSoundReaction") !== -1 && !_replaying) {
      var reaction = Model.reactionFrom(line)
      if (reaction !== "") playCue(reaction)
      return
    }
    var event = Model.classifyLogLine(line)
    if (event === "incoming") {
      if (callState === "ringing") return
      callState = "ringing"
      if (_replaying) return
      startRing()
      if (notifyOnIncoming) {
        Util.execArgv(["omarchy-notification-send", "--app-name", "Tuple", "-u", "critical", "-t", String(ringTimeoutSec * 1000), "Incoming Tuple call", "Answer or decline in the Tuple popup"])
      }
    } else if (event === "started") {
      if (callState !== "in-call" && !_replaying) playCue("connected.mp3")
      callState = "in-call"
      dialing = false
      remoteBusy = false
      if (callStartedAt === 0) callStartedAt = Model.logLineTime(line) || Date.now()
      stopRing()
      if (_pendingShare && Date.now() < _pendingShareUntil) share()
      _pendingShare = false
      delayedRefresh.restart()
    } else if (event === "ended") {
      if (callState === "in-call" && !_replaying) playCue("disconnected.mp3")
      callState = "idle"
      dialing = false
      callStartedAt = 0
      lastCallUrl = ""
      participants = []
      stopRing()
      sharing = false
      muted = false
      _pendingShare = false
      delayedRefresh.restart()
    }
  }

  // ---- Ringtone --------------------------------------------------------------

  function startRing() {
    _ringing = true
    ringTimeout.restart()
    if (!ringProcess.running) {
      ringProcess.command = ["pw-play", ringtonePath]
      ringProcess.running = true
    }
  }

  function stopRing() {
    _ringing = false
    dialing = false
    ringTimeout.stop()
    ringProcess.running = false
  }

  // ---- Timers ----------------------------------------------------------------

  Timer {
    interval: root.refreshIntervalSec * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    // Fast ramp at shell start until the first successful poll lands.
    id: startupRamp
    property int ticks: 0
    interval: 2000
    repeat: true
    running: true
    onTriggered: {
      ticks += 1
      if (root.everPolled || ticks >= 15) startupRamp.running = false
      else root.refresh()
    }
  }

  Timer {
    id: delayedRefresh
    interval: 800
    repeat: false
    onTriggered: root.refresh()
  }

  Timer {
    // A hung `tuple ls` (daemon mid-restart) would otherwise stop polling.
    id: pollWatchdog
    interval: 15000
    repeat: false
    onTriggered: if (lsProcess.running) lsProcess.running = false
  }

  Timer {
    id: actionStatusTimer
    interval: 3000
    repeat: false
    onTriggered: root.actionStatus = ""
  }

  Timer {
    // Give the outgoing ring a moment to establish before the favorites list
    // is put back the way it was.
    id: restoreTimer
    interval: 2500
    repeat: false
    onTriggered: root.runRestore()
  }

  Timer {
    id: ringTimeout
    interval: root.ringTimeoutSec * 1000
    repeat: false
    onTriggered: {
      root.stopRing()
      // An unanswered outgoing ring adds the callee as a pending peer at
      // ring time; drop that if the call never connected.
      if (root.callState === "idle") root.participants = []
    }
  }

  Timer {
    id: tailRespawn
    interval: 3000
    repeat: false
    onTriggered: tailProcess.running = true
  }

  // ---- Processes -------------------------------------------------------------

  Process {
    id: lsProcess
    running: false
    command: []
    stdout: StdioCollector { id: lsStdout; waitForEnd: true; onStreamFinished: root._lsOutput = text }
    stderr: StdioCollector { id: lsStderr; waitForEnd: true; onStreamFinished: root._lsError = text }
    onExited: function(exitCode) {
      pollWatchdog.stop()
      root.applyContactList(exitCode, String(lsStdout.text || root._lsOutput || ""), String(lsStderr.text || root._lsError || ""))
    }
  }

  Process {
    id: cmdProcess
    running: false
    command: []
    stdout: StdioCollector { id: cmdStdout; waitForEnd: true; onStreamFinished: root._cmdOutput = text }
    stderr: StdioCollector { id: cmdStderr; waitForEnd: true; onStreamFinished: root._cmdError = text }
    onExited: function(exitCode) {
      var tag = root._current ? root._current.tag : ""
      root.handleCommandExit(tag, exitCode, String(cmdStdout.text || root._cmdOutput || ""), String(cmdStderr.text || root._cmdError || ""))
      root._current = null
      root.pump()
    }
  }

  // While replaying log history at startup, state is reconstructed but side
  // effects (ringtone, notifications) are suppressed — otherwise an old
  // incoming-call line would ring on every shell reload.
  property bool _replaying: true

  Timer {
    id: replayDone
    interval: 2000
    repeat: false
    running: true
    onTriggered: root._replaying = false
  }

  Process {
    // tail -F survives the log not existing yet and rotation both; if it dies
    // anyway, respawn it. The 400 lines of history let the widget rebuild
    // call state after a shell or plugin reload mid-call.
    id: tailProcess
    running: true
    command: ["bash", "-lc", 'exec tail -n 400 -F "${XDG_DATA_HOME:-$HOME/.local/share}/tuple/0/log.txt" 2>/dev/null']
    stdout: SplitParser {
      onRead: function(line) { root.handleLogLine(line) }
    }
    onExited: {
      root._replaying = true
      replayDone.restart()
      tailRespawn.restart()
    }
  }

  Process {
    // Call placement runs here, apart from the serial queue: `tuple call`
    // and `tuple new` block until the call connects, is declined, or fails.
    id: callProcess
    running: false
    command: []
    stdout: SplitParser {
      // Raw chunks, not lines: the CLI's dialing text has no trailing
      // newline until the ring resolves.
      splitMarker: ""
      onRead: function(data) {
        root._callOut += String(data)
        var all = root._callOut
        if (all.indexOf("calling ") !== -1 || all.indexOf("call connecting") !== -1 || all.indexOf("call connected") !== -1) {
          root._callProgress = true
        }
        // Outgoing ringback while the other side is being rung (once per
        // call attempt).
        if (!root._dialedThisCall && all.indexOf("calling ") !== -1 && all.indexOf("call connected") === -1) {
          root._dialedThisCall = true
          root.dialing = true
          root.startRing()
        }
      }
    }
    stderr: StdioCollector { id: callStderr; waitForEnd: true }
    onExited: function(exitCode) {
      callWatchdog.stop()
      callProbe.stop()
      var out = root._callOut
      capturePersonalUrl(out)
      if (out.indexOf("no favorites online") !== -1) {
        root.stopRing()
        flashStatus("They're no longer online")
      } else if (exitCode === 0 && out.indexOf("call connected") !== -1) {
        root.callState = "in-call"
        if (root.callStartedAt === 0) root.callStartedAt = Date.now()
        root.remoteBusy = false
        root.stopRing()
      } else if (exitCode === 0 && root.dialing) {
        // Under the pty the CLI exits at ring start, handing the ring to
        // the daemon. Keep ringback and the "Calling…" state; the log tail
        // resolves it (connected/ended) or the ring timeout gives up.
      } else if (exitCode === 0) {
        // No call progress: the daemon silently drops the request when
        // another session of this account is already on a call, leaving a
        // phantom "joining" state behind ("already joining"/"already
        // pending" on retries). Flag it and cancel the phantom join.
        root.remoteBusy = true
        remoteBusyReset.restart()
        root.enqueue(["tuple", "end"], "cleanup")
      } else {
        root.stopRing()
        root.lastError = root.elide(String(callStderr.text || "") || out || "Call failed")
        root._copyAfterNew = false
      }
      delayedRefresh.restart()
    }
  }

  Timer {
    // The call CLI blocks forever when another session of this account is
    // on a call — the daemon silently drops the request into a phantom
    // "joining" state. If nothing has progressed a few seconds in, kill
    // the CLI, cancel the phantom join, and flag the other-device call.
    id: callProbe
    interval: 5000
    repeat: false
    onTriggered: {
      if (!callProcess.running || root._callProgress) return
      callProcess.running = false
      root.enqueue(["tuple", "end"], "cleanup")
      root.remoteBusy = true
      remoteBusyReset.restart()
    }
  }

  Timer {
    // There is no event for the other machine hanging up, so the inferred
    // state quietly expires; a fresh call attempt re-detects it if needed.
    id: remoteBusyReset
    interval: 120000
    repeat: false
    onTriggered: root.remoteBusy = false
  }

  Timer {
    // If the call CLI wedges (it blocks on an interactive prompt when the
    // stdin answer is not accepted), kill it and clear the daemon's pending
    // call so the widget never jams.
    id: callWatchdog
    interval: 75000
    repeat: false
    onTriggered: {
      if (!callProcess.running) return
      callProcess.running = false
      root.enqueue(["tuple", "end"], "end")
      root.flashStatus("Call attempt timed out")
    }
  }

  Process {
    id: cueProcess
    running: false
    command: []
  }

  Process {
    id: avatarProcess
    running: false
    command: []
    stdout: StdioCollector { id: avatarStdout; waitForEnd: true }
    onExited: {
      if (parseInt(String(avatarStdout.text).trim(), 10) > 0) {
        root.avatarsTick += 1
        // Reassign so Repeater delegates recreate and load the new files.
        root.contacts = root.contacts.slice()
      }
    }
  }

  Process {
    // One playthrough per launch; onExited re-arms while ringing, which loops
    // the tone without needing mpv.
    id: ringProcess
    running: false
    command: []
    onExited: if (root._ringing) ringProcess.running = true
  }
}
