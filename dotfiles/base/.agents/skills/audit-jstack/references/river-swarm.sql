-- Aggregates for one River Pilot store; prints no message text. Bind @since and @until as UTC ISO timestamps.
-- `peer_inbox` and `threads` both have a `body` column, so every json_extract here is qualified.
.mode box
.timeout 5000

create temp table t as
select id,
  json_extract(body, '$.parent') parent,
  case
    when json_extract(body, '$.delegate') is not null then 'chief'
    when json_extract(body, '$.persistent') is not null then 'captain'
    when json_extract(body, '$.role') is not null then 'reviewer'
    when json_extract(body, '$.parent') is not null then 'worker'
    else 'other-top'
  end role
from threads;
create unique index temp.t_id on t(id);

.print All threads by role, host and lineage; forks and a second host need the lineage rules in sessions.md
select t.role, count(distinct json_extract(h.body, '$.host')) hosts, count(*) threads,
  sum(json_extract(h.body, '$.forkedFrom') is not null) forks
from t join threads h on h.id = t.id
group by 1 order by 3 desc;

.print Peer events by relation of sender to recipient
select json_extract(i.body, '$.kind') kind,
  case
    when f.id is null then 'unknown sender'
    when r.parent = f.id then 'parent to child'
    when f.parent = r.id then 'child to parent'
    when f.parent = r.parent then 'sibling'
    when f.parent is null and r.parent is null then 'top to top'
    else 'across trees'
  end relation,
  r.role recipient, count(*) events
from peer_inbox i
join t r on r.id = i.recipient
left join t f on f.id = json_extract(i.body, '$.from')
where json_extract(i.body, '$.at') >= @since and json_extract(i.body, '$.at') < @until
group by 1, 2, 3 order by 4 desc;

create temp table req as
select r.thread_id, t.role, t.parent,
  json_extract(r.body, '$.caller.kind') caller,
  json_extract(r.body, '$.caller.thread') caller_thread,
  json_extract(r.body, '$.typed') typed,
  json_extract(r.body, '$.outcome') outcome,
  json_extract(x.body, '$.scheduled') is not null scheduled,
  json_extract(x.body, '$.text') text
from requests r
join t on t.id = r.thread_id
join items x on x.thread_id = r.thread_id and x.id = json_extract(r.body, '$.inputId')
where json_extract(x.body, '$.at') >= @since and json_extract(x.body, '$.at') < @until;

.print Requests a parent sent each child, and how many of those children it also messaged
with told as (
  select distinct i.recipient id
  from peer_inbox i join t on t.id = i.recipient
  where json_extract(i.body, '$.kind') = 'message' and json_extract(i.body, '$.from') = t.parent
)
select min(requests, 5) requests_5_is_more, count(*) children, sum(thread_id in (select id from told)) also_messaged
from (select thread_id, count(*) requests from req where caller_thread = parent group by 1)
group by 1 order by 1;

.print What started turns that no person typed
select role,
  case
    when text like 'You went idle%' then 'open-task nudge'
    when text like 'Reminder:%' then 'own reminder'
    when text like 'Tick:%' then 'tick'
    when text like 'River Pilot restarted%' then 'restart notice'
    else 'other'
  end wake, count(*) turns
from req where caller = 'user' and typed is null
group by 1, 2 order by 3 desc;

.print Messages the owner typed
select role,
  case
    when text like '%Answers to your questions%' then 'answer to a question'
    when length(text) > 600 then 'long (brief or relayed review)'
    else 'short'
  end message, count(*) messages, cast(avg(length(text)) as int) avg_chars
from req where typed = 1
group by 1, 2 order by 3 desc;

.print Model calls, one in 53 sampled by sequence number (multiply by 53)
select t.role, count(*) sampled, count(distinct t.id) threads,
  cast(avg(json_extract(e.body, '$.usage.input_tokens')) as int) avg_input,
  cast(avg(json_extract(e.body, '$.usage.cached_input_tokens')) as int) avg_cached,
  cast(avg(json_extract(e.body, '$.usage.output_tokens')) as int) avg_output
from events e indexed by events_kind_thread
join t on t.id = e.thread_id
where json_extract(e.body, '$.kind') = 'call' and e.seq % 53 = 0
  and e.origin is null and e.at >= @since and e.at < @until
group by 1 order by 2 desc;
