import QtQuick
import QtQuick.Controls
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  moduleName: "john.tuple"
  ipcTarget: "john.tuple"
  manageIpc: false

  property int cursorIndex: 0
  property bool cursorActive: false
  property bool blinkOn: true
  property string filterQuery: ""
  property int nowTick: 0

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color accent: Color.accent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property color onlineGreen: "#3fb950"
  // Template image (PNG, shape in the alpha channel) recolored to the theme.
  // Defaults to the bundled Tuple mark; iconPath overrides it.
  readonly property string iconPath: String(setting("iconPath", ""))
  readonly property url iconUrl: iconPath !== "" ? "file://" + iconPath : Qt.resolvedUrl("assets/tuple-icon.png")
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property bool inCallView: tuple.phase === "in-call"
  readonly property string copyableUrl: tuple.lastCallUrl !== "" ? tuple.lastCallUrl : tuple.personalUrl
  readonly property var filteredContacts: Model.filterContacts(tuple.contacts, root.filterQuery)
  readonly property var filteredFavorites: filteredContacts.filter(function(c) { return c.favorite })
  readonly property var filteredOthers: filteredContacts.filter(function(c) { return !c.favorite })
  readonly property var addableContacts: tuple.contacts.filter(function(c) { return c.online && !tuple.isParticipant(c.id) })
  readonly property int inCallContactStart: 2 // after mic + share

  readonly property string elapsedText: {
    var _ = root.nowTick
    if (tuple.callStartedAt === 0) return "just now"
    var mins = Math.floor((Date.now() - tuple.callStartedAt) / 60000)
    if (mins < 1) return "just now"
    return mins + "m ago"
  }

  readonly property string statusMeta: {
    if (tuple.phase === "off") return "Daemon off — you appear unavailable"
    if (tuple.phase === "ringing") return "Incoming call…"
    if (tuple.dialing) return "Calling…"
    if (tuple.phase === "in-call") return (tuple.sharing ? "In call · sharing screen · started " : "In call · started ") + root.elapsedText
    if (tuple.remoteBusy) return "In a call on another device"
    if (!tuple.everPolled) return "Checking…"
    return tuple.onlineCount + " of " + tuple.contacts.length + " contacts online"
  }

  // One flat list of keyboard-cursor targets, rebuilt whenever the panel's
  // contents change. Rows find themselves by index offsets below.
  readonly property var targets: {
    var t = []
    if (root.inCallView) {
      t.push({ kind: "mic" })
      t.push({ kind: "share" })
      for (var k = 0; k < root.addableContacts.length; k++) t.push({ kind: "contact", contact: root.addableContacts[k] })
      if (root.copyableUrl !== "") t.push({ kind: "copy" })
      t.push({ kind: "leave" })
      return t
    }
    if (!tuple.daemonUp && tuple.everPolled) t.push({ kind: "daemon" })
    if (tuple.remoteBusy) t.push({ kind: "dismissbusy" })
    t.push({ kind: "personal" })
    for (var r = 0; r < tuple.rooms.length; r++) t.push({ kind: "room", room: tuple.rooms[r] })
    if (tuple.clipboardUrl !== "") t.push({ kind: "clipboard" })
    for (var i = 0; i < root.filteredFavorites.length; i++) t.push({ kind: "contact", contact: root.filteredFavorites[i] })
    for (var j = 0; j < root.filteredOthers.length; j++) t.push({ kind: "contact", contact: root.filteredOthers[j] })
    return t
  }

  function indexOfKind(kind) {
    for (var i = 0; i < root.targets.length; i++) if (root.targets[i].kind === kind) return i
    return -1
  }

  readonly property int favTargetStart: {
    var n = 0
    for (var i = 0; i < root.targets.length; i++) {
      if (root.targets[i].kind === "contact") return i
    }
    return root.targets.length
  }
  readonly property int othersTargetStart: favTargetStart + filteredFavorites.length
  readonly property int roomTargetStart: {
    for (var i = 0; i < root.targets.length; i++) if (root.targets[i].kind === "room") return i
    return -1
  }

  function moveCursor(dx, dy) {
    cursorActive = true
    var delta = dy !== 0 ? dy : dx
    cursorIndex = Math.max(0, Math.min(targets.length - 1, cursorIndex + delta))
  }

  function setCursor(index) {
    cursorActive = true
    cursorIndex = index
  }

  function activateCursor() {
    if (cursorIndex < 0 || cursorIndex >= targets.length) return
    var target = targets[cursorIndex]
    if (target.kind === "daemon") tuple.startDaemon()
    else if (target.kind === "dismissbusy") tuple.dismissRemoteBusy()
    else if (target.kind === "personal") tuple.enterPersonalRoom()
    else if (target.kind === "room") tuple.joinUrl(target.room.url)
    else if (target.kind === "clipboard") tuple.joinFromClipboard()
    else if (target.kind === "contact") tuple.callContact(target.contact)
    else if (target.kind === "mic") tuple.toggleMute()
    else if (target.kind === "share") tuple.toggleShare()
    else if (target.kind === "copy") tuple.copyUrl(root.copyableUrl)
    else if (target.kind === "leave") tuple.endCall()
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    cursorActive = false
    cursorIndex = 0
    if (panelFlick) panelFlick.contentY = 0
    tuple.refresh()
    tuple.checkClipboard()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }
  onInCallViewChanged: { cursorIndex = 0; cursorActive = false }

  Service {
    id: tuple
    settings: root.settings
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { tuple.refresh(); return "ok" }
    function status(): string { return tuple.phase }
    function debug(): string {
      return JSON.stringify({
        phase: tuple.phase, callState: tuple.callState, remoteBusy: tuple.remoteBusy,
        lastError: tuple.lastError, actionStatus: tuple.actionStatus,
        rooms: tuple.rooms.length, personalUrl: tuple.personalUrl !== ""
      })
    }
    function endCall(): string { tuple.endCall(); return "ok" }
    function soundcheck(): string { tuple.speakerTest(); return "ok" }
  }

  Timer {
    interval: 450
    repeat: true
    running: tuple.phase === "ringing"
    onTriggered: root.blinkOn = !root.blinkOn
    onRunningChanged: root.blinkOn = true
  }

  Timer {
    interval: 30000
    repeat: true
    running: root.inCallView && root.opened
    triggeredOnStart: true
    onTriggered: root.nowTick += 1
  }

  // Renders iconPath as a template image tinted like the glyph would be —
  // same idiom the bar uses for symbolic tray icons.
  component TintedIcon: Item {
    property color tint: root.foreground

    Image {
      id: tintSource
      anchors.fill: parent
      source: root.iconUrl
      visible: false
      fillMode: Image.PreserveAspectFit
      sourceSize: Qt.size(76, 76)
      smooth: true
    }

    MultiEffect {
      anchors.fill: parent
      source: tintSource
      visible: tintSource.status === Image.Ready
      // Colorization is luminance-based, so lift the source to white first —
      // macOS-style templates are black shapes and would otherwise stay dark.
      brightness: 1.0
      colorization: 1.0
      colorizationColor: parent.tint
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰏲"
    iconComponent: barIconImage
    dimmed: tuple.phase === "off"
    active: tuple.phase === "in-call" || (tuple.phase === "ringing" && root.blinkOn)
    activeColor: tuple.phase === "ringing" ? (root.bar ? root.bar.urgent : Color.urgent) : Color.accent
    tooltipText: "Tuple — " + root.statusMeta
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) tuple.refresh()
      else if (buttonCode === Qt.MiddleButton) tuple.newCall()
      else root.toggle()
    }

    Component {
      id: barIconImage
      TintedIcon {
        tint: button.active && button.useActiveColor ? button.activeColor : button.foreground
      }
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(380))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(560))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: searchField.activeFocus
      onMoveRequested: function(dx, dy) {
        if (!root.cursorActive) { root.cursorActive = true; return }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: if (root.cursorActive) root.activateCursor()
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        if (t === "r" || t === "R") tuple.refresh()
        else if (t === "n" || t === "N") tuple.newCall()
        else if (t === "e" || t === "E") tuple.endCall()
        else if ((t === "m" || t === "M") && root.inCallView) tuple.toggleMute()
        else if ((t === "s" || t === "S") && root.inCallView) tuple.toggleShare()
        else if (t === "/" && !root.inCallView) searchField.forceActiveFocus()
      }

      Flickable {
        id: panelFlick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        Column {
          id: column
          width: panelFlick.width
          spacing: Style.space(12)

          PanelHero {
            id: hero
            width: parent.width
            title: "Tuple"
            meta: root.statusMeta
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconComponent: Component {
              Item {
                readonly property color heroTint: tuple.phase === "ringing" ? root.urgent : (tuple.phase === "in-call" ? root.accent : (tuple.phase === "off" ? root.dim : root.foreground))
                implicitWidth: Style.font.display
                implicitHeight: Style.font.display

                TintedIcon {
                  anchors.fill: parent
                  tint: parent.heroTint
                }
              }
            }
            trailingControl: Component {
              Row {
                spacing: Style.space(4)

                PanelActionButton {
                  iconText: "󰓃"
                  tooltipText: "Sound check — play the speaker test"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: tuple.speakerTest()
                }

                PanelActionButton {
                  iconText: "󰑐"
                  tooltipText: "Refresh contacts"
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  enabled: !tuple.refreshing
                  onClicked: tuple.refresh()
                }
              }
            }
          }

          Text {
            visible: tuple.actionStatus !== "" || tuple.lastError !== ""
            width: parent.width
            text: tuple.actionStatus !== "" ? tuple.actionStatus : tuple.lastError
            color: tuple.lastError !== "" && tuple.actionStatus === "" ? root.urgent : root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }

          // ---- In-call view: call control deck ----

          Column {
            visible: root.inCallView
            width: parent.width
            spacing: Style.space(14)

            Row {
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(10)

              Button {
                iconText: tuple.muted ? "󰍭" : "󰍬"
                bordered: true
                iconSize: Style.font.iconLarge
                hasCursor: root.cursorActive && root.cursorIndex === root.indexOfKind("mic")
                foreground: tuple.muted ? root.urgent : root.accent
                fontFamily: root.fontFamily
                tooltipText: tuple.muted ? "Unmute microphone" : "Mute microphone"
                onClicked: tuple.toggleMute()
                onHovered: function(on) { if (on) root.setCursor(root.indexOfKind("mic")) }
              }

              Button {
                iconText: "󰍹"
                bordered: true
                iconSize: Style.font.iconLarge
                hasCursor: root.cursorActive && root.cursorIndex === root.indexOfKind("share")
                foreground: tuple.sharing ? root.accent : root.foreground
                fontFamily: root.fontFamily
                tooltipText: tuple.sharing ? "Stop sharing screen" : "Share screen"
                onClicked: tuple.toggleShare()
                onHovered: function(on) { if (on) root.setCursor(root.indexOfKind("share")) }
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(6)

              PanelSectionHeader {
                text: tuple.participants.length + " IN CALL"
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Repeater {
                model: tuple.participants
                Item {
                  required property var modelData
                  width: parent.width
                  height: participantRow.implicitHeight + Style.space(6)

                  RowLayout {
                    id: participantRow
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(10)
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(8)

                    Avatar {
                      readonly property var known: root.contactById(modelData.id)
                      contact: known ? known : ({ name: modelData.local ? "You" : ("User " + modelData.id), email: "", online: true })
                      size: Style.space(22)
                      badgeColor: root.participantColor(modelData.color)
                      Layout.alignment: Qt.AlignVCenter
                    }

                    Text {
                      Layout.fillWidth: true
                      text: tuple.participantName(modelData)
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      elide: Text.ElideRight
                    }
                  }
                }
              }

              Text {
                visible: tuple.participants.length <= 1
                width: parent.width
                text: "Waiting for others to join…"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                horizontalAlignment: Text.AlignHCenter
              }
            }

            Column {
              visible: root.addableContacts.length > 0
              width: parent.width
              spacing: Style.space(6)

              PanelSectionHeader {
                text: "ADD PEOPLE"
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Repeater {
                model: root.addableContacts
                ContactRow {
                  required property var modelData
                  required property int index
                  width: parent.width
                  contact: modelData
                  addMode: true
                  targetIndex: root.inCallContactStart + index
                }
              }
            }

            Row {
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(10)

              Button {
                visible: root.copyableUrl !== ""
                text: "Copy link"
                iconText: "󰌷"
                bordered: true
                hasCursor: root.cursorActive && root.cursorIndex === root.indexOfKind("copy")
                foreground: root.foreground
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: tuple.copyUrl(root.copyableUrl)
                onHovered: function(on) { if (on) root.setCursor(root.indexOfKind("copy")) }
              }

              Button {
                text: "Leave"
                iconText: "󰏸"
                bordered: true
                hasCursor: root.cursorActive && root.cursorIndex === root.indexOfKind("leave")
                foreground: root.urgent
                accent: root.urgent
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                onClicked: tuple.endCall()
                onHovered: function(on) { if (on) root.setCursor(root.indexOfKind("leave")) }
              }
            }
          }

          // ---- Idle view: search, rooms, contacts ----

          Column {
            visible: !root.inCallView
            width: parent.width
            spacing: Style.space(12)

            TextField {
              id: searchField
              width: parent.width
              placeholderText: "Search people…  ( / )"
              foreground: root.foreground
              text: root.filterQuery
              onTextChanged: root.filterQuery = text
              Keys.onEscapePressed: {
                if (text !== "") text = ""
                else keyCatcher.forceActiveFocus()
              }
              onAccepted: {
                keyCatcher.forceActiveFocus()
                if (root.favTargetStart < root.targets.length) {
                  root.setCursor(root.favTargetStart)
                  root.activateCursor()
                }
              }
            }

            DaemonRow {
              visible: !tuple.daemonUp && tuple.everPolled
              width: parent.width
            }

            BusyBanner {
              visible: tuple.remoteBusy
              width: parent.width
            }

            PersonalRoomRow { width: parent.width }

            Repeater {
              model: tuple.rooms
              ActionRow {
                required property var modelData
                required property int index
                width: parent.width
                glyph: "󰡉"
                title: modelData.name ? modelData.name : modelData.url
                caption: "Join room"
                targetIndex: root.roomTargetStart + index
                onActivated: tuple.joinUrl(modelData.url)
              }
            }

            ClipboardRow {
              visible: tuple.clipboardUrl !== ""
              width: parent.width
            }

            PanelSeparator { foreground: root.foreground }

            Column {
              visible: root.filteredFavorites.length > 0
              width: parent.width
              spacing: Style.space(6)

              PanelSectionHeader {
                text: "FAVORITES"
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Repeater {
                model: root.filteredFavorites
                ContactRow {
                  required property var modelData
                  required property int index
                  width: parent.width
                  contact: modelData
                  targetIndex: root.favTargetStart + index
                }
              }
            }

            Column {
              visible: root.filteredOthers.length > 0
              width: parent.width
              spacing: Style.space(6)

              PanelSectionHeader {
                text: "CONTACTS"
                foreground: root.foreground
                fontFamily: root.fontFamily
              }

              Repeater {
                model: root.filteredOthers
                ContactRow {
                  required property var modelData
                  required property int index
                  width: parent.width
                  contact: modelData
                  targetIndex: root.othersTargetStart + index
                }
              }
            }

            Text {
              visible: root.filteredContacts.length === 0
              width: parent.width
              text: root.filterQuery !== "" ? "No matches." : (tuple.phase === "off" ? "Start the daemon to see contacts." : (tuple.everPolled ? "No contacts found." : "Loading contacts…"))
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
              horizontalAlignment: Text.AlignHCenter
            }
          }
        }
      }
    }
  }

  function hueFor(name) {
    var sum = 0
    for (var i = 0; i < name.length; i++) sum = (sum + name.charCodeAt(i) * 31) % 360
    return sum / 360
  }

  function contactById(id) {
    for (var i = 0; i < tuple.contacts.length; i++) {
      if (String(tuple.contacts[i].id) === String(id)) return tuple.contacts[i]
    }
    return null
  }

  component Avatar: Item {
    id: avatarRoot
    property var contact: null
    property real size: Style.space(26)
    property color badgeColor: root.onlineGreen
    property bool showBadge: true
    // Dims the picture only — the presence badge must stay fully opaque.
    property bool dimmed: false
    readonly property string name: contact ? contact.name : "?"
    readonly property bool online: contact ? contact.online === true : false

    implicitWidth: size
    implicitHeight: size

    Rectangle {
      // Initials fallback — hidden once the photo is up so it can never
      // bleed through a gravatar with an alpha channel.
      anchors.fill: parent
      radius: width / 2
      visible: avatarImage.status !== Image.Ready
      opacity: avatarRoot.dimmed ? 0.55 : 1.0
      color: Qt.hsla(root.hueFor(avatarRoot.name), 0.35, 0.38, 1)

      Text {
        anchors.centerIn: parent
        text: avatarRoot.name.charAt(0).toUpperCase()
        color: "#f2f2f2"
        font.family: root.fontFamily
        font.pixelSize: avatarRoot.size * 0.5
        font.bold: true
      }
    }

    Image {
      id: avatarImage
      anchors.fill: parent
      source: avatarRoot.contact ? "file://" + tuple.avatarPath(avatarRoot.contact.email) : ""
      visible: false
      cache: false
      asynchronous: true
      fillMode: Image.PreserveAspectCrop
      sourceSize: Qt.size(200, 200)
    }

    MultiEffect {
      anchors.fill: parent
      source: avatarImage
      visible: avatarImage.status === Image.Ready
      opacity: avatarRoot.dimmed ? 0.55 : 1.0
      maskEnabled: true
      maskSource: avatarMask
    }

    Item {
      id: avatarMask
      anchors.fill: parent
      layer.enabled: true
      visible: false
      Rectangle { anchors.fill: parent; radius: width / 2; color: "black" }
    }

    Rectangle {
      visible: avatarRoot.showBadge
      width: Style.space(9)
      height: width
      radius: width / 2
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      color: avatarRoot.online ? avatarRoot.badgeColor : root.dim
      border.width: 2
      border.color: Color.popups.background
    }
  }

  function participantColor(name) {
    var known = ["red", "green", "blue", "purple", "indigo", "orange", "pink", "teal", "cyan", "magenta", "yellow", "gold", "violet", "salmon", "coral", "olive", "turquoise", "orchid", "plum", "crimson", "lime"]
    return known.indexOf(name) !== -1 ? name : root.accent
  }

  component ContactRow: CursorSurface {
    id: contactRow
    property var contact: null
    property int targetIndex: 0
    property bool addMode: false
    readonly property bool online: contact ? contact.online === true : false
    readonly property bool showActions: online

    hasCursor: root.cursorActive && root.cursorIndex === targetIndex
    foreground: root.foreground

    implicitHeight: Math.max(contactContent.implicitHeight, Style.space(34)) + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: contactRow.online ? Qt.PointingHandCursor : Qt.ArrowCursor
      onEntered: root.setCursor(contactRow.targetIndex)
      onClicked: tuple.callContact(contactRow.contact)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)

      Avatar {
        contact: contactRow.contact
        dimmed: !contactRow.online
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        id: contactContent
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          Layout.fillWidth: true
          text: contactRow.contact ? contactRow.contact.name : ""
          color: contactRow.online ? root.foreground : root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        Text {
          Layout.fillWidth: true
          text: contactRow.contact ? (contactRow.online ? contactRow.contact.status : "unavailable") : ""
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      // Row controls: a Call/Add pill plus call-and-share.
      Button {
        visible: contactRow.showActions
        text: contactRow.addMode ? "Add" : "Call"
        iconText: "󰏲"
        bordered: true
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.bodySmall
        Layout.alignment: Qt.AlignVCenter
        onClicked: tuple.callContact(contactRow.contact)
      }

      PanelActionButton {
        visible: contactRow.showActions && !contactRow.addMode
        iconText: "󰍹"
        tooltipText: "Call & share screen"
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onClicked: tuple.callAndShare(contactRow.contact)
      }
    }
  }

  component ActionRow: CursorSurface {
    id: actionRow
    property string glyph: ""
    property string title: ""
    property string caption: ""
    property string trailingGlyph: ""
    property string trailingTooltip: ""
    property bool showTrailing: false
    property int targetIndex: 0
    signal activated()
    signal trailingActivated()

    hasCursor: root.cursorActive && root.cursorIndex === targetIndex
    foreground: root.foreground

    implicitHeight: actionContent.implicitHeight + Style.spacing.rowPaddingX

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.setCursor(actionRow.targetIndex)
      onClicked: actionRow.activated()
    }

    RowLayout {
      id: actionContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(8)

      Text {
        text: actionRow.glyph
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.icon
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)

        Text {
          Layout.fillWidth: true
          text: actionRow.title
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
        }

        Text {
          Layout.fillWidth: true
          visible: actionRow.caption !== ""
          text: actionRow.caption
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
        }
      }

      PanelActionButton {
        visible: actionRow.showTrailing
        iconText: actionRow.trailingGlyph
        tooltipText: actionRow.trailingTooltip
        foreground: root.foreground
        fontFamily: root.fontFamily
        Layout.alignment: Qt.AlignVCenter
        onClicked: actionRow.trailingActivated()
      }
    }
  }

  component BusyBanner: CursorSurface {
    id: busyBanner
    hasCursor: root.cursorActive && root.cursorIndex === root.indexOfKind("dismissbusy")
    foreground: root.foreground
    bordered: true

    implicitHeight: busyContent.implicitHeight + Style.space(16)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      onEntered: root.setCursor(root.indexOfKind("dismissbusy"))
      onClicked: tuple.dismissRemoteBusy()
    }

    RowLayout {
      id: busyContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      spacing: Style.space(10)

      Text {
        text: "󰏲"
        color: root.urgent
        font.family: root.fontFamily
        font.pixelSize: Style.font.iconLarge
        Layout.alignment: Qt.AlignVCenter
      }

      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(2)

        Text {
          Layout.fillWidth: true
          text: "You're already in a call on another device"
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
          wrapMode: Text.WordWrap
        }

        Text {
          Layout.fillWidth: true
          text: "You can't have two active Tuple calls at once. Leave the call on your other machine, then try again here. Click to dismiss."
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }
    }
  }

  component PersonalRoomRow: ActionRow {
    glyph: "󰋜"
    title: "Your personal room"
    caption: "Enter and copy link"
    trailingGlyph: "󰆏"
    trailingTooltip: "Copy room link"
    showTrailing: tuple.personalUrl !== ""
    targetIndex: root.indexOfKind("personal")
    onActivated: tuple.enterPersonalRoom()
    onTrailingActivated: tuple.copyUrl(tuple.personalUrl)
  }

  component ClipboardRow: ActionRow {
    glyph: "󰌷"
    title: "Join call from clipboard"
    caption: tuple.clipboardUrl
    targetIndex: root.indexOfKind("clipboard")
    onActivated: tuple.joinFromClipboard()
  }

  component DaemonRow: ActionRow {
    glyph: "󰐥"
    title: "Start Tuple daemon"
    caption: "Go online and accept incoming calls"
    targetIndex: root.indexOfKind("daemon")
    onActivated: tuple.startDaemon()
  }
}
