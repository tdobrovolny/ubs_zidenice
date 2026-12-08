# Agent workflow

Use the [README](README.md) for the project overview, build and deployment
instructions, and [local lint commands](README.md#lint-and-pre-commit-checks).
When changing behavior, update the corresponding README section against the
actual scripts or workflows.

1. Fetch the current `origin/main` and make changes on a separate branch.
   Preserve existing user changes.
2. Run the local checks documented in the README. Push the branch and open a
   draft pull request targeting `main` (`gh pr create --draft --base main`).
   Open it as a draft so GitHub Actions can run lint and the image build and
   boot checks while the change is still under review.
3. Check GitHub's current requirements for `main` and wait for the applicable
   checks on the latest PR commit. Fix failures on the PR branch and recheck
   after pushing. Mark the PR ready once the checks pass.
4. When asked to merge, use the pull request and keep branch protection in
   effect. Verify GitHub reports the PR merged into `main` and report the
   checks that ran. For release changes, verify the publishing workflow
   separately from the PR checks.
