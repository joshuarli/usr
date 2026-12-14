---
name: p
description: "Use for /p <rough prompt> to recover intent, learn precise domain terminology, and rewrite the request to expert standards. Skip execution and cosmetic polishing."
disable-model-invocation: true
metadata:
  opencode/slash: "true"
  opencode/autoinvoke: "false"
---

# Refine intent

Translate the user's intuition into the request an excellent practitioner would make. Depth, not breadth; precision, not jargon. Return the prompt, not the underlying work.

Use the text after /p or, if empty, the latest substantive user request and its corrections. Honor an explicitly narrower request: for a comprehension check, restate goal, done, scope, assumptions and open questions, then stop; for depth-only or portability-only refinement, keep the other stages minimal. If no task is identifiable, ask for one and stop. Read-only investigation is allowed; do not edit files, run the proposed experiments, start implementation, or change state. Preserve the request mode, scope, exclusions, constraints and granted authority.

## Recover the problem

Read the user's actual words and the relevant original files, code, observations and specifications rather than relying on summaries. Identify the outcome, underlying pain, and what would count as done. Separate the problem from a suggested implementation; distinguish firm requirements from guesses and preferences.

If the description fits multiple materially different problems, name the leading interpretations, the observation that discriminates between them, and why one is likelier. Inspect available evidence to resolve them. Do not silently choose a consequential interpretation; put remaining ambiguity and a recommended resolution outside the prompt, or make the prompt conditional. Ask only when no useful faithful rewrite is possible.

## Learn the domain

Identify the discipline and search for its established vocabulary, methods and problem formulations. Start locally; use primary sources such as original papers, standards, official documentation, and real implementations when domain knowledge is missing or uncertain. Look in neighboring fields for the same structure of problem when that can change the solution; explain what transfers and what does not.

Teach only terms that materially improve the request. For each, briefly explain its plain meaning, the user's idea it names, and what it enables the agent to ask or do. Cite a verified source for nontrivial terminology or external claims; open links to check the usage. If sources are unavailable, say so and leave uncertain terminology provisional. No fixed term quota, prestige jargon, or forced analogies.

## Raise the professional bar

Identify the strongest relevant practitioner moves the user did not articulate: primary evidence to start from, a concrete method or tool, and an independent observation or oracle that can disprove the result. Match rigor to the task. Include missing failure modes, invariants, baselines or comparison controls only when they affect the requested outcome.

Have the rewritten prompt ask for a bounded experiment when evidence can settle a choice, within the original authority; otherwise ask for a recommendation based on evidence. Leave genuine owner preferences and irreversible or unauthorized decisions to the owner. Preserve exploratory questions as questions; do not convert them into implementation orders. Do not invent thresholds, access, file paths, citations, or extra deliverables.

## Rewrite and check

Produce one compact, copy-ready prompt in the user's voice. Carry the context needed by a fresh agent; name known repositories, relevant paths, facts, constraints, and unknowns instead of referring to the prior chat. Include the relevant method, success/failure criteria and stopping condition where useful. Omit secrets and unnecessary private details. Do not force a template onto a simple request.

Compare the rewrite to the original: every requirement survives, no new authority or material scope is implied, every added technical term has a purpose, and unconfirmed assumptions are visible. If the request was already precise, keep it short and say what little changed.

**The test:** a fresh domain expert can recover the same intent and act within the same authority, with fewer ambiguities and better evidence for completion; the user learns the terms needed to steer the next turn.

**Report:** a brief restatement; high-value terms, sources and methodological improvements (only as needed); material assumptions or owner decisions; then one fenced, self-contained refined prompt. Stop without executing it.
