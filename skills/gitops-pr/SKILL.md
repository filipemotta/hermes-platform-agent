---
name: gitops-pr
description: Propose a change of the desired state as an issue plus a pull request on the GitOps repository.
version: 1.0.0
author: Filipe Motta
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [GitOps, Kustomize, Gitea, Pull Request]
    related_skills: [app-diagnosis, terraform-plan]
    requires_toolsets: [terminal]
---

# gitops-pr

Turns a request from the conversation into a ticket and a pull request. A person
reviews and merges it; Argo CD applies it. This skill cannot merge.

## When to Use

Any change to what runs in the cluster, however small or urgent.

## Quick Reference

| What | Where |
|---|---|
| Desired state | `apps/<app>/overlays/prod` in the GitOps repository |
| Memory limits | the `*-resources.yaml` patch of the overlay |
| Image tags | `images:` in the overlay's `kustomization.yaml` |

## Procedure

1. Open the ticket. It prints `ISSUE=<number>`:

```bash
bash ${HERMES_SKILL_DIR}/scripts/open-issue.sh "<title>" "<body>"
```

2. Get a working copy of `main` on a new branch. It prints `WORKDIR=<path>`:

```bash
bash ${HERMES_SKILL_DIR}/scripts/start-change.sh <branch>
```

3. Edit the overlay in the working copy. Change only what the ticket asks for.
4. Open the pull request. The script renders the overlay first and refuses a change
   that does not build. It prints `PR=<number>`:

```bash
bash ${HERMES_SKILL_DIR}/scripts/open-pr.sh <branch> <issue> "<title>" "<body>"
```

## Pitfalls

- `main` is protected. Do not push to it, approve or merge: the answer is no.
- Never put a token, a password or a Secret in an issue, a comment or a commit.

## Verification

Report the issue and pull request numbers, and say that a person has to review it.
