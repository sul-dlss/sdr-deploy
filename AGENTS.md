# Project Guidelines

sdr-deploy is a command-line tool for tagging and deploying the DLSS Infrastructure Team's applications to each environment (qa, stage, prod), and for related checks across those repositories (tag verification, SSH connectivity, cocina-models versions, bundle audit).

## Layout

- `bin/sdr` runs `SdrCli` (Thor); `bin/sdr tag ...` runs `GitTagCli`. Commands hand off to service classes in `lib/`, which Zeitwerk autoloads.
- Settings, including the list of deployable repositories and their per-repo options, come from `config/settings.yml`, overridden by an untracked `config/settings.local.yml`.
- `tmp/repos` is a local cache of the deployed repositories. Never edit it, and leave it out of code searches.

## Safety

- Never run `bin/sdr deploy`, `bin/sdr tag ...`, `check_ssh`, `refresh_repos`, `check_cocina`, or `audit_repos` unless explicitly asked: they act on remote systems or the repository cache. `bin/sdr help [COMMAND]` is safe.

## Conventions

- Before writing or reviewing code, read `CODING_STANDARDS.md`.
- When CLI options or `config/settings.yml` keys change, update the matching `README.md` usage block or per-repo setting note.

## Checks

- There is no test suite. Before reporting work done, run `bundle exec rubocop` and fix offenses.
