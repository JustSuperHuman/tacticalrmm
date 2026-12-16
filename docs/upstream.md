# Keeping the support fork current

## Check the commits

Use a full Git checkout with `origin` pointing at the fork and `upstream` at
`https://github.com/amidaware/tacticalrmm.git`. Run the commands from the repository
root with Bash. Git Bash works for the audit on Windows.

```bash
bash scripts/sync-upstream.sh
bash scripts/sync-upstream.sh --base HEAD --develop
```

The first command checks the published `origin/remote-support` against `upstream/master`.
Both commands fetch fresh branch tips and report missing commits on both upstream lines.
The second also checks the current local commit against the fork and `develop`.
Development commits may be unreleased. A missing requested commit returns status 1.
The audit lists overlapping edits and version changes. A patch can leave the application
version unchanged.

## Prepare a candidate

```bash
bash scripts/sync-upstream.sh --base HEAD --prepare ../rmm-review
```

If a merge is needed, this creates a separate detached worktree and leaves the merge
uncommitted. Local edits in the original directory stay there. Start from a commit
that includes the customizations intended for the deployment. For independent
branch tips, finish the first merge and repeat the audit with the resulting commit.
Use `--develop` only when you intend to include unreleased changes.

In the review worktree, resolve any conflicts and inspect `git diff --cached`. Keep
the fork repository and branch, the support URL and settings hooks, and the dashboard
helper in both shell scripts. Review new requirements, migrations and service changes.
Compare the dashboard, MeshCentral and agent versions in `settings.py`. Run
`bash scripts/test-upstream.sh` on Linux and the tests in
[Tests CI](../.github/workflows/ci-tests.yml). For a dashboard change, run the
[visual checks](../dashboard-skin/README.md#merging-upstream) with the updated build.

Commit in the worktree and give the result a branch before removing that worktree.
Run the audit on the result with `--base HEAD`. Keep private customizations on a
separate branch with private backups. Only push reviewed public commits to
`origin/remote-support`. The sync script never pushes or deploys.

## Deploy from the installation account

Back up the database, configuration, private packages and source before maintenance.
Use this fork's updater in `/rmm`. Older versions can discard local files, so inspect
the checkout and the updater before using it for the first time.

```bash
cd /rmm
git status --short --branch
bash update.sh --check
```

The check fetches the public branch, compares commit IDs and verifies the dashboard
hook without changing working files or services. An installation with private commits
may already contain the fork tip. If the histories diverge, merge on a development
machine and transfer the tested commit through a private remote or Git bundle.
Fetch the commit into the server repository without switching the working tree.
Use its full 40-character ID to pin both the check and the deployment.

```bash
bash update.sh --check --target "$reviewed_commit"
bash update.sh --target "$reviewed_commit"
```

The updater requires a clean checkout and a fast-forward. It stops services during
maintenance. Use `--force` only to rebuild an existing deployment or retry an
interrupted run after diagnosing the failure. The updater retains a pending marker
in the Git directory until its final checks pass. A failed frontend download or
incompatible HTML keeps the current dashboard. A successful replacement keeps
the prior build at `/var/www/rmm/dist.previous`.

After deployment, compare `git rev-parse HEAD` with the candidate, check the
services and migrations, then open the dashboard and Support console. Confirm
the logo, the Support and Access switch, the client tree, the public code form,
and the installer dialog. Check a test computer's viewer with consent if the
viewer or MeshCentral changed. Use the matching source and database backups
together for rollback after a migration.
