# Coding Standards

Judgement calls checked during review. Mechanical rules are enforced by RuboCop (`bundle exec rubocop`), so they are not repeated here.

## Structure

- Service classes have a class-method entry point that builds an instance and calls one method on it (e.g., `Deployer.deploy` → `new(...).deploy_all`, `SshChecker.check` → `new(...).check_ssh`). Take keyword arguments and expose state with `attr_reader`.
- Thor commands stay thin: they parse options, select repositories, and hand off to a service class. Reject invalid option combinations by raising `Thor::Error`.
- Behavior specific to a deployment tool lives in a `DeploymentStrategy` subclass (`deploy`, `check_ssh`, and optionally `self.preflight!`), selected by `DeploymentStrategy.for` from the repo's `deployment_strategy` setting. Strategy methods return `[status, output]` and rescue exceptions into a failed result, so one repository's failure doesn't stop the others.
- Per-repository behavior is configured in that repository's entry under `repositories` in `config/settings.yml` (e.g., `exclude_envs`, `non_standard_envs`, `deployment_strategy`), not hardcoded by repository name. Document each new key in `README.md`.

## Running work across repositories

- Run per-repository work with `Parallel` and `in_processes: Settings.num_parallel_processes`, inside `within_project_dir(repo:, environment:)` so commands use the project's own bundle and respect `exclude_envs` and `non_standard_envs`.
- Workers return results; the parent process reports them. Put parent-side side effects (progress bar, logging, files) in Parallel's `start:` / `finish:` hooks, not in the worker block.
- Report every failure, then raise `Thor::Error` so the command exits non-zero (e.g., `Deployer#deploy_all`, `SshChecker#check_ssh`).
- Run subprocesses with an argument array (e.g., `capture_command('bundle', 'exec', 'cap', environment, 'deploy')`), not an interpolated shell string. Older code still builds shell strings; don't copy that in new code.

## Terminal output

- Use `render_markdown` for headings and lists, and `colorize_success` / `colorize_failure` for status lines, so output respects `light_mode`.
- Use `TTY::ProgressBar` for progress across repositories and `TTY::Prompt` for confirmations. A confirmation guarding a risky action defaults to "no".
