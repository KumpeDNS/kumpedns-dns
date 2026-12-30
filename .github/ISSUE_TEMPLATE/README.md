# Affected Repos issue sync
#
# Issues created from the **Bug report** form include an **Affected Repos**
# multi-select (DNS / Backend / Frontend). Workflow
# [`.github/workflows/sync-affected-issues.yml`](../workflows/sync-affected-issues.yml)
# copies the issue into:
#
# | Selection | Target repository |
# |-----------|-------------------|
# | Backend | `KumpeDNS/kumpedns-backend` |
# | Frontend | `KumpeDNS/kumpedns-frontend` |
# | DNS | (this repo — no copy) |
#
# Dedup: target issues include `synced-from: KumpeDNS/kumpedns-dns#N` in the body.
#
## Setup
#
# 1. Create a fine-grained PAT (or classic) with **Issues: Read and write** on
#    `kumpedns-backend` and `kumpedns-frontend`.
# 2. Add it as repository (or org) secret **`ISSUE_SYNC_TOKEN`** on `kumpedns-dns`.
# 3. Open or edit an issue with Affected Repos = Backend and/or Frontend.
# 4. To sync an existing open issue, run **Sync Affected Repos issues** from the
#    Actions tab and enter that issue number.
