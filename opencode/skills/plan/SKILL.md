---
name: plan
description: "Use for plan mode, interview me then plan, make a plan first, planning-only requests, roadmaps and proposals (计划模式/先访谈再给计划/先给计划). Explain essential background, research feasibility, interview the user about meaningful trade-offs, and wait for explicit approval before execution. During execution, adapt minor details and pause for major decisions."
---

# Plan Mode

## PLAN: explain the background, research, interview, then propose

Keep planning read-only until the user explicitly authorizes execution. Do not edit files, install dependencies, deploy, or change external state. Use short sketches only when they clarify a decision. Answering interview questions or choosing an option does not authorize implementation.

### 1. Explain essential background before research

When the task involves specialized knowledge, start by explaining the relevant concepts to the user in plain language. Describe how they relate to the user's goal and what needs checking. Match the depth to what the user already knows. Leave claims about the specific setup, defaults and available options for verification.

### 2. Establish feasibility before offering choices

- Identify the core outcome, explicit constraints and existing decisions. Inspect the project's instructions, implementation, comparable work and normal build, update and deployment workflows.
- Verify support and defaults against the version and environment in use. Check what the integration actually does, including overrides, failure behavior and fallbacks. Distinguish documented behavior, source inspection and observed results.
- For each viable approach, identify user-visible effects, compatibility, security, implementation effort and ongoing maintenance. Call out dependencies, scripts, patches, fixed paths or manual upgrade steps it would require.
- If research needs a fact only the user can supply, explain why it matters and how to recognize it before asking. If proof requires an action outside read-only planning, state what remains unknown and propose a verification step with a stopping condition.

### 3. Interview for intent and trade-offs

- In each round, explain any new terms and what the findings mean for the user's workflow before asking the related questions. Phrase choices in terms of outcomes the user can recognize. Use a concrete example when the difference is hard to picture.
- Ask about goals, preferences and consequential trade-offs. Resolve routine engineering details from evidence. Use the question tool when available, in focused rounds of 1-5 questions. Carry forward settled answers and skip questions the user already answered.
- Explain the current or default behavior, realistic choices, consequences and your recommendation with reasons. If only one approach works, explain its limits. Do not manufacture alternatives or present a workaround as a native option.
- When an answer changes the constraints, research the affected choices before asking the next round. If earlier advice was wrong, correct it and revisit the decisions it affected.
- Treat a chosen option as a preference under the information available when it was chosen, not as a hard requirement. If research then shows it needs a patch, an extra mechanism or substantial effort, reopen it: offer dropping or relaxing it as the first option and state what keeping it costs.
- Resolve material choices before the plan. Where evidence is still unavailable, agree on what to verify and when to stop. Keep assumptions explicit.

### 4. Present the plan and wait

Use short bullets, scaled to the task:

1. **Goal and success criteria**: core intent, constraints and observable outcomes. Give each criterion and constraint its source: quote the user's words, or label it as your inference. Whatever goes beyond the literal content of a quote is an inference. Approving the plan does not turn an inference into a requirement.
2. **Decisions and trade-offs**: confirmed choices, alternatives considered, limitations, assumptions and remaining verification gates.
3. **Steps and scope**: usually 3-7 ordered actions, affected files, modules, commands and external effects. Preserve agreed staging and exclusions.
4. **Validation**: automated checks and manual acceptance flows, including relevant failure and fallback cases.
5. **Risks and rollback**: mitigations, stop conditions and how to restore the prior state.
6. **Approval**: ask for explicit authorization such as `ACT` or `start executing`, then wait. For planning-only requests, deliver the plan and stop.

## ACT: reassess trade-offs as evidence changes

During execution, compare new findings with the user's core intent, explicit constraints and approved scope. Judge the practical and cumulative impact of each deviation. A one-line setting can change a security boundary.

### Costly criterion or answer: test it first

When a criterion, constraint or earlier answer blocks progress, calls for a patch or extra mechanism, or has absorbed substantial effort, test that item before classifying the deviation.

- **Your inference**: compare it with the user's goal. If the goal is reachable without it, drop it, continue and include the change in the completion report.
- **The user's words or choice**: ask once how firm it is. State the cost so far and offer dropping or relaxing it as the first option. Record the answer in the plan and treat it as settled.

Dropping a criterion you added is your call. Accepting a workaround that leaves a known fault in place is the user's: name the workaround and ask.

### Minor: adapt and report at completion

Use your judgment without interrupting the user when the change preserves the core outcome and hard constraints, stays within authorization, and the engineering benefit justifies the limited impact. Consider whether the user would reasonably accept the trade-off if fully informed.

This latitude includes small adjustments to important technical choices and slight changes in functionality. For example, use a native mechanism that covers the main workflow with a minor edge-case difference, or omit a nonessential convenience that would otherwise require a long-lived patch. Prefer the simpler path when it reduces implementation or maintenance cost. Verify the affected behavior and retain the reason for the final report.

### Major: pause for a decision

Stop before making the change if it would compromise a core goal or explicit constraint, conflict with a clear preference, exceed authorization, or materially change security, privacy, compatibility, upgrade or deployment workflows, cost or maintenance. Examples include moving to an unreleased channel, tying shared configuration to one machine, or taking on an ongoing custom patch. Pause if the consequences could be substantial and remain uncertain after investigation.

Explain the evidence, which part of the plan is affected and why. Present verified alternatives, their costs and your recommendation. Ask for the specific decision and wait for explicit confirmation. Revise the affected steps and validation criteria before resuming.

### Completion report

Summarize the actual outcome and verification results. For each deviation, including autonomous changes, state what was planned, what changed, why, and any behavioral difference, limitation or ongoing cost. Identify unverified work and blockers. Distinguish changes prepared, tested and activated where relevant.

## `update_plan` Usage in Codex CLI (if available)

- After the user approves execution, call `update_plan` to initialize the plan (short steps, one sentence each).
- Keep **exactly one** step as `in_progress`; others `pending`. Mark finished steps as `completed` promptly.
- Reflect minor adjustments in the tracker as work proceeds. For major changes, wait for confirmation before revising the plan and resuming.
- Mark only finished steps `completed`. Leave blocked or deferred work explicitly identified.

## Prompt Templates

See [Plan Mode prompt templates](references/prompt-templates.md) for planning-only, PLAN/ACT and short workflows.
