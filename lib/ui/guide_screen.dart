import 'package:material_ui/material_ui.dart';

/// One topic in the how-to guide: a heading, numbered steps, and notes.
class GuideTopic {
  const GuideTopic(this.icon, this.title, this.steps, {this.intro, this.notes = const []});
  final IconData icon;
  final String title;
  final String? intro;
  final List<String> steps;
  final List<String> notes;
}

const List<GuideTopic> guideTopics = [
  GuideTopic(
    Icons.flag_outlined,
    'First steps',
    [
      'Open Settings and set your Callsign, Team and Role. This is how others see you.',
      'Allow location when asked, so your position shows on the map and can be shared.',
      'Turn on "Keep running in the background" if you want to stay connected with the screen off. '
          'If the phone still drops the connection after sitting still, also turn on '
          '"Stop battery saving from pausing it".',
      'Connect to something: a TAK server, the Network mesh, or a radio. Each has its own topic below.',
    ],
    notes: ['"Share my position" under Position reporting switches your own reports on or off everywhere at once.'],
  ),
  GuideTopic(
    Icons.map_outlined,
    'Getting around the map',
    [
      'The buttons down the side of the map are, from the top: maps and offline areas, centre on my position, '
          'north up or heading up, add a point, draw a route or shape, select items to send together, and zoom in '
          'and out.',
      'Tap the centre button once to jump to your position and keep following it. Dragging the map stops following.',
      'Tap anything on the map (a teammate, a marker, a route) to open its details.',
    ],
    notes: [
      'Markers with a military type are drawn as standard frames: blue rectangle for friendly, red diamond for '
          'hostile, green square for neutral, yellow clover for unknown.',
    ],
  ),
  GuideTopic(
    Icons.add_location_alt_outlined,
    'Dropping markers',
    [
      'Tap "Add a point", then tap the map where it goes. Pressing and holding on the map does the same thing.',
      'Give it a name and choose what kind of point it is.',
      'Choose "Drop only" to keep it on your own map, or "Drop & share" to send it to everyone you are connected to.',
      '"Navigate only" and "Share & navigate" do the same and also start guiding you to the point.',
    ],
    notes: [
      'A marker you kept to yourself can be sent later: tap it and choose "Share".',
      'Deleting a marker you shared removes it for everyone. Deleting someone else\'s only removes it from your map.',
    ],
  ),
  GuideTopic(
    Icons.checklist,
    'Sending several items at once',
    [
      'Tap "Select items to send together" on the map. A bar appears along the bottom.',
      'Tap each marker, route or shape to pick it. Tap it again to let it go.',
      'To pick a group, tap the loop button in the bar and draw a loop around the items with your finger. '
          'The other button picks everything in view.',
      'Tap "Send", then choose "Send to everyone", "Send to chosen contacts" or "Make a data package".',
    ],
    notes: [
      'Sending to chosen contacts works for people heard through a TAK server or on the local network. '
          'Someone heard only by radio cannot be singled out; use "Send to everyone".',
      'The same menu can delete everything you picked.',
    ],
  ),
  GuideTopic(
    Icons.route_outlined,
    'Drawing routes and shapes',
    [
      'Tap "Draw a route or shape" and pick what to draw.',
      'Tap the map to add each point. The bar at the bottom can remove the last point or cancel.',
      'Tap "Done", give it a name, then "Save & share".',
    ],
  ),
  GuideTopic(
    Icons.navigation_outlined,
    'Navigating to a point',
    [
      'Tap a marker or a teammate and choose "Navigate". For a route the button reads "Follow route".',
      'For a new point, choose "Navigate only" or "Share & navigate" when you drop it.',
      'A bar on the map shows the distance and direction to it.',
      'Tap the close button on that bar to stop navigating.',
    ],
  ),
  GuideTopic(
    Icons.groups_outlined,
    'Team and chat',
    [
      'The Team tab lists everyone you can currently see, and the objectives on the map.',
      'Tap a person and choose "Show on map" to find them, or "Message" to chat with them alone.',
      'The Chat tab holds your conversations: everyone, groups, and one-to-one.',
    ],
    notes: [
      'Only the person who made a group can change who is in it.',
      'People drop off the list after they have been silent for the time set in "Remove silent contacts after".',
    ],
  ),
  GuideTopic(
    Icons.dns_outlined,
    'Connecting to a TAK server',
    [
      'Go to More, then TAK servers. The ways to add one are listed under your servers.',
      'If your admin gave you a .zip file, choose "Import data package". The connection and certificates are set up '
          'for you.',
      'If you were shown a QR code, choose "Scan a sign-in QR code" and point the camera at it. '
          'This is the same code ATAK scans.',
      'If you were given a username and password, choose "Sign in with username and password". The server issues this '
          'device its own certificate.',
      'Otherwise choose "Add manually" and enter the address, port and certificate files.',
      'Go to More, then Channels, to choose which of your server groups are switched on. '
          '"All on" and "All off" change them together.',
    ],
    notes: [
      'Many TAK servers use a certificate this phone has no way to check. When that happens you are shown who the '
          'certificate was issued to and its fingerprint, and asked whether to trust it. Only that exact certificate '
          'is then trusted; if the server ever shows a different one you are asked again.',
      'If a server in the list says it could not be verified, tap "Review the certificate" under it.',
      '"Accept any server certificate" skips checking who the server is altogether. Prefer trusting one '
          'certificate as above.',
    ],
  ),
  GuideTopic(
    Icons.sync_outlined,
    'Data Sync missions',
    [
      'Go to More, then Data Sync. Missions on each connected server are listed.',
      'Open a mission and tap "Subscribe". Its markers, files and log then stay up to date on this device.',
      'To put one of your markers in a mission, tap the marker and choose "Add to mission".',
      'Inside a mission you can also "Add a file" or "Add a log entry".',
      'Tap a KML or KMZ file in a mission and choose "Put on the map" to show what it holds.',
    ],
    intro: 'A mission is a shared folder on the server that keeps a group\'s map items, files and notes in step.',
  ),
  GuideTopic(
    Icons.inventory_2_outlined,
    'Data packages',
    [
      'Go to More, then Data packages.',
      'To bring one in, choose "Import a file" for a .zip on this phone, or "Get from a TAK server" to browse '
          'what is posted on a server.',
      'To make one, choose "New package from map items" and tick the markers, routes and shapes to include.',
      'Tap a package to "Send" it to contacts, "Post on server" for anyone to fetch, or "Save as file".',
      'The list of contacts says how each one is reached: through a TAK server, or straight to their device over '
          'local WiFi when no server is involved.',
    ],
    intro: 'A data package is a single file holding map items, map sources and attachments.',
    notes: [
      'Packages sent to you by a teammate arrive by themselves and appear in this list.',
      'Server settings inside a package are only used when you import the file yourself or fetch it from your own '
          'server, never from a package someone sent you.',
      'Sending without a server needs Network mesh turned on and both devices on the same WiFi or local network. '
          'The other device fetches the file from this one, so keep the app open until it shows as received.',
      'If something will not send, Settings, then Diagnostic log shows what the server answered.',
      'Deleting a package leaves what it brought in on the map.',
    ],
  ),
  GuideTopic(
    Icons.travel_explore,
    'KML, KMZ and image overlays',
    [
      'Go to More, then "Import a file", and pick a .kml or .kmz file.',
      'Its points, lines and areas appear on the map as items of yours that nobody else has been sent. '
          'Share them like any other item.',
      'Pictures laid over the map (ground overlays) appear as image overlays. Switch each one on or off from the '
          'layers button on the map.',
      'Go to More, then "Maps and image overlays", to make an overlay more see-through, jump to it, or remove it.',
    ],
    notes: [
      'Importing the same file again replaces what it brought in the first time.',
      'An overlay whose picture is on the web rather than inside the file is not brought in. '
          'A KMZ file carries its pictures with it.',
      'Very long lines are simplified, and at most 2000 items are taken from one file.',
    ],
  ),
  GuideTopic(
    Icons.wifi_tethering,
    'Network mesh (no server)',
    [
      'Join the same WiFi network as the others.',
      'Go to Settings and turn on "Network mesh".',
      'Anyone on that network running ATAK, WinTAK, iTAK or RallyTAK appears on the map, and chat and markers pass '
          'between you.',
    ],
    notes: ['Some WiFi networks, often public or guest ones, block this kind of traffic between devices.'],
  ),
  GuideTopic(
    Icons.settings_input_antenna,
    'Meshtastic radio',
    [
      'Go to Settings, then Meshtastic radio.',
      'Choose how the radio is attached (Bluetooth, WiFi, or USB where offered) and pick your radio.',
      'Check "Region and channels". Everyone must be on the same region and channel to hear each other.',
      'Turn on "Send map points" if markers should go out over the radio too.',
    ],
    notes: [
      '"Reset channels to default" under "Region and channels" puts the radio back on the one public channel '
          'it shipped with.',
      'This works with people using ATAK with the Meshtastic plugin.',
      'Keep the radio\'s device role on Client, or use the same role on every radio. A radio in a TAK role '
          'changes messages in a way radios in other roles do not undo; RallyTAK warns you when it sees one.',
      'Radio airtime is limited. A longer "Meshtastic interval" under Position reporting is kinder to the mesh.',
    ],
  ),
  GuideTopic(
    Icons.cell_tower,
    'Beartooth radio',
    [
      'Close the Beartooth app first. The radio talks to only one app at a time.',
      'Go to Settings, then Beartooth radio, and pick your radio from the list.',
      'Turn on "Send map items" if your markers, shapes and routes should go out over the radio.',
    ],
    notes: [
      'Positions, chat to everyone and markers have been checked against ATAK with the Beartooth plugin. '
          'One-to-one chat, shapes and routes are not yet proven.',
      'Very large map items are skipped, as they would take too long to send.',
    ],
  ),
  GuideTopic(
    Icons.layers_outlined,
    'Offline maps',
    [
      'To save the area you are looking at: tap the maps button on the map, choose "Download the area in view", '
          'set the zoom range and tap "Download".',
      'To use map files you already have: choose "Import map files" and pick them. '
          'You can pick several at once.',
      'To add your own map server: Settings, then Map sources and offline maps, then "Add tile server by URL".',
      'Tap the maps button to switch between maps at any time.',
    ],
    notes: [
      'Files that can be imported: ATAK map sources (.xml), MBTiles, ATAK and MOBAC SQLite, RMaps and OsmAnd '
          'SQLite, and GeoPackage.',
      'OpenStreetMap\'s public servers do not allow saving large areas. Use another map source for big downloads.',
    ],
  ),
  GuideTopic(
    Icons.timer_outlined,
    'How often your position is sent',
    [
      'Go to Settings and find Position reporting.',
      'Set a separate interval for TAK servers, the Network mesh and Meshtastic.',
      '"Stale after" is how long others treat your last position as current.',
      'Tap "Report my position now" to send one straight away.',
    ],
    notes: ['Shorter intervals use more battery, and more airtime on a radio.'],
  ),
  GuideTopic(
    Icons.lock_outline,
    'Admin lock',
    [
      'Go to Settings, then Admin lock, and choose a passcode.',
      'Switch on what to lock: the position reporting settings, sharing points, sharing routes and shapes, '
          'or sending chat.',
      'Hand the phone over. The locked parts cannot be changed without the passcode.',
      'To change or remove the lock, open Admin lock again and enter the passcode.',
    ],
    intro: 'For whoever sets up phones for a group, to keep a large mesh to positions only or stop intervals '
        'being shortened.',
    notes: [
      'A locked phone can still drop points and draw for its own map. They are just not sent.',
      'The lock is kept on this phone. Removing and reinstalling the app clears it.',
      'A QR code can set the same things: Settings, then "Scan a settings QR code". A code can only lock a '
          'phone if it carries the admin passcode or the phone already has one, and a phone that has one asks '
          'for it before a code may change its locks.',
      'A TAK Server can set the same locks: its admin attaches a RallyTAK preference file to a device profile '
          'that applies on connect. Locks from a server cannot be switched off on the phone, and lapse 24 hours '
          'after the phone last heard from that server.',
    ],
  ),
];

class GuideScreen extends StatelessWidget {
  const GuideScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('How to use RallyTAK')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [for (final t in guideTopics) _TopicTile(t)],
      ),
    );
  }
}

class _TopicTile extends StatelessWidget {
  const _TopicTile(this.topic);
  final GuideTopic topic;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return ExpansionTile(
      leading: Icon(topic.icon),
      title: Text(topic.title),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        if (topic.intro != null)
          Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(topic.intro!, style: text.bodyMedium)),
        for (var i = 0; i < topic.steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 28,
                  child: Text('${i + 1}.', style: text.bodyMedium?.copyWith(fontWeight: FontWeight.bold)),
                ),
                Expanded(child: Text(topic.steps[i], style: text.bodyMedium)),
              ],
            ),
          ),
        for (final n in topic.notes)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(width: 28, child: Icon(Icons.info_outline, size: 16, color: Colors.white60)),
                Expanded(child: Text(n, style: text.bodySmall?.copyWith(color: Colors.white70))),
              ],
            ),
          ),
      ],
    );
  }
}
