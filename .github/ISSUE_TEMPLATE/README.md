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
#
## Setup
#
# 1. Create a fine-grained PAT (or classic) with **Issues: Read and write** on
#    `kumpedns-backend` and `kumpedns-frontend`.
# 2. Add it as repository (or org) secret **`ISSUE_SYNC_TOKEN`** on `kumpedns-dns`.
# 3. Open or edit an issue and set Affected Repos = Backend and/or Frontend.
# 4. To sync an existing open issue, run **Sync Affected Repos issues** from the
#    Actions tab and enter that issue number.
