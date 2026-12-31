# Affected Repos issue sync
#
# Issues can set the **Affected Repos** sidebar field (DNS Stack / Backend /
# Frontend). Older bug-form bodies with the same heading are still read. Workflow
# [`.github/workflows/sync-affected-issues.yml`](../workflows/sync-affected-issues.yml)
# copies the issue into:
#
# | Selection | Target repository |
# |-----------|-------------------|
# | Backend | `KumpeDNS/kumpedns-backend` |
# | Frontend | `KumpeDNS/kumpedns-frontend` |
# | DNS Stack | (this repo — no copy) |
#
# Dedup: target issues include `synced-from: KumpeDNS/kumpedns-dns#N` in the body.
# Linked issues stay aligned on assignees, Priority, Effort, Affected Repos, and issue type.
# If **DNS Stack** is not selected, the DNS issue closes after every linked
# Backend/Frontend issue is closed, and reopens if a linked issue is opened again.
#
## Setup
#
# 1. Create a fine-grained PAT (or classic) with **Issues: Read and write** on
#    `kumpedns-dns`, `kumpedns-backend`, and `kumpedns-frontend`.
# 2. Add it as an org secret, or as **`ISSUE_SYNC_TOKEN`** on all three repos.
# 3. Open or edit an issue and set Affected Repos = Backend and/or Frontend.
#    Assignees, Priority, Effort, Affected Repos, and issue type sync across the linked issues.
# 4. To sync an existing open issue, run **Sync Affected Repos issues** from the
#    Actions tab and enter that issue number.
