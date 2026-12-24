## Agent skills

### Issue tracker

Issues and specs are tracked in GitHub Issues (`TsichiChang/agent-deck`, via `gh`). See `docs/agents/issue-tracker.md`.

### Triage labels

Uses the five default canonical triage labels (`needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix`). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context layout (`GLOSSARY.md` and `docs/adr/` at the repo root). See `docs/agents/domain.md`.

### Development, debugging & release

Local build (`./build.sh`), tests (`./test.sh`), CLI hardware/runtime diagnostics, `Vendor/agent-monitor/` sync, local `Made90Lighting` linking, and GitHub Release workflow (`./scripts/release.sh`, `.github/workflows/release.yml`). See `docs/development.md`.

Additional technical references under `docs/`:
- Runtime & T3/agent-monitor integration: `docs/agent-runtime-integration.md`
- DSH Web & Desktop integration: `docs/dsh-integration-research.md`
- MADE90 HID lighting protocol & hardware setup: `docs/made90-raw-lighting.md`, `docs/made90-hardware-setup.md`
