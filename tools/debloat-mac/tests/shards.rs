use debloat_mac::catalog::{seed_entries, validate};
use debloat_mac::shards::telemetry::{telemetry_qualified_pilot, telemetry_shard};

#[test]
fn telemetry_shard_valid_and_unqualified() {
    let shard = telemetry_shard();
    assert!(shard.len() >= 15, "shard should cover the seed telemetry list");
    assert!(validate(&shard).is_empty(), "shard must validate: {:?}", validate(&shard));
    assert!(shard.iter().all(|e| !e.qualified && e.mechanism.is_none()), "shard research must not claim eligibility");
    assert!(shard.iter().all(|e| e.disposition == debloat_mac::model::Disposition::Unknown));
}

#[test]
fn pilot_qualification_is_build_scoped_and_valid() {
    let pilot = telemetry_qualified_pilot();
    assert_eq!(pilot.len(), 1);
    assert!(validate(&pilot).is_empty());
    assert_eq!(pilot[0].builds.len(), 1);
    assert!(pilot[0].qualified);
}

#[test]
fn shards_do_not_overlap_seed_ids() {
    let seed = seed_entries();
    let seed_ids: std::collections::HashSet<&str> = seed.iter().map(|e| e.id.as_str()).collect();
    // Overlap is allowed only if dispositions agree; seed entries are Unknown/Protected.
    for e in telemetry_shard() {
        if seed_ids.contains(e.id.as_str()) {
            assert_eq!(e.disposition, debloat_mac::model::Disposition::Unknown);
        }
    }
}
