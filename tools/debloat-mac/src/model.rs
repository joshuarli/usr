/// OS build identity. All atlas records are scoped to one build.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct BuildId(pub String);

impl BuildId {
    pub fn new(product_version: impl Into<String>, build: impl Into<String>) -> Self {
        BuildId(format!("{}-{}", product_version.into(), build.into()))
    }
}

/// How a record's facts were established. `Unknown` is never invented evidence.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum EvidenceKind {
    Observed,   // read from the live host / fixture tree
    Documented, // stated by Apple or upstream metadata
    Inferred,   // derived from naming / linkage heuristics
    Unknown,    // no evidence yet
}

impl EvidenceKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            EvidenceKind::Observed => "observed",
            EvidenceKind::Documented => "documented",
            EvidenceKind::Inferred => "inferred",
            EvidenceKind::Unknown => "unknown",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "observed" => Some(EvidenceKind::Observed),
            "documented" => Some(EvidenceKind::Documented),
            "inferred" => Some(EvidenceKind::Inferred),
            "unknown" => Some(EvidenceKind::Unknown),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Evidence {
    pub kind: EvidenceKind,
    pub source: String, // e.g. "launchd-plist", "fixture:...", "lean.xsh seed"
    pub detail: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Kind {
    LaunchdAgent,
    LaunchdDaemon,
    XpcService,
    Executable,
    Framework,
    Bundle,
    Extension,
    Asset,
    PreferenceDomain,
    Unknown,
}

impl Kind {
    pub fn as_str(&self) -> &'static str {
        match self {
            Kind::LaunchdAgent => "launchd-agent",
            Kind::LaunchdDaemon => "launchd-daemon",
            Kind::XpcService => "xpc-service",
            Kind::Executable => "executable",
            Kind::Framework => "framework",
            Kind::Bundle => "bundle",
            Kind::Extension => "extension",
            Kind::Asset => "asset",
            Kind::PreferenceDomain => "preference-domain",
            Kind::Unknown => "unknown",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "launchd-agent" => Some(Kind::LaunchdAgent),
            "launchd-daemon" => Some(Kind::LaunchdDaemon),
            "xpc-service" => Some(Kind::XpcService),
            "executable" => Some(Kind::Executable),
            "framework" => Some(Kind::Framework),
            "bundle" => Some(Kind::Bundle),
            "extension" => Some(Kind::Extension),
            "asset" => Some(Kind::Asset),
            "preference-domain" => Some(Kind::PreferenceDomain),
            "unknown" => Some(Kind::Unknown),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Disposition {
    Retain,       // mandatory / user-selected capability
    Shared,       // dependency of retained components
    Suppressible, // may be suppressed under a qualified profile
    Protected,    // security / auth / update / recovery — never suppress
    Experimental, // suppressible only via opt-in experimental mechanisms
    Unknown,      // unclassified; fail closed
}

impl Disposition {
    pub fn as_str(&self) -> &'static str {
        match self {
            Disposition::Retain => "retain",
            Disposition::Shared => "shared",
            Disposition::Suppressible => "suppressible",
            Disposition::Protected => "protected",
            Disposition::Experimental => "experimental",
            Disposition::Unknown => "unknown",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "retain" => Some(Disposition::Retain),
            "shared" => Some(Disposition::Shared),
            "suppressible" => Some(Disposition::Suppressible),
            "protected" => Some(Disposition::Protected),
            "experimental" => Some(Disposition::Experimental),
            "unknown" => Some(Disposition::Unknown),
            _ => None,
        }
    }
    /// Only these may ever appear in a suppression plan.
    pub fn suppressible(&self) -> bool {
        matches!(self, Disposition::Suppressible | Disposition::Experimental)
    }
}

/// Typed edge semantics. `kind` serializes to the same string as before
/// (JSON compatibility), but producers use this enum so dependency,
/// registration, activation, ownership and alias edges cannot be
/// conflated by free-text strings.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum EdgeKind {
    Program,          // launchd Program path
    ProgramArguments, // launchd ProgramArguments
    MachService,      // MachServices registration name
    Socket,           // declared socket
    Executable,       // bundle's CFBundleExecutable
    DependsOn,        // hard dependency (retention-blocking)
    Activates,        // can activate / spawn
    Registers,        // registers the target (e.g. mach-service owner)
    SymlinkTo,        // alias path pointing at this record
    Owns,             // bundle ownership
    Alias,            // alternate name for same identity
}

impl EdgeKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            EdgeKind::Program => "program",
            EdgeKind::ProgramArguments => "program-arguments",
            EdgeKind::MachService => "mach-service",
            EdgeKind::Socket => "socket",
            EdgeKind::Executable => "executable",
            EdgeKind::DependsOn => "depends-on",
            EdgeKind::Activates => "activates",
            EdgeKind::Registers => "registered-by",
            EdgeKind::SymlinkTo => "symlink-to",
            EdgeKind::Owns => "owns",
            EdgeKind::Alias => "alias",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "program" => Some(EdgeKind::Program),
            "program-arguments" => Some(EdgeKind::ProgramArguments),
            "mach-service" => Some(EdgeKind::MachService),
            "socket" => Some(EdgeKind::Socket),
            "executable" => Some(EdgeKind::Executable),
            "depends-on" => Some(EdgeKind::DependsOn),
            "activates" => Some(EdgeKind::Activates),
            "registered-by" => Some(EdgeKind::Registers),
            "symlink-to" => Some(EdgeKind::SymlinkTo),
            "owns" => Some(EdgeKind::Owns),
            "alias" => Some(EdgeKind::Alias),
            _ => None,
        }
    }
    /// Dependency edges: suppressing the target breaks the source.
    pub fn is_dependency(&self) -> bool {
        matches!(self, EdgeKind::DependsOn | EdgeKind::Program | EdgeKind::Executable)
    }
    /// Activation edges: source can bring the target up.
    pub fn is_activation(&self) -> bool {
        matches!(self, EdgeKind::Activates | EdgeKind::MachService)
    }
}

/// Necessity: what role the component plays, independent of whether it
/// can be suppressed. Research may establish necessity before any
/// suppression mechanism exists.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Necessity {
    Essential, // required for a retained capability
    Shared,    // dependency of retained components
    Optional,  // understood as optional; suppression still needs qualification
    Unknown,
}

impl Necessity {
    pub fn as_str(&self) -> &'static str {
        match self {
            Necessity::Essential => "essential",
            Necessity::Shared => "shared",
            Necessity::Optional => "optional",
            Necessity::Unknown => "unknown",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "essential" => Some(Necessity::Essential),
            "shared" => Some(Necessity::Shared),
            "optional" => Some(Necessity::Optional),
            "unknown" => Some(Necessity::Unknown),
            _ => None,
        }
    }
}

/// Control: whether a suppression mechanism exists for this component,
/// independent of whether it has been qualified.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Control {
    Supported,   // a supported control exists (e.g. launchctl disable)
    Experimental, // undocumented but potentially legitimate control
    Protected,   // protected against suppression (security/auth/update)
    Unavailable, // no legitimate control known
    Unknown,
}

impl Control {
    pub fn as_str(&self) -> &'static str {
        match self {
            Control::Supported => "supported",
            Control::Experimental => "experimental",
            Control::Protected => "protected",
            Control::Unavailable => "unavailable",
            Control::Unknown => "unknown",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "supported" => Some(Control::Supported),
            "experimental" => Some(Control::Experimental),
            "protected" => Some(Control::Protected),
            "unavailable" => Some(Control::Unavailable),
            "unknown" => Some(Control::Unknown),
            _ => None,
        }
    }
}

/// Qualification: how strongly suppression has been proven. This is the
/// only dimension that gates mutation; understanding and necessity do
/// not.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Qualification {
    Unverified,
    FixtureTested,
    VmQualified,
    HardwareQualified,
}

impl Qualification {
    pub fn as_str(&self) -> &'static str {
        match self {
            Qualification::Unverified => "unverified",
            Qualification::FixtureTested => "fixture-tested",
            Qualification::VmQualified => "vm-qualified",
            Qualification::HardwareQualified => "hardware-qualified",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "unverified" => Some(Qualification::Unverified),
            "fixture-tested" => Some(Qualification::FixtureTested),
            "vm-qualified" => Some(Qualification::VmQualified),
            "hardware-qualified" => Some(Qualification::HardwareQualified),
            _ => None,
        }
    }
}

/// A dependency / activation edge. `kind` is a typed `EdgeKind` serialized
/// as its stable string. Evidence kind distinguishes observed vs inferred.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Edge {
    pub kind: EdgeKind,
    pub target: String, // stable identity of the other record, or a path
    pub evidence: EvidenceKind,
}

impl Edge {
    pub fn new(kind: EdgeKind, target: impl Into<String>, evidence: EvidenceKind) -> Self {
        Edge { kind, target: target.into(), evidence }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Record {
    /// Stable identity: launchd label, bundle id, or "kind:location".
    pub id: String,
    pub kind: Kind,
    pub build: BuildId,
    pub location: String, // path or logical identifier
    pub owning_bundle: Option<String>,
    pub purpose: Option<String>,
    pub capabilities: Vec<String>,
    pub edges: Vec<Edge>,
    pub evidence: Vec<Evidence>,
    pub security: String, // "security-critical" | "normal" | "unknown"
    pub disposition: Disposition,
    /// Policy mechanism that could suppress it, e.g. "launchd-disable".
    /// `None` means no qualified mechanism exists.
    pub mechanism: Option<String>,
    pub qualified: bool, // suppression qualified on this exact build
    // Independent research dimensions (decoupled from disposition).
    // A component can be understood as optional before any suppression
    // mechanism is qualified; these never gate mutation on their own.
    pub necessity: Necessity,
    pub control: Control,
    pub qualification: Qualification,
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct CollectorError {
    pub path: String,
    pub error: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Atlas {
    pub build: BuildId,
    pub records: Vec<Record>, // always sorted by id
    pub errors: Vec<CollectorError>,
}

impl Atlas {
    pub fn by_id(&self, id: &str) -> Option<&Record> {
        self.records.iter().find(|r| r.id == id)
    }
    pub fn unknown_count(&self) -> usize {
        self.records.iter().filter(|r| r.disposition == Disposition::Unknown).count()
    }
    pub fn protected_count(&self) -> usize {
        self.records.iter().filter(|r| r.disposition == Disposition::Protected).count()
    }
    pub fn sorted_mut(&mut self) {
        self.records.sort_by(|a, b| a.id.cmp(&b.id));
        self.errors.sort();
    }
}

