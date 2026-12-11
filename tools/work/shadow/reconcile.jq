$mapping[0] as $case |
($list[0].tickets | map({key:.id,value:.}) | from_entries) as $legacy |
($ready[0].tickets | map(.id)) as $legacy_ready |
($snapshot[0].tickets | map({key:.ref.id,value:.}) | from_entries) as $typed |
if ($typed | length) != ($case.tickets | length) then error("unexpected candidate rows")
else
  {
    replay:"passed",
    migration_gate:"fail-review-required",
    legacy:{
      next:$list[0].next,
      open:($legacy | length),
      ready:($legacy_ready | length),
      tickets:[$case.tickets[].id as $id |
        if $legacy[$id] == null then error("missing open ticket " + $id) else
          {id:$id,state:"open",ready:($legacy_ready | index($id) != null),depends_on:[]}
        end
      ],
      absent_from_todo:($absent | split("\n") | map(select(length > 0)))
    },
    candidate:{
      tickets:[$case.tickets[] as $rule | $typed[$rule.id] as $row |
        if $row == null or $row.title != $legacy[$rule.id].title or $row.priority != $legacy[$rule.id].priority or
           $row.campaign != $case.campaign.id then error("missing or changed candidate " + $rule.id)
        else $row | {id:.ref.id,state,scope,gate_ids,proposed_depends_on:.depends_on,readiness,
                    proposal_source:($rule.proposed_dependency | {source_relation,source_declares_hard_prerequisite})}
        end
      ],
      fleet:($projection[0] | {status,errors,blocked:(.blocked | length),ready:(.ready | length),packets:(.packets | length)})
    },
    controls:{
      counter_gap:"legacy-inferred-closed-typed-dependency-missing",
      stale_manifest:"incomplete-no-packets"
    }
  }
end |
if $name == "proposed" then .
elif $name == "corrected" then
  .migration_gate = "hold-cutover" |
  .review = ($case.review + {stuff_commit:$review_commit}) |
  .cutover_requires = ["durable-ownership", "explicit-acceptance-evidence", "approved-revision-and-single-writer-handoff"] |
  .candidate.tickets |= map(
    .depends_on = .proposed_depends_on | del(.proposed_depends_on, .proposal_source)
  ) |
  .candidate.matches_legacy_readiness = (
    .candidate.tickets as $candidate |
    all(.legacy.tickets[]; . as $legacy_ticket |
      any($candidate[]; .id == $legacy_ticket.id and
          (.readiness.status == "ready") == $legacy_ticket.ready and .readiness.reasons == []))
  )
else error("unknown replay arm")
end
