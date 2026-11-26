---
name: terraform-plan
description: Run terraform plan on the infra directory of the GitOps repository and attach it to a ticket.
version: 1.0.0
author: Filipe Motta
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [Terraform, Plan, Infrastructure]
    related_skills: [gitops-pr]
    requires_toolsets: [terminal]
---

# terraform-plan

Answers "what would Terraform change?" with a plan, attached to a ticket for a
person to read. Applying is the pipeline's job, with an identity that can write.

## When to Use

A question about infrastructure drift, or a proposed change under `infra/`.

## Procedure

1. Run the plan on `main` and comment it on the ticket. It prints `PLAN ...` lines
   and `COMMENTED ON ISSUE=<number>`:

```bash
bash ${HERMES_SKILL_DIR}/scripts/plan.sh <issue>
```

2. Report the summary line. Do not run apply or destroy.

## Pitfalls

- A plan can print values. Do not attach a plan of a configuration that handles
  sensitive values that are not marked `sensitive`.

## Verification

The output has a `PLAN Plan:` or a `PLAN No changes.` line.
