##! Service and preference policy used by ``macos lean`` (27 Golden Gate).
##!
##! Disables ~230 unnecessary services via ``launchctl disable``
##! (persists across reboots), then attempts to stop running jobs. macOS may
##! protect a process from termination; its disabled launchd flag still prevents
##! respawn. The script also converges preferences, power, network, and logging
##! settings. The full
##! managed lists live below in ``DISABLE_SECTIONS``, ``PRESERVE_SECTIONS``,
##! ``USER_DEFAULTS``, ``PERFORMANCE_DEFAULTS``, and ``PMSET_*``.
##!
##! Usage:
##!     ./macos/macos lean              # apply changes (requires sudo)
##!     ./macos/macos lean --dry-run    # preview; stale labels flagged, no changes
##!     ./macos/macos lean --audit      # validate labels vs live OS; no sudo, no changes
##!     ./macos/macos lean --revert     # re-enable everything managed
##!
##! Always run --audit first after an OS upgrade, then --dry-run, then apply.
##! Apply and revert use one sudo-authenticated worker for privileged commands.
##!
##! Design: validate-then-act. Every label is checked against a live index of
##! labels installed on THIS Mac (``Label`` keys read with the plist codec, cached
##! per OS build). Unknown labels print STALE and are skipped, never silently
##! no-op'd. Apply converges: already-disabled jobs and matching preferences
##! are left alone. --dry-run output contains every managed label, so the
##! label-extraction workflow below (rg over --dry-run) keeps working.
##!
##! Disabled (categories): Siri/dictation, Apple Intelligence + on-device ML,
##! Spotlight indexing, telemetry/analytics/biome/trials, Apple apps (Music,
##! News, Weather, Sports, Shazam, Voice Memos, TV, Games, Wallet, Reminders,
##! Maps, Home, Tips, Stickers), iMessage/FaceTime/phone relay, Continuity
##! except AirDrop/AirPlay, Family/Screen Time, screen sharing, Photos ML +
##! iCloud Photos sync, location/Find My, iCloud mail agent, Mail, Safari
##! sync/notifications, App Store commerce, Focus/DND, misc accessibility,
##! Time Machine, translation, avatars, content caching, Thread, NFC, crash
##! dialogs, network/wireless diagnostics, animations/transparency, window
##! state on quit, Power Nap/TCP-keepalive/proximity-wake/WoL, IPv6 (non-VPN),
##! mDNS ads, captive probing, unified logging.
##!
##! Preserved: QuickLook, Touch ID, AirDrop/AirPlay, core networking/audio/
##! display, Gatekeeper/XProtect/keychain, notifications, clipboard, text
##! input, disks, login/auth, iCloud Drive + Keychain/Passwords, Calendar,
##! local Photos library, Notes linking, camera/video calls, AirPods,
##! Kandji/CrowdStrike when installed.
##!
##! Verify: ``launchctl print-disabled gui/$(id -u)``,
##! ``sudo launchctl print-disabled system``.
##! Nuclear revert: delete
##! /private/var/db/com.apple.xpc.launchd/disabled{,.501}.plist, then
##! ``sudo mdutil -a -i on`` and reboot. Major upgrades may reset
##! disabled.plist — re-run --audit + apply afterwards. Siri / Apple
##! Intelligence / analytics policy is better enforced via MDM restriction
##! profiles, which survive upgrades; launchctl covers what profiles can't.
##!
##! Siri AI.app (macOS 27+)
##! -----------------------
##! Apple Intelligence's Siri is a separate app, /System/Applications/Siri AI.app,
##! launched by the ``com.apple.campo`` user agent. Disabling that label stops the
##! app; the ``com.apple.Siri`` and ``com.apple.CloudSubscriptionFeatures.optIn``
##! keys below turn off the Apple Intelligence feature flags that a launchd-only
##! disable leaves in place. A major upgrade resets disabled.plist, so re-run
##! --audit and apply afterwards: this is how the campo agent comes back.
##!
##! Maintaining across macOS versions
##! ---------------------------------
##! Apple changes three things independently between releases: plist
##! *filename*, the *Label* key inside it (what launchctl uses), and service
##! *existence*. Filenames and labels matched on Sequoia but diverged on
##! Tahoe — never assume the filename is the label; always read the Label:
##!
##! | Plist filename              | Actual Label                          |
##! | ---                         | ---                                   |
##! | corespeechd.system.plist    | com.apple.corespeechd_system          |
##! | findmymac.plist             | com.apple.findmymacd                  |
##! | mDNSResponder.plist         | com.apple.mDNSResponder.reloaded      |
##! | CommCenter-osx.plist        | com.apple.CommCenter                  |
##! | Maps.pushdaemon.plist       | com.apple.Maps.mapspushd              |
##! | imtransferagent.plist       | com.apple.imcore.imtransferagent      |
##! | MENotificationAgent.plist   | com.apple.MENotificationService       |
##! | macos.studentd.plist        | com.apple.studentd                    |
##! | sidecar-hid-relay.plist     | com.apple.sidecar-display-agent       |
##! | avconferenced.plist         | com.apple.videoconference.camera (!)  |
##!
##! The last row is dangerous: avconferenced.plist hosts the *camera*, while
##! the real FaceTime service is facetimemessagestored. Before disabling any
##! new label, read the plist's ProgramArguments/MachServices — names lie.
##!
##! Audit workflow (--audit runs the checks built in; these are the manual
##! equivalents and the post-upgrade procedure):
##!
##! 1. ``./macos/macos lean --audit`` — review STALE and NEW? lines.
##! 2. ``./macos/macos lean --dry-run | rg -o '(com|io)\.[A-Za-z0-9._-]+' | sort -u``
##!    gives the effective managed-label list for manual diffing against a
##!    live index (``plutil -extract Label raw`` over /System and /Library
##!    LaunchAgents/Daemons).
##! 3. For each NEW? label, read ProgramArguments before touching it.
##! 4. ``./macos/macos lean --dry-run``, then apply, then reboot.
##! 5. Test ``tmutil``/``pmset``/``networksetup``/``defaults``/``log`` verbs per
##!    release (e.g. ``tmutil disablelocal`` died in Tahoe).
##! 6. Manual items no script can cover: Settings > General > Login Items &
##!    Extensions > Background App Activity (new in 27).
##!
##! Traps: ``launchctl print-disabled`` shows stale entries from past
##! disables — it proves nothing about valid labels. Finding a plist by
##! filename confirms existence, not correctness. BackgroundTaskManagement
##! (agent + daemon) is Login Items infrastructure — disabling breaks login
##! items, and 27's Background App Activity UI sits on top of it. sysdiagnose
##! (agent/helper) is on-demand manual diagnostics — keep it; you want it
##! when things break. (Historical: the first --audit mixed an LC_ALL=C sort
##! with a locale-aware comm and reported bogus STALE lines. Python's
##! codepoint sort makes that class of bug impossible.)
##!
##! macOS 27 (Golden Gate) live audit
##! ---------------------------------
##! Audited --audit on 27.0 build 26A428 (Apple silicon): no stale disable
##! targets. Renames/removals: both sysdiagnose plists share the label
##! ``com.apple.sysdiagnose`` (index labels, not filenames);
##! ``com.apple.AirPortBaseStationAgent`` is gone (only ``airportd`` remains;
##! no replacement preserve check exists).
##!
##! Candidate dispositions (plist program + launchd domain confirmed via
##! ``launchctl print`` before categorizing):
##!
##! | Label | Program / domain | Disposition |
##! | --- | --- | --- |
##! | backgroundtaskmanagement.agent | BackgroundTaskManagementAgent, gui | Preserve (Login Items) |
##! | backgroundtaskmanagementd | backgroundtaskmanagementd -daemon, system | Preserve (Login Items) |
##! | cloudtelemetryd | CloudTelemetry.framework, system | Disable (system) |
##! | imageplaygroundd | SuggestedImage.framework, gui | Disable (user) |
##! | libsqlite3.dbtelemetryd | /usr/libexec/dbtelemetryd, system | Disable (system) |
##! | siriappintentsd | SiriAppIntentsRuntime.framework, gui | Disable (user) |
##! | sysdiagnose / _agent / _helper | sysdiagnosed / sysdiagnose_helper | Preserve (on-demand diagnostics) |
##! | visualintelligenced | VisualIntelligenceServices.framework, gui | Disable (user) |
##!
##! Interface notes (27): pmset/mdutil/tmutil/networksetup/defaults verbs
##! used here all verified; ``log config --mode level:off|default`` via
##! /usr/bin/log (the zsh ``log`` builtin is unrelated); Kandji/CrowdStrike
##! are optional (absent = not installed, never STALE); the 27 unified-log
##! archive format change is irrelevant (live logging only, never archives).
##!
##! Requires macOS (launchctl, defaults, pmset, mdutil, tmutil, networksetup).
##! Written in XSH; the pinned runtime is the only dependency.

use plist

## How a run treats the host: apply, preview only, validate labels only, or re-enable.
export enum Mode { Apply, DryRun, Audit, Revert }
## The launchd domain a label lives in: the user's gui domain or the system domain.
export enum Domain { Gui, Daemon }
## The value type a managed preference is written as.
export enum DefaultKind { Flag, Text, Whole, Real }
## The pmset power source a setting applies to.
export enum PowerScope { Battery, Charger }
## Whether a command runs as the user or through the sudo worker.
export enum Privilege { Plain, Root }
## Whether a nonzero exit status is an error or an observation.
export enum Enforcement { Enforce, Probe }
## Where a report line goes: the terminal, or a file that tests read back.
export enum Sink { Terminal, Capture(Path) }
enum KillOutcome { Gone, Denied, Failed }
## The result of parsing the macos lean command line.
export enum Parsed { Chosen(Mode), Help, Refused(Str) }

## A host failure of a lean run: a command that failed, a missing executable, another host failure, or a sudo worker problem.
export error LeanError = CommandFailed(argv: List[Str], returncode: Int, stderr: Str) | MissingExecutable(detail: Str) | HostFailure(detail: Str) | WorkerNotRunning(detail: Str) | WorkerFailure(detail: Str)

## One titled group of launchd labels to disable in one domain.
export type DisableSection = {title: Str, domain: Domain, labels: List[Str]}
## A service that must stay enabled; an optional one is a third-party product that may not be installed.
export type PreserveCheck = {label: Str, desc: Str, domain: Domain, optional: Bool}
## One titled group of preserve checks.
export type PreserveSection = {title: Str, checks: List[PreserveCheck]}
## One managed defaults write: domain, key, the read-back text meaning already set, value type and value.
export type DefaultSpec = {domain: Str, key: Str, expected: Str, kind: DefaultKind, value: Str, system: Bool}
## One titled group of managed user preferences.
export type DefaultGroup = {title: Str, specs: List[DefaultSpec]}
## A preference domain and key.
export type KeyRef = {domain: Str, key: Str}
## One pmset setting.
export type PmsetRow = {scope: PowerScope, key: Str, value: Str}
## The outcome of one command: argv, exit status (negative for a signal), stdout and stderr.
export type Completed = {argv: List[Str], returncode: Int, stdout: Str, stderr: Str}
## A running sudo worker: its request and response descriptors and the files that report readiness and exit status.
export type Worker = {requests: Int, responses: Int, directory: Path, ready: Path, status: Path}
## The host seam of a run: the sudo worker, when started, and where output goes.
export type Host = {worker: Worker?, out: Sink, err: Sink}
## What a run manages: label sections, preserve checks, launchd directories, the label cache directory and the log command.
export type Plan = {sections: List[DisableSection], preserve: List[PreserveSection], launchd_dirs: List[Str], cache_dir: Str, log: List[Str]}
type ReplyOk = {returncode: Int, stdout: Str, stderr: Str}
type ReplyFailure = {error: Str, error_type: Str}

## The three lists an audit reports.
export type Findings = {stale_targets: List[Str], stale_preserve: List[Str], candidates: List[Str]}
## The mutable-by-replacement state of one run.
export type State = {mode: Mode, uid: Int, macos_version: Str, os_name: Str, os_major: Str, real_labels: Set[Str], audit_targets: Set[Str], audit_preserve: Set[Str], disabled_user: Set[Str], disabled_system: Set[Str], pending_system: List[Str], n_applied: Int, n_skipped: Int, n_unchanged: Int, n_kill_denied: Int, verify_fail: Int}

## Every launchd label this policy disables, by section.
export const DISABLE_SECTIONS: List[DisableSection] = [
  {title: "Siri & Assistant", domain: Gui, labels: [
    "com.apple.assistant_service",
    "com.apple.assistant_cdmd",
    "com.apple.assistantd",
    "com.apple.Siri.agent",
    "com.apple.siriknowledged",
    "com.apple.siriactionsd",
    "com.apple.sirittsd",
    "com.apple.SiriTTSTrainingAgent",
    "com.apple.siriinferenced",
    "com.apple.corespeechd",
    "com.apple.DictationIM",
    "com.apple.speech.speechdatainstallerd",
    "com.apple.parsec-fbf",
    "com.apple.parsecd",
    "com.apple.suggestd",
    "com.apple.proactived",
    "com.apple.proactiveeventtrackerd",
    "com.apple.ContextStoreAgent",
    "com.apple.duetexpertd",
    "com.apple.siriappintentsd",
    "com.apple.campo",
  ]},
  {title: "Apple Intelligence & ML", domain: Gui, labels: [
    "com.apple.intelligenceplatformd",
    "com.apple.intelligenceflowd",
    "com.apple.intelligencecontextd",
    "com.apple.intelligencetasksd",
    "com.apple.intelligentroutingd",
    "com.apple.knowledgeconstructiond",
    "com.apple.generativeexperiencesd",
    "com.apple.privatecloudcomputed",
    "com.apple.textunderstandingd",
    "com.apple.ciphermld",
    "com.apple.milod",
    "com.apple.mlhostd",
    "com.apple.mlruntimed",
    "com.apple.ModelCatalogAgent",
    "com.apple.imageplaygroundd",
    "com.apple.visualintelligenced",
  ]},
  {title: "Telemetry & Analytics", domain: Gui, labels: [
    "com.apple.ap.adprivacyd",
    "com.apple.ap.promotedcontentd",
    "com.apple.BiomeAgent",
    "com.apple.biomesyncd",
    "com.apple.UsageTrackingAgent",
    "com.apple.triald",
    "com.apple.inputanalyticsd",
    "com.apple.dprivacyd",
    "com.apple.diagnostics_agent",
    "com.apple.diagnosticspushd",
    "com.apple.DiagnosticsReporter",
    "com.apple.feedbackd",
    "com.apple.betaenrollmentagent",
    "com.apple.appleseed.seedusaged",
    "com.apple.appleseed.seedusaged.postinstall",
    "com.apple.amsengagementd",
    "com.apple.analyticsagent",
    "com.apple.geoanalyticsd",
    "com.apple.metrickitd",
    "com.apple.diagnosticextensionsd",
    "com.apple.backgroundassets.user",
    "com.apple.spindump_agent",
    "com.apple.webprivacyd",
    "com.apple.ecosystemagent",
  ]},
  {title: "Apple Apps (Music, News, Weather, Games, Maps, etc.)", domain: Gui, labels: [
    "com.apple.AMPArtworkAgent",
    "com.apple.AMPDeviceDiscoveryAgent",
    "com.apple.AMPLibraryAgent",
    "com.apple.AMPDevicesAgent",
    "com.apple.AMPSystemPlayerAgent",
    "com.apple.amp.mediasharingd",
    "com.apple.itunescloudd",
    "com.apple.newsd",
    "com.apple.financed",
    "com.apple.tipsd",
    "com.apple.weatherd",
    "com.apple.sportsd",
    "com.apple.shazamd",
    "com.apple.voicememod",
    "com.apple.watchlistd",
    "com.apple.videosubscriptionsd",
    "com.apple.gamed",
    "com.apple.GameController.gamecontrolleragentd",
    "com.apple.GamePolicyAgent",
    "com.apple.gamesaved",
    "com.apple.replayd",
    "com.apple.remindd",
    "com.apple.passd",
    "com.apple.Maps.mapspushd",
    "com.apple.maps.destinationd",
    "com.apple.Maps.mapssyncd",
    "com.apple.homed",
    "com.apple.homeenergyd",
    "com.apple.homeeventsd",
    "com.apple.followupd",
    "com.apple.sociallayerd",
    "com.apple.StatusKitAgent",
    "com.apple.studentd",
    "com.apple.stickersd",
    "com.apple.navd",
    "com.apple.amsondevicestoraged",
    "com.apple.amsaccountsd",
    "com.apple.avatarsd",
    "com.apple.mobiletimerd",
    "com.apple.appplaceholdersyncd",
  ]},
  {title: "iMessage, FaceTime & Phone", domain: Gui, labels: [
    "com.apple.imagent",
    "com.apple.imautomatichistorydeletionagent",
    "com.apple.imcore.imtransferagent",
    "com.apple.CallHistoryPluginHelper",
    "com.apple.CallHistorySyncHelper",
    "com.apple.callhistoryd",
    "com.apple.callintelligenced",
    "com.apple.telephonyutilities.callservicesd",
    "com.apple.facetimemessagestored",
    "com.apple.CommCenter",
  ]},
  {title: "Continuity (keeping sharingd/rapportd for AirDrop & AirPlay)", domain: Gui, labels: [
    "com.apple.ensemble",
    "com.apple.sidecar-relay",
    "com.apple.sidecar-display-agent",
    "com.apple.coreservices.useractivityd",
    "com.apple.cmio.ContinuityCaptureAgent",
  ]},
  {title: "Family & Parental Controls", domain: Gui, labels: [
    "com.apple.familycircled",
    "com.apple.familycontrols.useragent",
    "com.apple.FamilyControlsAgent",
    "com.apple.familynotificationd",
    "com.apple.ScreenTimeAgent",
    "com.apple.askpermissiond",
    "com.apple.AskPermissionUI",
  ]},
  {title: "Screen Sharing", domain: Gui, labels: [
    "com.apple.screensharing.agent",
    "com.apple.screensharing.menuextra",
    "com.apple.screensharing.MessagesAgent",
  ]},
  {title: "Photos & Media Analysis", domain: Gui, labels: [
    "com.apple.photoanalysisd",
    "com.apple.mediaanalysisd",
    "com.apple.mediastream.mstreamd",
    "com.apple.cloudphotod",
  ]},
  {title: "Location Tracking & Find My", domain: Gui, labels: [
    "com.apple.routined",
    "com.apple.geodMachServiceBridge",
    "com.apple.knowledge-agent",
    "com.apple.icloud.searchpartyuseragent",
    "com.apple.findmy.findmylocateagent",
    "com.apple.findmymacmessenger",
    "com.apple.icloud.findmydeviced.findmydevice-user-agent",
  ]},
  {title: "Spotlight & Indexing", domain: Gui, labels: [
    "com.apple.Spotlight",
    "com.apple.corespotlightd",
    "com.apple.corespotlightservice",
    "com.apple.spotlightknowledged",
    "com.apple.spotlightknowledged.importer",
    "com.apple.spotlightknowledged.updater",
    "com.apple.managedcorespotlightd",
    "com.apple.metadata.mdbulkimport",
    "com.apple.metadata.mdwrite",
    "com.apple.metadata.mdflagwriter",
    "com.apple.mdworker.shared",
    "com.apple.mdworker.single.arm64",
    "com.apple.mdworker.single.x86_64",
    "com.apple.mdworker.sizing",
    "com.apple.mdworker.mail",
  ]},
  {title: "Mail (not using)", domain: Gui, labels: [
    "com.apple.email.maild",
    "com.apple.MENotificationService",
    "com.apple.icloudmailagent",
  ]},
  {title: "Safari (browser only — keeping PasswordBreachAgent for Passwords.app)", domain: Gui, labels: [
    "com.apple.SafariBookmarksSyncAgent",
    "com.apple.SafariNotificationAgent",
    "com.apple.SafariLaunchAgent",
    "com.apple.Safari.History",
    "com.apple.SafariHistoryServiceAgent",
    "com.apple.webinspectord",
  ]},
  {title: "App Store", domain: Gui, labels: [
    "com.apple.appstoreagent",
    "com.apple.appstorecomponentsd",
    "com.apple.commerce",
    "com.apple.storeaccountd",
    "com.apple.storedownloadd",
    "com.apple.storekitagent",
    "com.apple.storelegacy",
    "com.apple.storeassetd",
    "com.apple.storeuid",
    "com.apple.SoftwareUpdateNotificationManager",
  ]},
  {title: "Focus & Misc", domain: Gui, labels: [
    "com.apple.donotdisturbd",
    "com.apple.accessibility.MotionTrackingAgent",
    "com.apple.accessibility.heard",
    "com.apple.voicebankingd",
    "com.apple.dataaccess.dataaccessd",
    "com.apple.progressd",
    "com.apple.TMHelperAgent",
    "com.apple.translationd",
    "com.apple.peopled",
    "com.apple.contacts.donation-agent",
    "com.apple.ThreadCommissionerService",
    "com.apple.AssetCacheLocatorService",
    "com.apple.MobileAccessoryUpdater.fudHelperAgent",
    "com.apple.syncdefaultsd",
    "com.apple.recentsd",
    "com.apple.ReportCrash",
  ]},
  {title: "System — Siri", domain: Daemon, labels: [
    "com.apple.corespeechd_system",
  ]},
  {title: "System — Analytics", domain: Daemon, labels: [
    "com.apple.analyticsd",
    "com.apple.audioanalyticsd",
    "com.apple.diagnosticd",
    "com.apple.diagnosticservicesd",
    "com.apple.dprivacyd",
    "com.apple.ecosystemanalyticsd",
    "com.apple.ecosystemd",
    "com.apple.osanalytics.osanalyticshelper",
    "com.apple.usbctelemetryd",
    "com.apple.InstallerDiagnostics.installerdiagd",
    "com.apple.InstallerDiagnostics.installerdiagwatcher",
    "com.apple.wifianalyticsd",
    "com.apple.triald.system",
    "com.apple.sysmond",
    "com.apple.tailspind",
    "com.apple.cloudtelemetryd",
    "com.apple.libsqlite3.dbtelemetryd",
  ]},
  {title: "System — App Store", domain: Daemon, labels: [
    "com.apple.appstored",
    "com.apple.storereceiptinstaller",
  ]},
  {title: "System — Unused Services", domain: Daemon, labels: [
    "com.apple.backupd",
    "com.apple.backupd-helper",
    "com.apple.biomed",
    "com.apple.coreduetd",
    "com.apple.diagnosticextensions.osx.timemachine.helper",
    "com.apple.familycontrols",
    "com.apple.ftp-proxy",
    "com.apple.GameController.gamecontrollerd",
    "com.apple.gamepolicyd",
    "com.apple.netbiosd",
    "com.apple.screensharing",
    "com.apple.dhcp6d",
  ]},
  {title: "System — Wireless & Network Diagnostics", domain: Daemon, labels: [
    "com.apple.symptomsd",
    "com.apple.symptomsd-diag",
    "com.apple.spindump",
    "com.apple.nfcd",
  ]},
  {title: "System — Find My", domain: Daemon, labels: [
    "com.apple.findmymacd",
    "com.apple.findmy.findmybeaconingd",
    "com.apple.findmymacmessenger",
    "com.apple.icloud.findmydeviced",
    "com.apple.icloud.searchpartyd",
  ]},
  {title: "System — Spotlight Indexing", domain: Daemon, labels: [
    "com.apple.diagnosticextensions.osx.spotlight.helper",
    "com.apple.metadata.mds.index",
    "com.apple.metadata.mds.scan",
    "com.apple.metadata.mds.spindump",
  ]},
]

## Every service this policy verifies stays enabled, by section.
export const PRESERVE_SECTIONS: List[PreserveSection] = [
  {title: "Verify: QuickLook", checks: [
    {label: "com.apple.quicklook", desc: "QuickLook", domain: Gui, optional: false},
    {label: "com.apple.quicklook.ui.helper", desc: "QuickLook UI helper", domain: Gui, optional: false},
    {label: "com.apple.quicklook.ThumbnailsAgent", desc: "QuickLook thumbnails", domain: Gui, optional: false},
  ]},
  {title: "Verify: AirDrop & AirPlay", checks: [
    {label: "com.apple.sharingd", desc: "AirDrop/sharing daemon", domain: Gui, optional: false},
    {label: "com.apple.AirPlayUIAgent", desc: "AirPlay UI", domain: Gui, optional: false},
    {label: "com.apple.rapportd", desc: "Device discovery (rapportd)", domain: Gui, optional: false},
    {label: "com.apple.RapportUIAgent", desc: "Device discovery UI", domain: Gui, optional: false},
    {label: "com.apple.bluetoothuserd", desc: "Bluetooth user agent", domain: Gui, optional: false},
    {label: "com.apple.AirPlayXPCHelper", desc: "AirPlay XPC helper", domain: Daemon, optional: false},
    {label: "com.apple.bluetoothd", desc: "Bluetooth daemon", domain: Daemon, optional: false},
    {label: "com.apple.rapportd", desc: "Device discovery daemon", domain: Daemon, optional: false},
  ]},
  {title: "Verify: iCloud Drive", checks: [
    {label: "com.apple.bird", desc: "iCloud Drive sync (bird)", domain: Gui, optional: false},
    {label: "com.apple.cloudd", desc: "iCloud core daemon", domain: Gui, optional: false},
    {label: "com.apple.nsurlsessiond", desc: "Network transfers", domain: Gui, optional: false},
    {label: "com.apple.FileProvider", desc: "File Provider framework", domain: Gui, optional: false},
    {label: "com.apple.iCloudNotificationAgent", desc: "iCloud push notifications", domain: Gui, optional: false},
    {label: "com.apple.protectedcloudstorage.protectedcloudkeysyncing", desc: "Cloud encryption keys", domain: Gui, optional: false},
    {label: "com.apple.cloudd", desc: "iCloud system daemon", domain: Daemon, optional: false},
    {label: "com.apple.nsurlsessiond", desc: "Network transfers (system)", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Apple Passwords", checks: [
    {label: "com.apple.AuthenticationServicesCore.AuthenticationServicesAgent", desc: "Authentication services", domain: Gui, optional: false},
    {label: "com.apple.LocalAuthentication.UIAgent", desc: "Local auth UI (Touch ID prompts)", domain: Gui, optional: false},
    {label: "com.apple.swcd", desc: "Shared Web Credentials", domain: Gui, optional: false},
    {label: "com.apple.AutoFillPanel", desc: "AutoFill panel", domain: Gui, optional: false},
    {label: "com.apple.accountsd", desc: "Account management", domain: Gui, optional: false},
    {label: "com.apple.akd", desc: "Auth Kit (Apple ID)", domain: Gui, optional: false},
    {label: "com.apple.security.cloudkeychainproxy3", desc: "iCloud Keychain sync", domain: Gui, optional: false},
    {label: "com.apple.Safari.PasswordBreachAgent", desc: "Password breach monitoring", domain: Gui, optional: false},
  ]},
  {title: "Verify: Notes", checks: [
    {label: "com.apple.synapse.contentlinkingd", desc: "Notes content linking", domain: Gui, optional: false},
  ]},
  {title: "Verify: Camera & Video Calls", checks: [
    {label: "com.apple.videoconference.camera", desc: "Video conferencing camera", domain: Gui, optional: false},
    {label: "com.apple.cmio.LaunchCMIOUserExtensionsAgent", desc: "Camera extensions", domain: Gui, optional: false},
    {label: "com.apple.ptpcamerad", desc: "Camera daemon", domain: Gui, optional: false},
  ]},
  {title: "Verify: AirPods & Bluetooth Audio", checks: [
    {label: "com.apple.BTServer.cloudpairing", desc: "BT cloud pairing (cross-device AirPods)", domain: Gui, optional: false},
    {label: "com.apple.bluetoothd", desc: "Bluetooth daemon", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Touch ID", checks: [
    {label: "com.apple.biometrickitd", desc: "Touch ID", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Core UI", checks: [
    {label: "com.apple.Dock.agent", desc: "Dock", domain: Gui, optional: false},
    {label: "com.apple.Finder", desc: "Finder", domain: Gui, optional: false},
    {label: "com.apple.WindowManager.agent", desc: "Window Manager", domain: Gui, optional: false},
    {label: "com.apple.SystemUIServer.agent", desc: "System UI Server", domain: Gui, optional: false},
    {label: "com.apple.controlcenter", desc: "Control Center", domain: Gui, optional: false},
    {label: "com.apple.WindowServer", desc: "WindowServer", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Input & Clipboard", checks: [
    {label: "com.apple.pboard", desc: "Clipboard (pasteboard)", domain: Gui, optional: false},
    {label: "com.apple.imklaunchagent", desc: "Input method framework", domain: Gui, optional: false},
    {label: "com.apple.keyboardservicesd", desc: "Keyboard services", domain: Gui, optional: false},
    {label: "com.apple.TextInputMenuAgent", desc: "Text input menu", domain: Gui, optional: false},
  ]},
  {title: "Verify: Notifications", checks: [
    {label: "com.apple.notificationcenterui.agent", desc: "Notification Center", domain: Gui, optional: false},
    {label: "com.apple.usernoted", desc: "User notifications", domain: Gui, optional: false},
    {label: "com.apple.usernotificationsd", desc: "Notification delivery", domain: Gui, optional: false},
  ]},
  {title: "Verify: Audio", checks: [
    {label: "com.apple.audio.coreaudiod", desc: "Core Audio", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Networking", checks: [
    {label: "com.apple.mDNSResponder.reloaded", desc: "DNS/Bonjour", domain: Daemon, optional: false},
    {label: "com.apple.configd", desc: "Network configuration", domain: Daemon, optional: false},
    {label: "com.apple.airportd", desc: "WiFi", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Security & Auth", checks: [
    {label: "com.apple.securityd", desc: "Security daemon", domain: Daemon, optional: false},
    {label: "com.apple.opendirectoryd", desc: "Directory services", domain: Daemon, optional: false},
    {label: "com.apple.sandboxd", desc: "App sandbox", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Disk & Filesystem", checks: [
    {label: "com.apple.diskarbitrationd", desc: "Disk Arbitration", domain: Daemon, optional: false},
    {label: "com.apple.apfsd", desc: "APFS filesystem", domain: Daemon, optional: false},
  ]},
  {title: "Verify: Calendar", checks: [
    {label: "com.apple.calaccessd", desc: "Calendar access", domain: Gui, optional: false},
  ]},
  {title: "Verify: Photos", checks: [
    {label: "com.apple.photolibraryd", desc: "Photos library", domain: Gui, optional: false},
  ]},
  {title: "Verify: MDM & Endpoint Security", checks: [
    {label: "io.kandji.Kandji", desc: "Kandji MDM", domain: Gui, optional: true},
    {label: "com.crowdstrike.falcon.UserAgent", desc: "CrowdStrike Falcon", domain: Gui, optional: true},
  ]},
  {title: "Verify: Spell Check & Language", checks: [
    {label: "com.apple.applespell", desc: "Spell checking", domain: Gui, optional: false},
    {label: "com.apple.naturallanguaged", desc: "Natural language processing", domain: Gui, optional: false},
  ]},
]

## The managed user preferences, by section.
export const USER_DEFAULTS: List[DefaultGroup] = [
  {title: "System Preferences", specs: [
    {domain: "com.apple.assistant.support", key: "Assistant Enabled", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.Siri", key: "StatusMenuVisible", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.Siri", key: "UserHasDeclinedEnable", expected: "1", kind: Flag, value: "true", system: false},
    {domain: "com.apple.Siri", key: "VoiceTriggerUserEnabled", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.Siri", key: "AppleIntelligenceEnabled", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.Siri", key: "LLMEnable", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.CloudSubscriptionFeatures.optIn", key: "545129924", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.lookup.shared", key: "LookupSuggestionsDisabled", expected: "1", kind: Flag, value: "true", system: false},
  ]},
  {title: "App Store Preferences", specs: [
    {domain: "com.apple.commerce", key: "AutoUpdate", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.commerce", key: "AutoUpdateRestartRequired", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.SoftwareUpdate", key: "AutomaticCheckEnabled", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.SoftwareUpdate", key: "AutomaticDownload", expected: "0", kind: Flag, value: "false", system: false},
  ]},
  {title: "CrashReporter Preferences", specs: [
    {domain: "com.apple.CrashReporter", key: "DialogType", expected: "none", kind: Text, value: "none", system: false},
  ]},
  {title: "App Quit & Screensaver Preferences", specs: [
    {domain: "NSGlobalDomain", key: "NSQuitAlwaysKeepsWindows", expected: "0", kind: Flag, value: "false", system: false},
    {domain: "com.apple.screensaver", key: "idleTime", expected: "0", kind: Whole, value: "0", system: false},
    {domain: "NSGlobalDomain", key: "NSDocumentSaveNewDocumentsToCloud", expected: "0", kind: Flag, value: "false", system: false},
  ]},
]

## The managed animation and transparency preferences.
export const PERFORMANCE_DEFAULTS: List[DefaultSpec] = [
  {domain: "NSGlobalDomain", key: "NSAutomaticWindowAnimationsEnabled", expected: "0", kind: Flag, value: "false", system: false},
  {domain: "NSGlobalDomain", key: "NSWindowResizeTime", expected: "0.001", kind: Real, value: "0.001", system: false},
  {domain: "com.apple.dock", key: "launchanim", expected: "0", kind: Flag, value: "false", system: false},
  {domain: "com.apple.dock", key: "autohide-delay", expected: "0", kind: Real, value: "0", system: false},
  {domain: "com.apple.dock", key: "autohide-time-modifier", expected: "0.1", kind: Real, value: "0.1", system: false},
  {domain: "com.apple.dock", key: "expose-animation-duration", expected: "0.1", kind: Real, value: "0.1", system: false},
  {domain: "NSGlobalDomain", key: "NSScrollAnimationEnabled", expected: "0", kind: Flag, value: "false", system: false},
  {domain: "com.apple.universalaccess", key: "reduceTransparency", expected: "1", kind: Flag, value: "true", system: false},
  {domain: "com.apple.universalaccess", key: "reduceMotion", expected: "1", kind: Flag, value: "true", system: false},
]

## The system preference that stops mDNS multicast advertisements.
export const MDNS_DEFAULT: DefaultSpec = {domain: "/Library/Preferences/com.apple.mDNSResponder.plist", key: "NoMulticastAdvertisements", expected: "1", kind: Flag, value: "YES", system: true}
## The system preference that stops captive portal probing.
export const CAPTIVE_DEFAULT: DefaultSpec = {domain: "/Library/Preferences/SystemConfiguration/com.apple.captive.control", key: "Active", expected: "0", kind: Flag, value: "false", system: true}

## The pmset settings written by apply.
export const PMSET_APPLY: List[PmsetRow] = [
  {scope: Battery, key: "powernap", value: "0"},
  {scope: Battery, key: "tcpkeepalive", value: "0"},
  {scope: Battery, key: "proximitywake", value: "0"},
  {scope: Battery, key: "womp", value: "0"},
  {scope: Battery, key: "ttyskeepawake", value: "0"},
  {scope: Battery, key: "standbydelayhigh", value: "600"},
  {scope: Battery, key: "standbydelaylow", value: "600"},
  {scope: Battery, key: "highstandbythreshold", value: "50"},
  {scope: Battery, key: "hibernatemode", value: "0"},
  {scope: Charger, key: "hibernatemode", value: "3"},
  {scope: Battery, key: "displaysleep", value: "2"},
  {scope: Battery, key: "sleep", value: "10"},
  {scope: Battery, key: "autopoweroff", value: "1"},
  {scope: Battery, key: "autopoweroffdelay", value: "1800"},
]

## The pmset settings written by revert.
export const PMSET_REVERT: List[PmsetRow] = [
  {scope: Battery, key: "powernap", value: "1"},
  {scope: Battery, key: "tcpkeepalive", value: "1"},
  {scope: Battery, key: "proximitywake", value: "1"},
  {scope: Battery, key: "womp", value: "1"},
  {scope: Battery, key: "ttyskeepawake", value: "1"},
  {scope: Battery, key: "standbydelayhigh", value: "86400"},
  {scope: Battery, key: "standbydelaylow", value: "10800"},
  {scope: Battery, key: "highstandbythreshold", value: "50"},
  {scope: Battery, key: "hibernatemode", value: "3"},
  {scope: Charger, key: "hibernatemode", value: "3"},
  {scope: Battery, key: "displaysleep", value: "5"},
  {scope: Battery, key: "sleep", value: "10"},
  {scope: Battery, key: "autopoweroff", value: "1"},
  {scope: Battery, key: "autopoweroffdelay", value: "28800"},
]

## The launchd plist directories indexed for labels.
export const LAUNCHD_DIRS: List[Str] = [
  "/System/Library/LaunchAgents",
  "/System/Library/LaunchDaemons",
  "/Library/LaunchAgents",
  "/Library/LaunchDaemons",
]

## Preview lines for each user preference section.
export const USER_DEFAULTS_PREVIEW: Map[List[Str]] = {
  "System Preferences": [
    "  would disable Siri (assistant, menu bar, voice trigger)",
    "  would disable Apple Intelligence (feature flags and on-device LLM)",
    "  would disable Spotlight suggestions",
  ],
  "App Store Preferences": [
    "  would disable App Store auto-check, auto-download, auto-update",
  ],
  "CrashReporter Preferences": [
    "  would suppress crash dialogs",
  ],
  "App Quit & Screensaver Preferences": [
    "  would disable window state save on quit",
    "  would disable screensaver (direct to display sleep)",
    "  would default new document save location to local (not iCloud)",
  ],
}

## The keys deleted when each user preference section is reverted.
export const USER_DEFAULTS_REVERT: Map[List[KeyRef]] = {
  "System Preferences": [
    {domain: "com.apple.assistant.support", key: "Assistant Enabled"},
    {domain: "com.apple.Siri", key: "StatusMenuVisible"},
    {domain: "com.apple.Siri", key: "UserHasDeclinedEnable"},
    {domain: "com.apple.Siri", key: "VoiceTriggerUserEnabled"},
    {domain: "com.apple.Siri", key: "AppleIntelligenceEnabled"},
    {domain: "com.apple.Siri", key: "LLMEnable"},
    {domain: "com.apple.CloudSubscriptionFeatures.optIn", key: "545129924"},
    {domain: "com.apple.lookup.shared", key: "LookupSuggestionsDisabled"},
  ],
  "App Store Preferences": [
    {domain: "com.apple.commerce", key: "AutoUpdate"},
    {domain: "com.apple.commerce", key: "AutoUpdateRestartRequired"},
    {domain: "com.apple.SoftwareUpdate", key: "AutomaticCheckEnabled"},
    {domain: "com.apple.SoftwareUpdate", key: "AutomaticDownload"},
  ],
  "CrashReporter Preferences": [
    {domain: "com.apple.CrashReporter", key: "DialogType"},
  ],
  "App Quit & Screensaver Preferences": [
    {domain: "NSGlobalDomain", key: "NSQuitAlwaysKeepsWindows"},
    {domain: "com.apple.screensaver", key: "idleTime"},
    {domain: "NSGlobalDomain", key: "NSDocumentSaveNewDocumentsToCloud"},
  ],
}

## Completion lines for each user preference section.
export const USER_DEFAULTS_DONE: Map[List[Str]] = {
  "System Preferences": [
    "  Siri fully disabled (assistant, menu bar, voice trigger)",
    "  Apple Intelligence disabled (feature flags and on-device LLM)",
    "  Spotlight suggestions disabled",
  ],
  "App Store Preferences": [
    "  App Store auto-check, auto-download, auto-update disabled",
  ],
  "CrashReporter Preferences": [
    "  Crash dialogs suppressed",
  ],
  "App Quit & Screensaver Preferences": [
    "  Window state on quit disabled, screensaver disabled, new docs default to local",
  ],
}

## The revert completion line for each user preference section.
export const USER_DEFAULTS_RESTORED: Map[Str] = {
  "System Preferences": "  Preferences restored to defaults",
  "App Store Preferences": "  App Store preferences restored to defaults",
  "CrashReporter Preferences": "  CrashReporter preferences restored to defaults",
  "App Quit & Screensaver Preferences": "  App quit and screensaver preferences restored to defaults",
}
const DISABLED_RE = rx"""\x22([^\x22]+)\x22\s*=>\s*(disabled|true)\b"""
const PID_RE = rx"""pid\s*=\s*(\d+)"""
const VPN_SKIP_RE = rx"""[Tt]ailscale|VPN|[Vv]pn|utun"""
const AUDIT_CANDIDATE_RE = rx"""(?i)intellig|siri|campo|analytic|telemetry|biome|trial|diagnos|genmoji|playground|writing\.tool|backgroundtask|background\.task"""
const WORKER_SHELL = "req=$1 resp=$2 ready=$3 status=$4; shift 4; exec <\"$req\" >\"$resp\"; : >\"$ready\"; \"$@\"; printf '%s\\n' \"$?\" >\"$status.tmp\" && mv \"$status.tmp\" \"$status\""
const USAGE = "usage: macos lean [-h] [--dry-run | --audit | --revert]"
const HELP_BODY = """
Make macOS lean: disable unnecessary services, converge preferences.

options:
  -h, --help  show this help message and exit
  --dry-run   preview; stale labels flagged, no changes
  --audit     validate labels vs live OS; no sudo, no changes
  --revert    re-enable everything this script manages; power and preference
              settings return to this script's defaults, not to their values
              before apply

Always run --audit first after an OS upgrade, then --dry-run, then apply.
"""

const LONG_OPTIONS = ["--help", "--dry-run", "--audit", "--revert"]

pure os_name_for_major(major: Str) -> Str {
  if major == "15" { return "Sequoia" }
  if major == "26" { return "Tahoe" }
  if major == "27" { return "Golden Gate" }
  "unvalidated (lists verified on 15/26; 27 by --audit)"
}

pure is_vpn_service(name: Str) -> Bool {
  VPN_SKIP_RE.matches(name)
}

pure parse_disabled_output(text: Str) -> Set[Str] {
  var labels: Set[Str] = [].to_set()
  for found in DISABLED_RE.find(text) {
    labels = labels.add(DISABLED_RE.captures(found.text)[1])
  }
  labels
}

pure strip_networkservice(raw: Str) -> Str {
  if raw.starts_with("* ") { raw[2..] } else { raw }
}

## Computes stale disable targets, stale preserve checks and new-service candidates.
export pure audit_findings(real: Set[Str], targets: Set[Str], preserve: Set[Str]) -> Findings {
  let stale_targets = [label for label in targets.to_list() if label not in real] |> sort()
  let stale_preserve = [label for label in preserve.to_list() if label not in real] |> sort()
  let candidates = [label for label in real.to_list() if label not in targets and label not in preserve and AUDIT_CANDIDATE_RE.matches(label)] |> sort()
  Findings(stale_targets: stale_targets, stale_preserve: stale_preserve, candidates: candidates)
}

pure is_mutating(mode: Mode) -> Bool {
  match mode {
    Apply => true
    Revert => true
    DryRun => false
    Audit => false
  }
}

pure previews(mode: Mode) -> Bool {
  !is_mutating(mode)
}

## The defaults flag of a value type.
export pure default_flag(kind: DefaultKind) -> Str {
  match kind {
    Flag => "-bool"
    Text => "-string"
    Whole => "-int"
    Real => "-float"
  }
}

## The pmset flag of a power source.
export pure power_flag(scope: PowerScope) -> Str {
  match scope {
    Battery => "-b"
    Charger => "-c"
  }
}

## Builds an empty run state.
export proc new_state(mode: Mode, uid: Int, macos_version: Str, os_name: Str, os_major: Str) -> State {
  let empty: Set[Str] = [].to_set()
  State(mode: mode, uid: uid, macos_version: macos_version, os_name: os_name, os_major: os_major, real_labels: empty, audit_targets: empty, audit_preserve: empty, disabled_user: empty, disabled_system: empty, pending_system: [], n_applied: 0, n_skipped: 0, n_unchanged: 0, n_kill_denied: 0, verify_fail: 0)
}

## A host that writes to the terminal and has no sudo worker.
export proc terminal_host() -> Host {
  Host(worker: null, out: Terminal, err: Terminal)
}

## The managed plan used by the macos lean command.
export proc default_plan() -> Result[Plan, Error] {
  let log = if p"/usr/bin/log".exists()? { ["/usr/bin/log"] } else { ["log"] }
  Ok(Plan(sections: DISABLE_SECTIONS, preserve: PRESERVE_SECTIONS, launchd_dirs: LAUNCHD_DIRS, cache_dir: "/tmp", log: log))
}

proc append_line(location: Path, line: Str) -> Result[Unit, Error] {
  let before = if location.exists()? { location.read_text()? } else { "" }
  location.write(before + line + "\n")
}

## Writes one output line.
export proc say(host: Host, line: Str) -> Result[Unit, Error] {
  match host.out {
    Terminal => print $line
    Capture(location) => append_line(location, line)?
  }
  Ok()
}

## Writes one error line.
export proc say_error(host: Host, line: Str) -> Result[Unit, Error] {
  match host.err {
    Terminal => eprint $line
    Capture(location) => append_line(location, line)?
  }
  Ok()
}

proc section(host: Host, title: Str) -> Result[Unit, Error] {
  say(host, "")?
  say(host, f"=== {title} ===")?
  io.flush_stdout()
}

pure py_repr(text: Str) -> Str {
  let escaped = text.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  if "'" in escaped and !("\"" in escaped) { "\"" + escaped + "\"" } else { "'" + escaped.replace("'", with: "\\'") + "'" }
}

## Renders a lean error for display.
export pure describe(failure: Error) -> Str {
  match failure {
    LeanError.CommandFailed {argv: argv, returncode: code, stderr: _} => f"{py_repr_list(argv)} exited with status {code}"
    LeanError.MissingExecutable {detail: detail} => detail
    LeanError.HostFailure {detail: detail} => detail
    LeanError.WorkerNotRunning {detail: detail} => detail
    LeanError.WorkerFailure {detail: detail} => detail
    else => failure.message
  }
}

pure py_repr_list(items: List[Str]) -> Str {
  "[" + [py_repr(item) for item in items].join(", ") + "]"
}

proc status_code(status: Status) -> Result[Int, Error] {
  if status.signaled() { Ok(0 - status.signal_number()?) } else { Ok(status.exit_code()?) }
}

proc run_local(argv: List[Str]) -> Result[Completed, Error] {
  return Err(LeanError.HostFailure("empty command")) when argv.is_empty()
  let outcome = try run.capture --text @argv < "/dev/null"
  match outcome {
    Ok(out) => Ok(Completed(argv: argv, returncode: status_code(out.status)?, stdout: out.stdout, stderr: out.stderr))
    Err(failure) => {
      if failure is NotFound {
        Err(LeanError.MissingExecutable(f"[Errno 2] No such file or directory: {py_repr(argv[0])}"))
      } else if failure is PermissionDenied {
        Err(LeanError.HostFailure(f"[Errno 13] Permission denied: {py_repr(argv[0])}"))
      } else {
        Err(LeanError.HostFailure(failure.message))
      }
    }
  }
}

proc write_all(descriptor: Int, data: Bytes) -> Result[Unit, Error] {
  var rest = data
  while !rest.is_empty() {
    let written = unix.write_fd(descriptor, rest)?
    rest = rest.slice(written)
  }
  Ok()
}

proc read_reply_line(worker: Worker) -> Result[Str, Error] {
  var buffer = b""
  loop {
    var ready = unix.poll_fd(worker.responses, ["readable"], 50)?
    if ready.is_empty() and worker.status.exists()? {
      ready = unix.poll_fd(worker.responses, ["readable"], 0)?
      if ready.is_empty() { return Ok("") }
    }
    continue when ready.is_empty()
    let chunk = unix.read_fd(worker.responses, 65536)?
    return Ok("") when chunk.is_empty()
    buffer = bytes.concat([buffer, chunk])
    break when chunk.byte_at(chunk.len() - 1) == 10
  }
  Ok(buffer.utf8()?.trim())
}

proc run_worker(worker: Worker, argv: List[Str]) -> Result[Completed, Error] {
  write_all(worker.requests, bytes.from_text(json.encode(argv)? + "\n"))?
  let line = read_reply_line(worker)?
  return Err(LeanError.WorkerFailure("sudo worker exited before returning a command result")) when line == ""
  let decoded = json.decode(line)?
  let failure = decoded.require(ReplyFailure)
  match failure {
    Ok(reply) => {
      if reply.error_type == "FileNotFoundError" { return Err(LeanError.MissingExecutable(reply.error)) }
      return Err(LeanError.HostFailure(reply.error))
    }
    Err(_) => {}
  }
  let reply = decoded.require(ReplyOk)?
  Ok(Completed(argv: argv, returncode: reply.returncode, stdout: reply.stdout, stderr: reply.stderr))
}

proc is_missing(failure: Error) -> Bool {
  failure is LeanError.MissingExecutable
}

## Runs a command as the user or through the sudo worker and applies the enforcement policy.
export proc execute(host: Host, argv: List[Str], privilege: Privilege, enforcement: Enforcement) -> Result[Completed, Error] {
  let attempt = match privilege {
    Plain => run_local(argv)
    Root => {
      if let worker = host.worker { run_worker(worker, argv) } else { Err(LeanError.WorkerNotRunning("sudo worker is not running")) }
    }
  }
  let completed = match attempt {
    Ok(done) => done
    Err(failure) => {
      if enforcement == Probe and is_missing(failure) {
        Completed(argv: argv, returncode: 127, stdout: "", stderr: describe(failure))
      } else {
        return Err(failure)
      }
    }
  }
  if enforcement == Enforce and completed.returncode != 0 {
    return Err(LeanError.CommandFailed(argv: argv, returncode: completed.returncode, stderr: completed.stderr))
  }
  Ok(completed)
}

## Runs a command as the user; a nonzero status is an error.
export proc command(host: Host, argv: List[Str]) -> Result[Completed, Error] {
  execute(host, argv, Plain, Enforce)
}

## Runs a command as the user and returns its status; a missing executable reports status 127.
export proc probe(host: Host, argv: List[Str]) -> Result[Completed, Error] {
  execute(host, argv, Plain, Probe)
}

## Runs a command through the sudo worker; a nonzero status is an error.
export proc elevated(host: Host, argv: List[Str]) -> Result[Completed, Error] {
  execute(host, argv, Root, Enforce)
}

## Runs a command through the sudo worker and returns its status.
export proc elevated_probe(host: Host, argv: List[Str]) -> Result[Completed, Error] {
  execute(host, argv, Root, Probe)
}

pure label_of(value: plist.Value) -> Str? {
  match value {
    plist.Dict(entries) => {
      if "Label" not in entries { return null }
      let looked = entries.get("Label")
      match looked {
        Ok(found) => match found {
          plist.Text(text) => if text == "" { null } else { text }
          else => null
        }
        Err(_) => null
      }
    }
    else => null
  }
}

proc loaded_label(location: Path) -> Str? {
  let opened = location.read_bytes()
  let data = match opened {
    Ok(found) => found
    Err(_) => { return null }
  }
  let decoded = plist.loads(data)
  match decoded {
    Ok(value) => label_of(value)
    Err(_) => null
  }
}

proc plutil_label(host: Host, location: Path) -> Result[Str?, Error] {
  let done = probe(host, ["plutil", "-extract", "Label", "raw", location.display()])?
  let candidate = done.stdout.trim()
  if done.returncode == 0 and candidate != "" { Ok(candidate) } else { Ok(null) }
}

## Reads the Label of a launchd plist, falling back to plutil when the plist codec cannot supply one.
export proc read_plist_label(host: Host, location: Path) -> Result[Str?, Error] {
  if let found = loaded_label(location) { return Ok(found) }
  plutil_label(host, location)
}

## Collects the labels installed on this Mac, cached per OS build.
export proc build_label_index(host: Host, build_ver: Str, directories: List[Str], cache_dir: Str) -> Result[Set[Str], Error] {
  let cache = fp"{cache_dir}/macos-lean-index-{build_ver}.txt"
  if cache.is_file() ?? false {
    let cached = cache.read_text()
    match cached {
      Ok(text) => return Ok([line.trim() for line in text.lines() if line.trim() != ""].to_set())
      Err(_) => {}
    }
  }
  var labels: Set[Str] = [].to_set()
  for dirname in directories {
    let listed = fs.children(Path(dirname))
    let entries = match listed {
      Ok(found) => found
      Err(_) => { continue }
    }
    for entry in entries {
      continue when !entry.name.ends_with(".plist")
      let label = read_plist_label(host, entry.path)?
      if let found = label {
        labels = labels.add(found) when found != ""
      }
    }
  }
  if !labels.is_empty() {
    let body = [f"{label}\n" for label in labels.to_list() |> sort()].join("")
    let written = cache.write_atomic(body)
    match written {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  Ok(labels)
}

## Loads launchctl's disabled lists in apply mode; other modes read nothing.
export proc load_disabled_state(host: Host, state: State) -> Result[State, Error] {
  return Ok(state) when state.mode != Apply
  let mine = command(host, ["launchctl", "print-disabled", f"gui/{state.uid}"])?
  let daemons = elevated(host, ["launchctl", "print-disabled", "system"])?
  Ok({...state, disabled_user: parse_disabled_output(mine.stdout), disabled_system: parse_disabled_output(daemons.stdout)})
}

proc signal_listed_process(listing: Str) -> Unit {
  let found = PID_RE.captures(listing)
  if found.len() > 1 {
    let pid = found[1].parse_int() ?? 0
    if pid > 0 {
      let sent = process.kill(pid, "TERM")
      match sent {
        Ok(_) => {}
        Err(_) => {}
      }
    }
  }
}

## Applies the run mode to one user-domain label.
export proc disable_user(host: Host, state: State, label: Str) -> Result[State, Error] {
  let present = label in state.real_labels
  match state.mode {
    Audit => {
      say(host, if present { f"  {label}" } else { f"  STALE {label}" })?
      return Ok({...state, audit_targets: state.audit_targets.add(label)})
    }
    DryRun => {
      say(host, if present { f"  {label}" } else { f"  STALE {label} (not on {state.os_name} {state.macos_version} — would skip)" })?
      return Ok(state)
    }
    Revert => {
      let _ = command(host, ["launchctl", "enable", f"gui/{state.uid}/{label}"])?
      say(host, f"  + {label}")?
      return Ok({...state, n_applied: state.n_applied + 1})
    }
    Apply => {}
  }
  if !present {
    say(host, f"  STALE {label} (skipped)")?
    return Ok({...state, n_skipped: state.n_skipped + 1})
  }
  if label in state.disabled_user {
    say(host, f"  = {label} (already disabled)")?
    return Ok({...state, n_unchanged: state.n_unchanged + 1})
  }
  let _ = command(host, ["launchctl", "disable", f"gui/{state.uid}/{label}"])?
  let next = {...state, n_applied: state.n_applied + 1, disabled_user: state.disabled_user.add(label)}
  let info = probe(host, ["launchctl", "print", f"gui/{state.uid}/{label}"])?
  signal_listed_process(info.stdout)
  say(host, f"  - {label}")?
  Ok(next)
}

## Queues one system-domain label for the run mode.
export proc disable_system(host: Host, state: State, label: Str) -> Result[State, Error] {
  let present = label in state.real_labels
  match state.mode {
    Audit => {
      say(host, if present { f"  {label}" } else { f"  STALE {label}" })?
      return Ok({...state, audit_targets: state.audit_targets.add(label)})
    }
    DryRun => {
      say(host, if present { f"  {label}" } else { f"  STALE {label} (not on {state.os_name} {state.macos_version} — would skip)" })?
      return Ok(state)
    }
    Revert => {
      say(host, f"  + {label}")?
      return Ok({...state, pending_system: state.pending_system.push(label)})
    }
    Apply => {}
  }
  if !present {
    say(host, f"  STALE {label} (skipped)")?
    return Ok({...state, n_skipped: state.n_skipped + 1})
  }
  if label in state.disabled_system {
    say(host, f"  = {label} (already disabled)")?
    return Ok({...state, n_unchanged: state.n_unchanged + 1})
  }
  say(host, f"  - {label}")?
  Ok({...state, pending_system: state.pending_system.push(label)})
}

proc classify_kill(result: Completed) -> KillOutcome {
  if result.returncode == 0 or "No such process" in result.stderr { return Gone }
  if "Operation not permitted" in result.stderr { return Denied }
  Failed
}

## Applies the queued system labels together, then stops their processes.
export proc flush_system(host: Host, state: State) -> Result[State, Error] {
  if state.mode == Audit { return Ok({...state, pending_system: []}) }
  return Ok(state) when state.pending_system.is_empty()
  let labels = state.pending_system
  var next = {...state, pending_system: []}
  if state.mode == Revert {
    for label in labels {
      let _ = elevated(host, ["launchctl", "enable", f"system/{label}"])?
      next = {...next, n_applied: next.n_applied + 1}
    }
    return Ok(next)
  }
  for label in labels {
    let _ = elevated(host, ["launchctl", "disable", f"system/{label}"])?
    next = {...next, n_applied: next.n_applied + 1, disabled_system: next.disabled_system.add(label)}
  }
  for label in labels {
    let service = elevated_probe(host, ["launchctl", "print", f"system/{label}"])?
    let found = PID_RE.captures(service.stdout)
    continue when found.len() < 2
    let pid = found[1]
    let result = elevated_probe(host, ["kill", "-9", pid])?
    match classify_kill(result) {
      Gone => {}
      Denied => {
        next = {...next, n_kill_denied: next.n_kill_denied + 1}
        say(host, f"  ! macOS refused to stop PID {pid} for {label}; launchd is disabled, but the process remains running")?
      }
      Failed => {
        return Err(LeanError.CommandFailed(argv: result.argv, returncode: result.returncode, stderr: result.stderr))
      }
    }
  }
  Ok(next)
}

## Enables and verifies one preserved service, or reports it in a preview.
export proc ensure_service(host: Host, state: State, check: PreserveCheck) -> Result[State, Error] {
  let present = check.label in state.real_labels
  if check.optional and !present {
    say(host, f"  --  {check.desc} not installed ({check.label})")?
    return Ok(state)
  }
  if state.mode == Audit {
    if present {
      say(host, f"  --  {check.desc} ({check.label})")?
    } else {
      say(host, f"  STALE  {check.desc} ({check.label}) — preserve check can never pass")?
    }
    return Ok({...state, audit_preserve: state.audit_preserve.add(check.label)})
  }
  if state.mode == DryRun {
    say(host, f"  --  {check.desc} ({check.label})")?
    return Ok(state)
  }
  var loaded = false
  match check.domain {
    Gui => {
      let target = f"gui/{state.uid}/{check.label}"
      if state.mode != Revert {
        let _ = command(host, ["launchctl", "enable", target])?
      }
      loaded = probe(host, ["launchctl", "print", target])?.returncode == 0
    }
    Daemon => {
      let target = f"system/{check.label}"
      if state.mode != Revert {
        let _ = elevated(host, ["launchctl", "enable", target])?
      }
      loaded = elevated_probe(host, ["launchctl", "print", target])?.returncode == 0
    }
  }
  if loaded {
    say(host, f"  OK  {check.desc}")?
    return Ok(state)
  }
  say(host, f"  FAIL {check.desc} — not loaded ({check.label})")?
  Ok({...state, verify_fail: state.verify_fail + 1})
}

proc privilege_for(spec: DefaultSpec) -> Privilege {
  if spec.system { Root } else { Plain }
}

## Reads a preference value, or null when it cannot be read.
export proc defaults_read(host: Host, spec: DefaultSpec) -> Result[Str?, Error] {
  let done = execute(host, ["defaults", "read", spec.domain, spec.key], privilege_for(spec), Probe)?
  if done.returncode != 0 { Ok(null) } else { Ok(done.stdout.trim()) }
}

## Writes a preference when it differs; reports whether it changed.
export proc ensure_default(host: Host, spec: DefaultSpec) -> Result[Bool, Error] {
  let current = defaults_read(host, spec)?
  return Ok(false) when current == spec.expected
  let _ = execute(host, ["defaults", "write", spec.domain, spec.key, default_flag(spec.kind), spec.value], privilege_for(spec), Enforce)?
  Ok(true)
}

## Deletes a preference key when present.
export proc defaults_delete(host: Host, domain: Str, key: Str, privilege: Privilege) -> Result[Unit, Error] {
  let exported = execute(host, ["defaults", "export", domain, "-"], privilege, Enforce)?
  let value = plist.loads(bytes.from_text(exported.stdout))?
  let present = match value {
    plist.Dict(entries) => key in entries
    else => false
  }
  return Ok() when !present
  let _ = execute(host, ["defaults", "delete", domain, key], privilege, Enforce)?
  Ok()
}

## Converges Spotlight indexing and Time Machine.
export proc apply_spotlight_tmutil(host: Host, state: State) -> Result[Unit, Error] {
  section(host, "Spotlight Indexing (mdutil)")?
  match state.mode {
    DryRun => say(host, "  would run: sudo mdutil -a -i off")?
    Audit => say(host, "  would run: sudo mdutil -a -i off")?
    Revert => {
      let _ = elevated(host, ["mdutil", "-a", "-i", "on"])?
      say(host, "  Spotlight indexing re-enabled")?
    }
    Apply => {
      let _ = elevated(host, ["mdutil", "-a", "-i", "off"])?
      say(host, "  Indexing disabled")?
    }
  }
  section(host, "Time Machine")?
  match state.mode {
    DryRun => say(host, "  would disable Time Machine")?
    Audit => say(host, "  would disable Time Machine")?
    Revert => {
      let _ = elevated(host, ["tmutil", "enable"])?
      say(host, "  Time Machine re-enabled")?
    }
    Apply => {
      let _ = elevated(host, ["tmutil", "disable"])?
      say(host, "  Time Machine disabled")?
    }
  }
  Ok()
}

proc say_all(host: Host, lines: List[Str]) -> Result[Unit, Error] {
  for line in lines { say(host, line)? }
  Ok()
}

proc table_lines(table: Map[List[Str]], title: Str) -> Result[List[Str], Error] {
  table.get(title)
}

## Converges the managed user preferences.
export proc apply_user_defaults(host: Host, state: State) -> Result[Unit, Error] {
  for bundle in USER_DEFAULTS {
    section(host, bundle.title)?
    if previews(state.mode) {
      say_all(host, USER_DEFAULTS_PREVIEW.get(bundle.title)?)?
    } else if state.mode == Revert {
      for ref in USER_DEFAULTS_REVERT.get(bundle.title)? {
        defaults_delete(host, ref.domain, ref.key, Plain)?
      }
      say(host, USER_DEFAULTS_RESTORED.get(bundle.title)?)?
    } else {
      for spec in bundle.specs {
        let _ = ensure_default(host, spec)?
      }
      say_all(host, USER_DEFAULTS_DONE.get(bundle.title)?)?
    }
  }
  Ok()
}

## Converges animation and transparency preferences.
export proc apply_performance_defaults(host: Host, state: State) -> Result[Unit, Error] {
  section(host, "Performance Defaults")?
  if previews(state.mode) {
    say_all(host, [
      "  would disable window open/close animations",
      "  would set window resize time to 0.001s",
      "  would disable Dock launch bounce animation",
      "  would set Dock autohide delay to 0s, animation to 0.1s",
      "  would set Mission Control animation to 0.1s",
      "  would disable scroll animations",
      "  would enable reduce transparency",
      "  would enable reduce motion",
    ])?
  } else if state.mode == Revert {
    for spec in PERFORMANCE_DEFAULTS {
      defaults_delete(host, spec.domain, spec.key, Plain)?
    }
    let _ = command(host, ["killall", "Dock"])?
    say(host, "  Performance defaults restored (Dock restarted)")?
  } else {
    var changed = false
    for spec in PERFORMANCE_DEFAULTS {
      if ensure_default(host, spec)? { changed = true }
    }
    if changed {
      let _ = command(host, ["killall", "Dock"])?
      say(host, "  Animations disabled, transparency reduced (Dock restarted)")?
    } else {
      say(host, "  Performance defaults already set")?
    }
  }
  Ok()
}

## Converges power management settings.
export proc apply_pmset(host: Host, state: State) -> Result[Unit, Error] {
  section(host, "Power Management (pmset — battery)")?
  if previews(state.mode) {
    say_all(host, [
      "  would disable Power Nap on battery",
      "  would disable TCP keepalive during sleep",
      "  would disable proximity wake (iPhone/Watch)",
      "  would disable Wake on LAN",
      "  would disable TTY keepawake",
      "  would set standby delay to 600s (default: up to 86400s)",
      "  would set hibernatemode 0 on battery (no sleepimage writes)",
      "  would set hibernatemode 3 on AC (safe sleep preserved)",
      "  would delete existing sleepimage to reclaim disk space",
      "  would set display sleep to 2 min on battery",
      "  would set system sleep to 10 min on battery",
      "  would enable auto power-off after 30 min standby",
    ])?
  } else if state.mode == Revert {
    for row in PMSET_REVERT {
      let _ = elevated(host, ["pmset", power_flag(row.scope), row.key, row.value])?
    }
    say(host, "  pmset battery defaults restored")?
  } else {
    for row in PMSET_APPLY {
      let _ = elevated(host, ["pmset", power_flag(row.scope), row.key, row.value])?
    }
    let _ = elevated(host, ["rm", "-f", "/private/var/vm/sleepimage"])?
    say_all(host, [
      "  Power Nap, TCP keepalive, proximity wake, WoL, TTY keepawake disabled",
      "  Standby: 600s / auto power-off: 1800s",
      "  hibernatemode 0 (battery) / 3 (AC), sleepimage removed",
      "  Display sleep: 2 min, system sleep: 10 min",
    ])?
  }
  Ok()
}

## Lists network services reported by networksetup.
export proc list_network_services(host: Host) -> Result[List[Str], Error] {
  let done = command(host, ["networksetup", "-listallnetworkservices"])?
  var services: List[Str] = []
  for line in done.stdout.lines()[1..] {
    let name = strip_networkservice(line).trim()
    if name != "" { services = services.push(name) }
  }
  Ok(services)
}

## Converges IPv6 on every non-VPN network service.
export proc apply_ipv6(host: Host, state: State) -> Result[Unit, Error] {
  section(host, "IPv6 (all interfaces except VPN/Tailscale)")?
  let services = list_network_services(host)?
  if previews(state.mode) {
    say(host, "  would disable IPv6 on all non-VPN interfaces:")?
    for svc in services {
      if is_vpn_service(svc) { say(host, f"    skip: {svc}")? } else { say(host, f"    off:  {svc}")? }
    }
  } else if state.mode == Revert {
    for svc in services {
      if is_vpn_service(svc) {
        say(host, f"  skip {svc}")?
      } else {
        let _ = elevated(host, ["networksetup", "-setv6automatic", svc])?
        say(host, f"  {svc}")?
      }
    }
    say(host, "  IPv6 restored to automatic on all interfaces")?
  } else {
    for svc in services {
      if is_vpn_service(svc) {
        say(host, f"  skip {svc}")?
      } else {
        let _ = elevated(host, ["networksetup", "-setv6off", svc])?
        say(host, f"  {svc}")?
      }
    }
    say(host, "  IPv6 disabled on all non-VPN interfaces")?
  }
  Ok()
}

## Converges mDNS advertisements and captive portal probing.
export proc apply_mdns_captive(host: Host, state: State) -> Result[Unit, Error] {
  section(host, "mDNS Multicast Advertisements")?
  if previews(state.mode) {
    say(host, "  would stop Mac advertising its own services via mDNS")?
  } else if state.mode == Revert {
    defaults_delete(host, "/Library/Preferences/com.apple.mDNSResponder.plist", "NoMulticastAdvertisements", Root)?
    let _ = elevated(host, ["killall", "mDNSResponder"])?
    say(host, "  mDNS multicast advertisements restored")?
  } else if ensure_default(host, MDNS_DEFAULT)? {
    let _ = elevated(host, ["killall", "mDNSResponder"])?
    say(host, "  mDNS multicast advertisements disabled (mDNSResponder restarted)")?
  } else {
    say(host, "  mDNS multicast advertisements already disabled")?
  }
  section(host, "Captive Network Detection")?
  if previews(state.mode) {
    say(host, "  would disable captive portal HTTP probing")?
  } else if state.mode == Revert {
    defaults_delete(host, "/Library/Preferences/SystemConfiguration/com.apple.captive.control", "Active", Root)?
    say(host, "  Captive network detection restored")?
  } else if ensure_default(host, CAPTIVE_DEFAULT)? {
    say(host, "  Captive network detection disabled")?
  } else {
    say(host, "  Captive network detection already disabled")?
  }
  Ok()
}

## Converges unified logging.
export proc apply_logging(host: Host, plan: Plan, state: State) -> Result[Unit, Error] {
  section(host, "Unified Logging")?
  match state.mode {
    DryRun => say(host, "  would disable unified log system (no Console.app data, no log show)")?
    Audit => say(host, "  would disable unified log system (no Console.app data, no log show)")?
    Revert => {
      let _ = elevated(host, plan.log + ["config", "--mode", "level:default"])?
      say(host, "  Unified logging restored to default")?
    }
    Apply => {
      let _ = elevated(host, plan.log + ["config", "--mode", "level:off"])?
      say(host, "  Unified logging disabled")?
    }
  }
  Ok()
}

proc audit_report(host: Host, state: State) -> Result[Unit, Error] {
  let found = audit_findings(state.real_labels, state.audit_targets, state.audit_preserve)
  say(host, "")?
  say(host, "=== Audit: stale disable targets (in script, NOT on this OS) ===")?
  for label in found.stale_targets { say(host, f"  STALE  {label}")? }
  say(host, "")?
  say(host, "=== Audit: stale preserve checks (in script, NOT on this OS) ===")?
  for label in found.stale_preserve { say(host, f"  STALE  {label}")? }
  say(host, "")?
  say(host, "=== Audit: candidate new services (on OS, not in script) ===")?
  for label in found.candidates { say(host, f"  NEW?   {label}")? }
  say(host, "")?
  say(host, "Review NEW? lines before disabling: check the plist's ProgramArguments")?
  say(host, "— names lie (e.g. avconferenced.plist hosts videoconference.camera).")
}

## Prints the closing summary of a run.
export proc print_summary(host: Host, state: State, prog: Str) -> Result[Unit, Error] {
  say(host, "")?
  say(host, "============================================")?
  match state.mode {
    Audit => {
      audit_report(host, state)?
      say(host, "Audit complete. No changes made.")?
      say(host, f"Next: ./{prog} --dry-run, then apply.")?
    }
    DryRun => {
      say(host, "Dry run complete. No changes made.")?
      say(host, f"Any STALE lines above would be skipped on {state.os_name} {state.macos_version}.")?
      say(host, "Run without --dry-run to apply.")?
    }
    Revert => say(host, f"Re-enabled {state.n_applied} service(s). Reboot required.")?
    Apply => {
      say(host, f"Changed: {state.n_applied} disabled, {state.n_unchanged} already disabled, {state.n_skipped} skipped (stale).")?
      if state.verify_fail > 0 {
        say(host, f"WARNING: {state.verify_fail} preserved service(s) not loaded.")?
        say(host, "Review FAIL lines above. May need reboot or")?
        say(host, "manual investigation.")?
      }
      if state.n_kill_denied > 0 {
        say(host, f"WARNING: macOS refused to stop {state.n_kill_denied} disabled service process(es); they remain running until they exit or reboot.")?
      }
      if state.verify_fail == 0 { say(host, "All preserved services verified OK.")? }
      say(host, "")?
      if (state.os_major.parse_int() ?? 0) >= 27 {
        say(host, "27 reminders: check Settings > General > Login Items & Extensions >")?
        say(host, "Background App Activity (new per-app kill switch), and re-run --audit")?
        say(host, "after every OS update — disabled.plist may reset.")?
      } else {
        say(host, "After upgrading macOS: re-run --audit, then --dry-run, then apply.")?
        say(host, "(Major upgrades may reset disabled.plist and rename labels.)")?
      }
      say(host, "")?
      say(host, "Reboot to finalize.")?
      say(host, "")?
      say(host, "Inspect disabled services:")?
      say(host, f"  launchctl print-disabled gui/{state.uid}")?
      say(host, "  sudo launchctl print-disabled system")?
      say(host, "")?
      say(host, "Note: Cmd+Space (Spotlight) is now dead.")?
      say(host, "Set up Raycast/Alfred if you haven't already.")?
    }
  }
  say(host, "============================================")
}

pure before_equals(arg: Str) -> Str {
  let at = arg.find("=")
  if let found = at { arg[0..found] } else { arg }
}

pure after_equals(arg: Str) -> Str? {
  let at = arg.find("=")
  if let found = at { arg[found + 1..] } else { null }
}

pure long_matches(name: Str) -> List[Str] {
  [option for option in LONG_OPTIONS if option.starts_with(name)]
}

## Parses the command line the way argparse did for macos lean.
export pure parse_args(argv: List[Str]) -> Parsed {
  for arg in argv {
    break when arg == "--"
    if arg.starts_with("--") {
      let name = before_equals(arg)
      let found = long_matches(name)
      if name not in LONG_OPTIONS and found.len() > 1 {
        return Refused(f"ambiguous option: {arg} could match {found.join(", ")}")
      }
    }
  }
  var chosen = ""
  var extras: List[Str] = []
  var literal = false
  for arg in argv {
    if literal {
      extras = extras.push(arg)
      continue
    }
    if arg == "--" {
      literal = true
      extras = extras.push(arg)
      continue
    }
    var option = ""
    var explicit: Str? = null
    if arg.starts_with("--") {
      let name = before_equals(arg)
      let found = long_matches(name)
      if name in LONG_OPTIONS { option = name } else if found.len() == 1 { option = found[0] }
      explicit = after_equals(arg)
    } else if arg.starts_with("-h") {
      option = "--help"
      let rest = arg[2..]
      if rest.starts_with("=") { explicit = rest[1..] }
    }
    if option == "" {
      extras = extras.push(arg)
      continue
    }
    if let given = explicit {
      let shown = if option == "--help" { "-h/--help" } else { option }
      return Refused(f"argument {shown}: ignored explicit argument '{given}'")
    }
    return Help when option == "--help"
    if chosen != "" and chosen != option {
      return Refused(f"argument {option}: not allowed with argument {chosen}")
    }
    chosen = option
  }
  if !extras.is_empty() { return Refused("unrecognized arguments: " + extras.join(" ")) }
  if chosen == "--audit" { return Chosen(Audit) }
  if chosen == "--revert" { return Chosen(Revert) }
  if chosen == "--dry-run" { return Chosen(DryRun) }
  Chosen(Apply)
}

## Reads one sw_vers value, or "unknown".
export proc sw_vers(host: Host, key: Str) -> Result[Str, Error] {
  let done = probe(host, ["sw_vers", f"-{key}"])?
  Ok(if done.returncode == 0 { done.stdout.trim() } else { "unknown" })
}

proc report_failure(host: Host, failure: Error) -> Result[Unit, Error] {
  say_error(host, f"Error: {describe(failure)}")?
  match failure {
    LeanError.CommandFailed {argv: _, returncode: _, stderr: text} => {
      if text.trim() != "" { say_error(host, text.trim())? }
    }
    else => {}
  }
  Ok()
}

proc journey(host: Host, plan: Plan, first: State) -> Result[Int, Error] {
  var state = load_disabled_state(host, first)?
  for part in plan.sections {
    section(host, part.title)?
    for label in part.labels {
      state = match part.domain {
        Gui => disable_user(host, state, label)?
        Daemon => disable_system(host, state, label)?
      }
    }
  }
  state = flush_system(host, state)?
  apply_spotlight_tmutil(host, state)?
  apply_user_defaults(host, state)?
  apply_performance_defaults(host, state)?
  apply_pmset(host, state)?
  apply_ipv6(host, state)?
  apply_mdns_captive(host, state)?
  apply_logging(host, plan, state)?
  for part in plan.preserve {
    section(host, part.title)?
    for check in part.checks {
      state = ensure_service(host, state, check)?
    }
  }
  print_summary(host, state, "macos lean")?
  Ok(if state.verify_fail > 0 { 1 } else { 0 })
}

proc guarded(host: Host, plan: Plan, state: State) -> Result[Int, Error] {
  match journey(host, plan, state) {
    Ok(code) => Ok(code)
    Err(failure) => {
      report_failure(host, failure)?
      Ok(1)
    }
  }
}

proc banner(host: Host, mode: Mode, os_name: Str, version: Str) -> Result[Unit, Error] {
  match mode {
    Audit => say(host, f"macOS Lean — AUDIT ({os_name} {version}, no changes, no sudo)")
    Revert => say(host, f"macOS Lean — REVERT mode ({os_name} {version})")
    DryRun => say(host, f"macOS Lean — DRY RUN ({os_name} {version}, no changes)")
    Apply => say(host, f"macOS Lean — {os_name} {version}")
  }
}

proc run_mode(host: Host, plan: Plan, mode: Mode) -> Result[Int, Error] {
  let uid = unix.id()?.uid
  let version = sw_vers(host, "productVersion")?
  let major = if version != "unknown" { version.split(".")[0] } else { "unknown" }
  let os_name = os_name_for_major(major)
  banner(host, mode, os_name, version)?
  say(host, f"User UID: {uid}")?
  say(host, "")?
  var state = new_state(mode, uid, version, os_name, major)
  let build = sw_vers(host, "buildVersion")?
  let labels = match build_label_index(host, build, plan.launchd_dirs, plan.cache_dir) {
    Ok(found) => found
    Err(failure) => {
      report_failure(host, failure)?
      return Ok(1)
    }
  }
  state = {...state, real_labels: labels}
  if !is_mutating(mode) { return guarded(host, plan, state) }
  let started = match find_root() {
    Ok(root) => start_worker(root)
    Err(failure) => Err(failure)
  }
  match started {
    Err(failure) => {
      report_failure(host, failure)?
      Ok(1)
    }
    Ok(worker) => {
      let code = guarded({...host, worker: worker}, plan, state)?
      match stop_worker(worker) {
        Ok(_) => Ok(code)
        Err(failure) => {
          say_error(host, f"Error stopping sudo worker: {describe(failure)}")?
          Ok(if code == 0 { 1 } else { code })
        }
      }
    }
  }
}

## Runs macos lean against an explicit host and plan; returns the exit status.
export proc main_with(host: Host, plan: Plan, argv: List[Str]) -> Result[Int, Error] {
  match parse_args(argv) {
    Help => {
      say(host, USAGE)?
      say(host, "")?
      say(host, HELP_BODY)?
      Ok(0)
    }
    Refused(message) => {
      say_error(host, USAGE)?
      say_error(host, f"macos lean: error: {message}")?
      Ok(2)
    }
    Chosen(mode) => run_mode(host, plan, mode)
  }
}

## The macos lean entry: returns the exit status of a run on this Mac.
export proc main(...argv: List[Str]) -> Result[Int, Error] {
  main_with(terminal_host(), default_plan()?, argv)
}

## Locates the usr checkout from USR_ROOT or from the running script.
export proc find_root() -> Result[Path, Error] {
  let configured = env.get_or("USR_ROOT", "")?
  if configured != "" { return Ok(Path(configured)) }
  let entry = process.script_path()?.resolve()?
  let root = entry.parent().parent().parent()
  if fp"{root}/bootstrap/xsh-run".exists()? { return Ok(root) }
  Err(LeanError.HostFailure("cannot locate the usr checkout; set USR_ROOT"))
}

proc runtime_triple() -> Result[Str, Error] {
  let host = run.text uname -sm
  let machine = host.trim()
  match machine {
    "Darwin arm64" => Ok("aarch64-apple-darwin")
    "Linux x86_64" => Ok("x86_64-unknown-linux-musl")
    "Linux aarch64" => Ok("aarch64-unknown-linux-musl")
    "Linux arm64" => Ok("aarch64-unknown-linux-musl")
    else => Err(LeanError.HostFailure(f"unsupported XSH host: {host.trim()}"))
  }
}

## The sudo command line that starts the privileged worker.
export proc worker_launch(root: Path) -> Result[List[Str], Error] {
  let triple = runtime_triple()?
  var settings = [f"HOME={env.get_or("HOME", "")?}", f"PATH={env.get_or("PATH", "")?}", f"user={unix.id()?.uid}"]
  let cache = env.get_or("SYNC_XSH_CACHE", "")?
  if cache != "" { settings = settings.push(f"SYNC_XSH_CACHE={cache}") }
  Ok(["sudo", "env"] + settings + ["sh", fp"{root}/bootstrap/xsh-run".display(), triple, fp"{root}/bootstrap/xsh-runtime.lock".display(), fp"{root}/host/macos/lean-worker.xsh".display()])
}

## Starts the sudo-authenticated worker; the caller must stop it.
export proc start_worker(root: Path) -> Result[Worker, Error] {
  let launch = worker_launch(root)?
  let configured = env.get_or("TMPDIR", "")?
  let base = if configured == "" { "/tmp" } else { configured }
  let pattern = f"{base}/macos-lean.XXXXXX"
  let made = run.text mktemp -d $pattern
  let directory = Path(made.trim())
  let requests = fp"{directory}/requests"
  let responses = fp"{directory}/responses"
  let ready = fp"{directory}/ready"
  let status = fp"{directory}/status"
  fs.mkfifo(requests, 0o600)?
  fs.mkfifo(responses, 0o600)?
  let plan = process.command_argv("sh", ["sh", "-c", WORKER_SHELL, "lean-worker", requests.display(), responses.display(), ready.display(), status.display()] + launch, same_group: true, stderr: p"/dev/stderr", stderr_append: true)
  let _ = process.spawn(plan)?
  let to_worker = unix.open_fd(requests, write: true)?
  let from_worker = unix.open_fd(responses, write: true)?
  Ok(Worker(requests: to_worker, responses: from_worker, directory: directory, ready: ready, status: status))
}

## Closes the worker's input, waits for it to exit, and reports a nonzero exit status.
export proc stop_worker(worker: Worker) -> Result[Unit, Error] {
  defer { let _ = worker.directory.remove() }
  var waited = 0
  while !(worker.ready.exists()? or worker.status.exists()?) and waited < 500 {
    time.sleep(20ms)?
    waited += 1
  }
  unix.close_fd(worker.requests)?
  while !worker.status.exists()? { time.sleep(20ms)? }
  let code = worker.status.read_text()?.trim().parse_int() ?? 1
  unix.close_fd(worker.responses)?
  if code != 0 { return Err(LeanError.WorkerFailure(f"sudo worker exited with status {code}")) }
  Ok()
}

proc reply_text(argv: List[Str]) -> Result[Str, Error] {
  match run_local(argv) {
    Ok(done) => json.encode({returncode: done.returncode, stdout: done.stdout, stderr: done.stderr})
    Err(failure) => json.encode({error_type: if failure is LeanError.MissingExecutable { "FileNotFoundError" } else { "OSError" }, error: describe(failure)})
  }
}

## The privileged worker loop: one JSON argv per input line, one JSON result per line.
export proc worker_main() -> Result[Int, Error] {
  loop {
    let line = io.stdin_line()?
    break when line == ""
    let argv = json.decode(line)?.require(List[Str])?
    io.write_stdout(reply_text(argv)? + "\n")?
    io.flush_stdout()?
  }
  Ok(0)
}
