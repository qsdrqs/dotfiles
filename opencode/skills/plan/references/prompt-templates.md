# Plan Mode Prompt Templates

## Template A: Strict Planning (no execution)

```text
Plan only. Keep investigation read-only and do not write the implementation.
Before research, explain any essential background in plain language and
relate it to my goal. Explain why you need any missing facts before asking.
Check the current setup, supported behavior, defaults and engineering costs.
Before asking me to decide, explain new terms, how each viable option would
affect my workflow and which you recommend. Interview me about those trade-offs.
If only one path works, explain its limits. Recheck feasibility as I answer.

Present the goal, constraints, confirmed trade-offs, assumptions, steps,
scope, verification gates, risks and rollback. For each constraint and
success criterion, quote my words or label it as your inference. Stop after
the plan.
```

## Template B: PLAN / ACT Switching

```text
# Mode: PLAN
Before research, briefly explain any specialized concepts relevant to my goal.
Investigate without changing state. Check actual support, defaults, fallback
behavior and maintenance costs before presenting choices. In each interview
round, explain new terms and practical consequences in plain language before
asking me to choose. Recheck feasibility when my answers affect it.
For each requirement and success criterion, quote my words or label it as
your inference. Present the agreed trade-offs, scope, steps, validation, stop
conditions and rollback. Wait for ACT.

# Mode: ACT
After I approve execution, use your judgment on new trade-offs. You may make
small adjustments even to important technical choices or nonessential behavior
when they preserve my core intent and constraints and simplify implementation
or maintenance. Report these deviations and their effects at completion.
If a criterion or one of my earlier answers turns out to be expensive, test
it first: drop it and report when it was your inference and my goal is
reachable without it; ask me how firm it is when it was mine.
For major changes, stop, explain the evidence and viable alternatives, and
wait for my decision before revising the plan and continuing. Report actual
verification results and anything still unverified.
```

## Template C: Short Plan Before Action

```text
Explain essential background in plain language before research. Check
feasibility and trade-offs read-only. Explain what each unresolved choice
would change before asking me to decide. Give me up to three steps, scope,
validation and rollback. Wait for approval before making changes.
During execution, handle minor trade-offs that preserve my core intent and
hard constraints, including small functional differences. Pause for my
approval on major changes.
Finish with results, deviations, reasons and remaining limitations.
```
