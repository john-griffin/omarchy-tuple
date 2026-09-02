// Pure, Qt-free helpers for the Tuple plugin. Kept free of Qt types so the
// parsing logic can be exercised directly with node.

// `tuple ls` lines look like:
//   12345 Jane Doe <jane@example.com> [unavailable] (favorite)
var CONTACT_LINE = /^\s*(\d+)\s+(.+?)\s+<([^>]+)>\s+\[([^\]]+)\](\s+\(favorite\))?\s*$/

function parseContacts(raw) {
  var contacts = []
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var match = CONTACT_LINE.exec(lines[i])
    if (!match) continue
    var status = match[4].trim()
    contacts.push({
      id: match[1],
      name: match[2].trim(),
      email: match[3].trim(),
      status: status,
      online: status !== "unavailable",
      favorite: !!match[5]
    })
  }
  return sortContacts(contacts)
}

function sortContacts(contacts) {
  return contacts.slice().sort(function(a, b) {
    if (a.online !== b.online) return a.online ? -1 : 1
    if (a.favorite !== b.favorite) return a.favorite ? -1 : 1
    return a.name.localeCompare(b.name)
  })
}

function onlineCount(contacts) {
  var n = 0
  for (var i = 0; i < contacts.length; i++) if (contacts[i].online) n++
  return n
}

// `tuple call` takes no target argument — it rings online favorites. To call
// one specific contact, temporarily make them the only online favorite, call,
// then restore the original favorites. Returns the argv lists for both halves.
function favoriteDance(contacts, targetId) {
  var pre = []
  var post = []
  for (var i = 0; i < contacts.length; i++) {
    var c = contacts[i]
    if (String(c.id) === String(targetId)) {
      if (!c.favorite) {
        pre.push(["tuple", "favorite", String(c.id)])
        post.push(["tuple", "unfavorite", String(c.id)])
      }
    } else if (c.favorite && c.online) {
      pre.push(["tuple", "unfavorite", String(c.id)])
      post.push(["tuple", "favorite", String(c.id)])
    }
  }
  return { pre: pre, post: post }
}

function filterContacts(contacts, query) {
  var q = String(query || "").trim().toLowerCase()
  if (q === "") return contacts
  return contacts.filter(function(c) {
    return c.name.toLowerCase().indexOf(q) !== -1 || c.email.toLowerCase().indexOf(q) !== -1
  })
}

// `tuple new` prints "personal url: https://tuple.app/c/xxxx" on stdout.
function personalUrlFrom(text) {
  var match = /personal url:\s*(https:\/\/\S+)/.exec(String(text || ""))
  return match ? match[1] : ""
}

function callUrlFrom(text) {
  var match = /https:\/\/(?:[a-z]+\.)?tuple\.app\/c\/[A-Za-z0-9_-]+/.exec(String(text || ""))
  return match ? match[0] : ""
}

// Participants announce themselves in the daemon log as
//   "user 11 color Indigo (local)"  /  "user 13 color Cyan (peer)"
var PARTICIPANT_RE = /\buser (\d+) color (\w+)( \((?:local|peer)\))?\s*$/

function participantFrom(line) {
  var match = PARTICIPANT_RE.exec(String(line || ""))
  if (!match) return null
  return { id: match[1], color: match[2].toLowerCase(), local: !!match[3] && match[3].indexOf("local") !== -1 }
}

// Observed on a real call: "peer 13 removed (Requested)" and
// "EngineEvent: OnPeerRemoved (peer 13 reason=requested '')".
var PARTICIPANT_LEFT_RE = /peer (\d+) removed|OnPeerRemoved \(peer (\d+)|removing user (\d+)/

function participantLeftFrom(line) {
  var text = String(line || "")
  if (text.indexOf("ignoring") !== -1) return null
  var match = PARTICIPANT_LEFT_RE.exec(text)
  if (!match) return null
  return match[1] || match[2] || match[3]
}

// Best-effort mapping of a daemon OnCallSoundReaction line to a bundled
// sound file; the exact reaction_type wording is unverified, so match
// generously and return "" for anything unrecognized.
function reactionFrom(line) {
  var text = String(line || "").toLowerCase()
  if (text.indexOf("airhorn") !== -1 || text.indexOf("air_horn") !== -1) return "reaction-airhorn.mp3"
  if (text.indexOf("flute") !== -1 || text.indexOf("fail") !== -1) return "reaction-fail-flute.mp3"
  if (text.indexOf("trombone") !== -1 || text.indexOf("sad") !== -1) return "reaction-sad-trombone.mp3"
  return ""
}

// Log lines start with a UTC wall-clock timestamp: "20:38:39.186|pid|tid|…".
// Returns epoch ms for it (assuming within the last 24h), or 0.
function logLineTime(line) {
  var match = /^(\d{2}):(\d{2}):(\d{2})\.(\d{3})\|/.exec(String(line || ""))
  if (!match) return 0
  var now = new Date()
  var t = Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate(),
                   parseInt(match[1], 10), parseInt(match[2], 10), parseInt(match[3], 10), parseInt(match[4], 10))
  if (t > now.getTime() + 60000) t -= 86400000 // logged before UTC midnight
  return t
}

// Classify one daemon log line (~/.local/share/tuple/0/log.txt). Patterns come
// from strings in the tuple binary; order matters — "Incoming Call (accepted)"
// must not be swallowed by the bare "Incoming Call" ring pattern.
var STARTED_RE = /incoming_accepted|Incoming Call \(accepted\)|accepting call|answering call with|call connected|adding user to call/
// "invalidating call" is what a real `tuple end` logs (Caller.cpp); when the
// REMOTE side hangs up the only teardown marker is "sfu closed" — the
// binary's "call ended" string never appeared in any live test.
var ENDED_RE = /call ended|call_ended|invalidating call|sfu closed|Incoming Call \(rejected\)|denying incoming call|incoming call already rejected|ignoring incoming call/
var INCOMING_RE = /CreateIncomingCall|incoming_call|Incoming Call/

function classifyLogLine(line) {
  var text = String(line || "")
  if (STARTED_RE.test(text)) return "started"
  if (ENDED_RE.test(text)) return "ended"
  if (INCOMING_RE.test(text)) return "incoming"
  return null
}
