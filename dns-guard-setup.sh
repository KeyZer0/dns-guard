#!/bin/bash
# dns-guard-setup.sh - keeps macOS DNS pointed at a local dnscrypt-proxy, even
# when a macOS update resets it, and shows its status in the menu bar.
#
#   sudo bash dns-guard-setup.sh            install or update (safe to run again)
#   sudo bash dns-guard-setup.sh off        remove it and go back to automatic DNS
#
# What it changes, and nothing else:
#   1. /Library/Application Support/dns-guard/          the guard and its history
#      /Library/LaunchDaemons/local.dns-guard.plist     tells macOS when to run it:
#      at startup, when network settings change, and every 5 minutes.
#   2. /Applications/DNS Guard.app                      the menu bar shield
#      /Library/LaunchAgents/local.dns-guard-menu.plist opens it at login.
#      The app is built on this Mac from the source code further down.

BREW=/opt/homebrew; [ -d "$BREW/opt/dnscrypt-proxy" ] || BREW=/usr/local      # Apple silicon, else Intel
CONF=$BREW/etc/dnscrypt-proxy.toml
BIN=$BREW/opt/dnscrypt-proxy/sbin/dnscrypt-proxy
PROXY=$(basename "$(ls /Library/LaunchDaemons/*.dnscrypt-proxy.plist 2>/dev/null | head -1)" .plist)
GUARD=local.dns-guard
PLIST=/Library/LaunchDaemons/$GUARD.plist
DIR="/Library/Application Support/dns-guard"
MENU=local.dns-guard-menu
AGENT=/Library/LaunchAgents/$MENU.plist
APP="/Applications/DNS Guard.app"

case "$1" in ""|off) ;; *) echo "Unknown option: $1"; exit 1 ;; esac
[ "$(id -u)" = 0 ] || { echo "Run it with sudo:  sudo bash $0"; exit 1; }
ME=$(stat -f %Su /dev/console)          # the person logged in at the Mac
MYID=$(id -u "$ME")
[ "$MYID" != 0 ] || { echo "Log in to the Mac normally first, then run this."; exit 1; }

# ---------- undo ----------
if [ "$1" = off ]; then
  launchctl bootout "gui/$MYID/$MENU" 2>/dev/null
  launchctl bootout system/$GUARD 2>/dev/null
  rm -f "$PLIST" "$AGENT"
  rm -rf "/Applications/DNS Guard.app" "/Library/Application Support/dns-guard"
  networksetup -setdnsservers Wi-Fi Empty
  networksetup -setdnsservers Ethernet Empty >/dev/null 2>&1
  echo "DNS Guard and its icon are removed. Wi-Fi and Ethernet are back on automatic DNS."
  echo "If a firewall blocks port 53, allow it again now."
  exit 0
fi

# ---------- check before changing anything ----------
answers() { dig "@$1" example.com +short +time=2 +tries=1 2>/dev/null | grep -Eq '^[0-9]+\.[0-9.]+$'; }
[ -f "$CONF" ] && [ -x "$BIN" ] || { echo "Homebrew's dnscrypt-proxy or its config wasn't found. Nothing changed."; exit 1; }
[ -n "$PROXY" ] || { echo "dnscrypt-proxy isn't running as a system service. Start it with:"
  echo "  sudo brew services start dnscrypt-proxy"; echo "Nothing changed."; exit 1; }
if [ ! -f "$PLIST" ] && ! answers 127.0.0.1; then
  echo "dnscrypt-proxy isn't answering on 127.0.0.1 port 53, so using it would cut off your DNS."
  echo "Get this to print an address first:  dig @127.0.0.1 example.com +short"
  echo "Nothing changed."; exit 1
fi

# ---------- 1. DNS guard ----------
launchctl bootout system/$GUARD 2>/dev/null
mkdir -p "$DIR"; rm -f "$DIR/paused"
cat > "$DIR/dns-guard.sh" <<'GUARD_END'
#!/bin/sh
# dns-guard.sh - run by macOS as root (local.dns-guard). Keeps Wi-Fi and Ethernet
# DNS on 127.0.0.1. The menu bar icon calls it with: repair, pause or resume.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
D="/Library/Application Support/dns-guard"
umask 022
check() {
  touch "$D/last-run"
  [ -f "$D/paused" ] && return
  for s in Wi-Fi Ethernet; do
    case "$(/usr/sbin/networksetup -getdnsservers "$s")" in
      127.0.0.1) ;;
      *"not a recognized"*) ;;
      *) /usr/sbin/networksetup -setdnsservers "$s" 127.0.0.1
         echo "$(date '+%Y-%m-%d %H:%M:%S')  $s DNS set back to 127.0.0.1" >> "$D/history.log" ;;
    esac
  done
}
case "$1" in
  "")     check ;;
  pause)  touch "$D/paused" ;;
  resume) rm -f "$D/paused"; check ;;
  repair) rm -f "$D/paused"
          p=$(ls /Library/LaunchDaemons/*.dnscrypt-proxy.plist 2>/dev/null | head -1)
          [ -n "$p" ] && launchctl kickstart -k "system/$(basename "$p" .plist)"
          check; dscacheutil -flushcache; killall -HUP mDNSResponder ;;
  *)      echo "Use: repair, pause or resume"; exit 1 ;;
esac
exit 0
GUARD_END
touch "$DIR/history.log"
chown -R root:wheel "$DIR"; chmod 755 "$DIR" "$DIR/dns-guard.sh"; chmod 644 "$DIR/history.log"

cat > "$PLIST" <<'PLIST_END'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.dns-guard</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>/Library/Application Support/dns-guard/dns-guard.sh</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>300</integer>
  <key>WatchPaths</key>
  <array>
    <string>/Library/Preferences/SystemConfiguration/preferences.plist</string>
    <string>/private/var/run/resolv.conf</string>
  </array>
</dict>
</plist>
PLIST_END
chown root:wheel "$PLIST"; chmod 644 "$PLIST"
OLDHIST=$(cat "$DIR/history.log")
sleep 1
launchctl bootstrap system "$PLIST" || { echo "macOS wouldn't load the DNS guard."; exit 1; }

# ---------- 2. menu bar shield ----------
# Built as your normal user, not as root, then copied into Applications.
build_app() {
  xcode-select -p >/dev/null 2>&1 || { echo "Apple's Command Line Tools are missing. Install them with:  xcode-select --install"; return 1; }
  W=$(sudo -u "$ME" mktemp -d /tmp/dns-guard-build.XXXXXX) || return 1
  B="$W/DNS Guard.app/Contents"
  sudo -u "$ME" mkdir -p "$B/MacOS"
  sudo -u "$ME" tee "$B/Info.plist" >/dev/null <<'INFO_END'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DNS Guard</string>
  <key>CFBundleDisplayName</key><string>DNS Guard</string>
  <key>CFBundleIdentifier</key><string>local.dns-guard-menu</string>
  <key>CFBundleExecutable</key><string>DNS Guard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.3</string>
  <key>CFBundleVersion</key><string>4</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
INFO_END
  sudo -u "$ME" tee "$W/menu.m" >/dev/null <<'MENU_END'
// DNS Guard menu bar icon. Shows whether dnscrypt-proxy and the DNS guard are
// working. It only looks; anything that changes the system goes through
// dns-guard.sh and asks for the Mac password first.
#import <Cocoa/Cocoa.h>

#define GUARD_DIR    @"/Library/Application Support/dns-guard"
#define GUARD_TOOL   GUARD_DIR @"/dns-guard.sh"
#define PAUSED_FILE  GUARD_DIR @"/paused"
#define LAST_RUN     GUARD_DIR @"/last-run"
#define HISTORY      GUARD_DIR @"/history.log"
#define GUARD_PLIST  @"/Library/LaunchDaemons/local.dns-guard.plist"

static const NSTimeInterval kCheckEvery = 60;     // seconds between checks
static const NSTimeInterval kRecheckAfter = 10;   // while something is wrong, look again this often
static const NSTimeInterval kGrace = 120;         // after login, wake or a restart, wait this long before red
static const NSTimeInterval kGuardLimit = 720;    // guard runs every 300 s while awake

@interface Menu : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property (strong) NSStatusItem *item;
@property (strong) NSMenuItem *headline, *proxyLine, *wifiLine, *guardLine, *repairLine, *problemLine, *pauseItem;
@property (strong) NSDate *guardSeen, *failedSince;
@property (strong) NSString *shown, *problem, *shownRepair;
@property (assign) NSTimeInterval guardSeenUptime, graceUntil;
@property (assign) BOOL busy;
@end

@implementation Menu

// Run a program and return what it printed. Programs used here all time out by themselves.
static NSString *run(NSString *path, NSArray *args) {
    NSTask *t = [[NSTask alloc] init];
    NSPipe *p = [NSPipe pipe];
    t.launchPath = path;
    t.arguments = args;
    t.standardOutput = p;
    t.standardError = [NSPipe pipe];
    @try { [t launch]; } @catch (NSException *e) { return @""; }
    NSData *d = [[p fileHandleForReading] readDataToEndOfFile];
    [t waitUntilExit];
    NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    if (!s) return @"";
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *lastRepair(void) {
    NSString *s = [NSString stringWithContentsOfFile:HISTORY encoding:NSUTF8StringEncoding error:NULL];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!s.length) return @"";
    return [[s componentsSeparatedByString:@"\n"] lastObject];
}

// The guard's latest repair in words: { time, what was wrong, what was done }, or nil if none.
// Wi-Fi and Ethernet repaired together (within 10 seconds) count as one repair.
static NSArray *repairDetails(void) {
    NSString *s = [NSString stringWithContentsOfFile:HISTORY encoding:NSUTF8StringEncoding error:NULL];
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    [f setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
    NSMutableArray *names = [NSMutableArray array];
    NSString *time = nil;
    NSDate *newest = nil;
    for (NSString *line in [[s componentsSeparatedByString:@"\n"] reverseObjectEnumerator]) {
        NSRange end = [line rangeOfString:@" DNS set back"];
        if (line.length < 22 || !end.length || end.location < 22) continue;
        NSString *t = [line substringToIndex:19];
        NSDate *d = [f dateFromString:t];
        if (!d) continue;
        if (!newest) { newest = d; time = t; }
        else if ([newest timeIntervalSinceDate:d] > 10) break;
        NSString *name = [line substringWithRange:NSMakeRange(21, end.location - 21)];
        if (![names containsObject:name]) [names insertObject:name atIndex:0];
    }
    if (!time) return nil;
    NSString *who = [names componentsJoinedByString:@" and "];
    return [NSArray arrayWithObjects:time,
        [NSString stringWithFormat:@"%@ DNS %@ reset", who, names.count > 1 ? @"were" : @"was"],
        [NSString stringWithFormat:@"%@ DNS set back to 127.0.0.1", who], nil];
}

- (NSMenuItem *)add:(NSString *)title action:(SEL)action to:(NSMenu *)menu {
    NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    i.target = self;
    [menu addItem:i];
    return i;
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    self.item = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSMenu *m = [[NSMenu alloc] initWithTitle:@"DNS Guard"];
    m.autoenablesItems = NO;
    m.delegate = self;
    self.headline   = [self add:@"Checking..." action:NULL to:m];
    [m addItem:[NSMenuItem separatorItem]];
    self.proxyLine  = [self add:@"dnscrypt-proxy: checking" action:NULL to:m];
    self.wifiLine   = [self add:@"Wi-Fi DNS: checking" action:NULL to:m];
    self.guardLine  = [self add:@"Guard: checking" action:NULL to:m];
    self.repairLine = [self add:@"Last repair: none yet" action:NULL to:m];
    self.problemLine = [self add:@"Last problem: none yet" action:NULL to:m];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Check Now" action:@selector(check) to:m];
    [self add:@"Restart dnscrypt-proxy and Repair DNS..." action:@selector(repair) to:m];
    self.pauseItem = [self add:@"Pause Guard..." action:@selector(togglePause) to:m];
    [self add:@"Show Repair History" action:@selector(showHistory) to:m];
    [m addItem:[NSMenuItem separatorItem]];
    [self add:@"Quit Icon (guard keeps running)" action:@selector(quit) to:m];
    self.item.menu = m;
    self.guardSeenUptime = [[NSProcessInfo processInfo] systemUptime];
    [self showIcon:@"checking"];
    [self startGrace:nil];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self selector:@selector(startGrace:)
        name:NSWorkspaceDidWakeNotification object:nil];
    [NSTimer scheduledTimerWithTimeInterval:kCheckEvery target:self selector:@selector(check) userInfo:nil repeats:YES];
    [self check];
}

// DNS needs a moment after login, wake or a restart. A failure isn't shown as red until this runs out.
- (void)startGrace:(id)unused {
    self.graceUntil = [[NSProcessInfo processInfo] systemUptime] + kGrace;
}

- (void)showIcon:(NSString *)state {
    if ([state isEqualToString:self.shown]) return;
    self.shown = state;
    NSString *symbol = @"checkmark.shield.fill", *text = @"DNS";
    BOOL red = NO;
    if ([state isEqualToString:@"checking"])     { symbol = @"shield";                       text = @"DNS ..."; }
    else if ([state isEqualToString:@"problem"]) { symbol = @"exclamationmark.shield.fill";  text = @"DNS !"; red = YES; }
    else if ([state isEqualToString:@"paused"])  { symbol = @"pause.circle.fill";            text = @"DNS paused"; }
    else if ([state isEqualToString:@"repaired"]){ symbol = @"wrench.fill";                  text = @"DNS fixed"; }
    NSImage *img = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:text];
    if (img && red) {
        NSImageSymbolConfiguration *c = [NSImageSymbolConfiguration configurationWithPaletteColors:
            [NSArray arrayWithObjects:[NSColor whiteColor], [NSColor systemRedColor], nil]];
        img = [img imageWithSymbolConfiguration:c];
        [img setTemplate:NO];
    } else {
        [img setTemplate:YES];
    }
    NSButton *b = self.item.button;
    b.image = img;
    b.imagePosition = NSImageLeft;
    b.title = !img ? text : (red ? @" DNS" : @"");
}

- (void)check {
    if (self.busy) return;
    self.busy = YES;
    [self performSelectorInBackground:@selector(gather) withObject:nil];
}

- (void)gather {
    @autoreleasepool {
        NSMutableDictionary *r = [NSMutableDictionary dictionary];
        // A made-up name each time, so the answer can't come from dnscrypt-proxy's cache.
        NSString *name = [NSString stringWithFormat:@"check-%08x.example.com", arc4random()];
        NSString *dig = run(@"/usr/bin/dig", [NSArray arrayWithObjects:@"@127.0.0.1", name, @"+time=4", @"+tries=1", nil]);
        BOOL ok = [dig rangeOfString:@"status: NOERROR"].length || [dig rangeOfString:@"status: NXDOMAIN"].length;
        [r setObject:[NSNumber numberWithBool:ok] forKey:@"proxy"];
        [r setObject:run(@"/usr/sbin/networksetup", [NSArray arrayWithObjects:@"-getdnsservers", @"Wi-Fi", nil]) forKey:@"wifi"];
        [self performSelectorOnMainThread:@selector(show:) withObject:r waitUntilDone:NO];
    }
}

- (void)show:(NSDictionary *)r {
    self.busy = NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL paused = [fm fileExistsAtPath:PAUSED_FILE];
    BOOL proxy = [[r objectForKey:@"proxy"] boolValue];
    NSString *wifi = [r objectForKey:@"wifi"];
    BOOL wifiOK = [wifi isEqualToString:@"127.0.0.1"];

    // The guard updates last-run every 5 minutes. Count awake time only, so sleep isn't a false alarm.
    NSDate *ran = [[fm attributesOfItemAtPath:LAST_RUN error:NULL] objectForKey:NSFileModificationDate];
    NSTimeInterval up = [[NSProcessInfo processInfo] systemUptime];
    if (ran && ![ran isEqual:self.guardSeen]) { self.guardSeen = ran; self.guardSeenUptime = up; }
    BOOL guard = ran && [fm fileExistsAtPath:GUARD_PLIST] && up - self.guardSeenUptime < kGuardLimit;

    // What is wrong, if anything
    NSString *wrong = !proxy ? @"dnscrypt-proxy didn't answer"
        : paused ? nil
        : !wifiOK ? @"Wi-Fi wasn't using dnscrypt-proxy"
        : !guard ? @"guard wasn't running" : nil;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(check) object:nil];
    BOOL starting = NO;
    if (wrong) {
        [self performSelector:@selector(check) withObject:nil afterDelay:kRecheckAfter];
        starting = up < self.graceUntil;
        if (!self.failedSince) {            // could be a blip: look again before raising it
            self.failedSince = [NSDate date];
            if (!starting) return;
        }
        if (!starting) [self noteProblem:wrong];
    } else {
        self.graceUntil = 0;
        if (self.problem) [self endProblem];
        self.failedSince = nil;
    }

    NSString *repair = lastRepair();
    NSString *seen = [[NSUserDefaults standardUserDefaults] stringForKey:@"seenRepair"];
    BOOL newRepair = repair.length && ![repair isEqualToString:seen];

    self.proxyLine.title = proxy ? @"dnscrypt-proxy: answering" : @"dnscrypt-proxy: NOT answering";
    NSString *w = [[wifi componentsSeparatedByString:@"\n"] componentsJoinedByString:@", "];
    if ([w hasPrefix:@"There aren't"]) w = @"automatic (router)";
    if (!w.length) w = @"unknown";
    self.wifiLine.title = [NSString stringWithFormat:@"Wi-Fi DNS: %@", w];
    int mins = ran ? (int)(-[ran timeIntervalSinceNow] / 60) : 0;
    self.guardLine.title = paused ? @"Guard: paused"
        : !guard ? @"Guard: NOT running"
        : mins < 1 ? @"Guard: running, last check just now"
        : [NSString stringWithFormat:@"Guard: running, last check %d min ago", mins];
    NSArray *fix = repairDetails();
    self.repairLine.title = fix ? [NSString stringWithFormat:@"Last repair: %@  %@",
        [fix objectAtIndex:0], [fix objectAtIndex:2]] : @"Last repair: none yet";
    // Show the newer of what the icon saw itself and what the guard found and repaired.
    NSString *last = [[NSUserDefaults standardUserDefaults] stringForKey:@"lastProblem"];
    if (fix && !self.problem && (last.length < 19 ||
            [[fix objectAtIndex:0] compare:[last substringToIndex:19]] != NSOrderedAscending))
        last = [NSString stringWithFormat:@"%@  %@ (repaired)", [fix objectAtIndex:0], [fix objectAtIndex:1]];
    self.problemLine.title = [@"Last problem: " stringByAppendingString:last.length ? last : @"none yet"];
    self.pauseItem.title = paused ? @"Resume Guard..." : @"Pause Guard...";

    NSString *head, *state;
    if (starting)       { state = @"checking"; head = @"Starting up: waiting for DNS"; }
    else if (!proxy)    { state = @"problem";  head = @"DNS is down: dnscrypt-proxy isn't answering"; }
    else if (paused)    { state = @"paused";   head = @"Guard paused: DNS won't be repaired"; }
    else if (!wifiOK)   { state = @"problem";  head = @"Wi-Fi isn't using dnscrypt-proxy"; }
    else if (!guard)    { state = @"problem";  head = @"DNS works, but the guard isn't running"; }
    else if (newRepair) { state = @"repaired"; head = @"DNS was reset and the guard fixed it"; }
    else                { state = @"ok";       head = @"DNS is working and protected"; }
    self.headline.title = head;
    [self showIcon:state];
    self.item.button.toolTip = [@"DNS Guard: " stringByAppendingString:head];
}

// Remember what went wrong and when, so it can still be read after DNS recovers.
- (void)noteProblem:(NSString *)wrong {
    if ([wrong isEqualToString:self.problem]) return;
    if (self.problem) self.failedSince = [NSDate date];     // a different problem took over
    self.problem = wrong;
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    [f setDateFormat:@"yyyy-MM-dd HH:mm:ss"];
    [[NSUserDefaults standardUserDefaults] setObject:[NSString stringWithFormat:@"%@  %@",
        [f stringFromDate:self.failedSince], wrong] forKey:@"lastProblem"];
}

- (void)endProblem {
    int s = (int)(-[self.failedSince timeIntervalSinceNow] + 0.5);
    NSString *length = s < 120 ? [NSString stringWithFormat:@"%d s", s] : [NSString stringWithFormat:@"%d min", s / 60];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setObject:[NSString stringWithFormat:@"%@ (%@)", [d stringForKey:@"lastProblem"], length] forKey:@"lastProblem"];
    self.problem = nil;
}

// Opening the menu refreshes it. The wrench and its explanation stay until the menu is closed.
- (void)menuWillOpen:(NSMenu *)menu { self.shownRepair = lastRepair(); [self check]; }

- (void)menuDidClose:(NSMenu *)menu {
    [[NSUserDefaults standardUserDefaults] setObject:self.shownRepair ? self.shownRepair : @"" forKey:@"seenRepair"];
    [self check];
}

- (void)runTool:(NSString *)command {
    [self performSelectorInBackground:@selector(runToolNow:) withObject:command];
}

- (void)runToolNow:(NSString *)command {
    @autoreleasepool {
        run(@"/usr/bin/osascript", [NSArray arrayWithObjects:@"-e", [NSString stringWithFormat:
            @"do shell script \"'%@' %@\" with prompt \"DNS Guard wants to %@.\" with administrator privileges",
            GUARD_TOOL, command,
            [command isEqualToString:@"pause"] ? @"pause the DNS guard"
          : [command isEqualToString:@"resume"] ? @"resume the DNS guard"
          : @"restart dnscrypt-proxy and repair the DNS setting"], nil]);
        [self performSelectorOnMainThread:@selector(toolDone) withObject:nil waitUntilDone:NO];
    }
}

- (void)toolDone { [self startGrace:nil]; [self check]; }
- (void)repair { [self runTool:@"repair"]; }
- (void)togglePause {
    [self runTool:[[NSFileManager defaultManager] fileExistsAtPath:PAUSED_FILE] ? @"resume" : @"pause"];
}
- (void)showHistory {
    run(@"/usr/bin/open", [NSArray arrayWithObjects:@"-a", @"TextEdit", HISTORY, nil]);
}
- (void)quit { [NSApp terminate:nil]; }

@end

static Menu *menu;   // static, because NSApplication doesn't keep its delegate alive

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        menu = [[Menu alloc] init];
        app.delegate = menu;
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [app run];
    }
    return 0;
}
MENU_END
  sudo -u "$ME" xcrun clang -fobjc-arc -O2 -w -mmacosx-version-min=13.0 -framework Cocoa \
    -o "$B/MacOS/DNS Guard" "$W/menu.m" || return 1
  sudo -u "$ME" codesign --force --sign - "$W/DNS Guard.app" 2>/dev/null || return 1
  rm -rf "/Applications/DNS Guard.app"
  cp -R "$W/DNS Guard.app" /Applications/ && chown -R root:wheel "$APP"
}
launchctl bootout "gui/$MYID/$MENU" 2>/dev/null
build_app; BUILT=$?
case "$W" in /tmp/dns-guard-build.*) rm -rf "$W" ;; esac
if [ $BUILT = 0 ]; then
  cat > "$AGENT" <<'AGENT_END'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>local.dns-guard-menu</string>
  <key>ProgramArguments</key>
  <array><string>/Applications/DNS Guard.app/Contents/MacOS/DNS Guard</string></array>
  <key>AssociatedBundleIdentifiers</key><string>local.dns-guard-menu</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>ProcessType</key><string>Interactive</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
</dict>
</plist>
AGENT_END
  chown root:wheel "$AGENT"; chmod 644 "$AGENT"
fi

# ---------- restart dnscrypt-proxy ----------
launchctl kickstart -k system/$PROXY || launchctl bootstrap system /Library/LaunchDaemons/$PROXY.plist

# ---------- 3. test ----------
wait_for() { n=0; until "$@"; do n=$((n+1)); [ $n -ge 30 ] && return 1; sleep 2; done; }
wifi_ok() { [ "$(networksetup -getdnsservers Wi-Fi)" = 127.0.0.1 ]; }
icon_ok() { launchctl print "gui/$MYID/$MENU" 2>/dev/null | grep -q 'state = running'; }
FAIL=0
report() { if [ "$1" = 0 ]; then echo "PASS  $2"; else echo "FAIL  $2"; FAIL=1; fi; }

echo; echo "Testing (up to a couple of minutes)..."
wait_for answers 127.0.0.1;  report $? "dnscrypt-proxy starts and answers lookups"
wait_for wifi_ok;            report $? "Wi-Fi DNS is 127.0.0.1"
networksetup -setdnsservers Wi-Fi Empty; sleep 1      # imitate the reset
wait_for wifi_ok;            report $? "Wi-Fi DNS repairs itself after a reset"
printf '%s' "${OLDHIST:+$OLDHIST
}" > "$DIR/history.log"                               # don't list the test as a repair
dscacheutil -flushcache
dscacheutil -q host -a name example.com | grep -q ip_address
                             report $? "macOS lookups work"
if [ $BUILT = 0 ]; then
  launchctl bootstrap "gui/$MYID" "$AGENT"
  sleep 3; icon_ok;          report $? "DNS Guard icon is running"
else report 1 "DNS Guard icon could not be built (the guard itself is installed)"; fi
echo
[ $FAIL = 0 ] && echo "All done." || echo "Something failed. See the FAIL lines above."
exit $FAIL
