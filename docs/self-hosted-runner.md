# Self-hosted runner operations

The maintainer runs one repository-scoped runner with the custom label
`whoop-ci` in addition to GitHub's automatic `self-hosted`, `macOS`, and `ARM64`
labels. It is installed as a per-user macOS LaunchAgent from
`~/.local/share/whoop-actions-runner`, so it starts for the signed-in user and
the runner updates itself.

Check local and GitHub-visible status with:

```bash
cd ~/.local/share/whoop-actions-runner
./svc.sh status
gh api repos/<owner>/<repo>/actions/runners
```

The runner must remain repository-scoped. Do not share its label with another
repository, grant workflow write permissions, add secrets to the job, or switch
the pull-request trigger away from `pull_request_target`. The trusted workflow
definition checks the initiating actor, original pull-request author, and head
repository before it checks out proposed code. Dependabot is additionally
restricted to pinned `actions/checkout` updates in the two allowlisted workflow
files and to registry version changes in the npm and uv manifests and lockfiles
(everything else in those files must match the base). Checkout does not persist GitHub credentials.

The workflow-level policy is the mandatory boundary. For defense in depth,
migrate the runner to a dedicated non-admin macOS account that cannot read the
interactive user's files, signing credentials, or private WHOOP assets. Until
that migration is complete, do not add repository secrets or private asset paths
to this runner's environment.

If the runner is intentionally removed, first stop and uninstall its service,
then remove it in the repository's Actions settings. Registration tokens are
short-lived secrets: obtain one only during registration and never save or log
it.

Self-hosted runner use does not consume GitHub-hosted Actions minutes. The
manual `iOS CI` workflow is the only path that can consume paid hosted macOS
minutes.
