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

// Classify one daemon log line (~/.local/share/tuple/0/log.txt). Patterns come
// from strings in the tuple binary; order matters — "Incoming Call (accepted)"
// must not be swallowed by the bare "Incoming Call" ring pattern.
var STARTED_RE = /incoming_accepted|Incoming Call \(accepted\)|accepting call|answering call with|call connected|adding user to call/
// "invalidating call" is what a real `tuple end` logs (Caller.cpp) — the
// binary's "call ended" string never appeared in a live test.
var ENDED_RE = /call ended|call_ended|invalidating call|Incoming Call \(rejected\)|denying incoming call|incoming call already rejected|ignoring incoming call/
var INCOMING_RE = /CreateIncomingCall|incoming_call|Incoming Call/

function classifyLogLine(line) {
  var text = String(line || "")
  if (STARTED_RE.test(text)) return "started"
  if (ENDED_RE.test(text)) return "ended"
  if (INCOMING_RE.test(text)) return "incoming"
  return null
}
