# Contributing

Built and maintained primarily for my own use. Issues and PRs are welcome. I fix what fits my goals and cannot promise merges, timelines, or ongoing support.

Read [AGENTS.md](AGENTS.md) for the hard boundaries and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for how the parts fit.

1. Run `make check` before every commit. Linux needs Nix with flakes enabled.
2. Build UI changes on a Mac with `make build`. Linux only lints them.
3. To run on your own iPhone, set your team and bundle ID in `Config/Local.xcconfig` (see the `.example` file).

- Start every Swift, Python, and shell file with `SPDX-License-Identifier: AGPL-3.0-only` in a comment.
- Use [Conventional Commits](https://www.conventionalcommits.org), such as `fix(chat): keep sent messages`.
- Test decisions in `GlassCore`, and keep views thin.
- Do not add custom cryptography, core source, upstream artwork, or private hosts and keys. `make preflight` looks for them.

Your contribution is licensed under AGPL-3.0-only.
