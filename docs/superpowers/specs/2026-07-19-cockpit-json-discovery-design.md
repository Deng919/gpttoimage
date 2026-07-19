# Cockpit JSON Discovery Design

Date: 2026-07-19

## Goal

Extend the Cockpit account pool to discover top-level `.json` files in addition to `.txt` files, so existing Cockpit exports can be used without renaming them.

## Scope

- Automatic discovery scans the first level of `AccountDirectory` for both `*.txt` and `*.json`, case-insensitively.
- Explicit `AccountFile` accepts an absolute `.txt` or `.json` path.
- Both extensions use the existing strict UTF-8, top-level-array, account validation, deduplication, locking, queueing, retry, refresh merge, and redaction behavior.
- Subdirectories and all other extensions remain ignored in automatic mode and rejected in explicit mode.
- Candidate ordering remains deterministic before the existing random account selection: normalized full path, then array index.

## Compatibility

Existing `.txt` account pools and the `CockpitPath` alias remain unchanged. Aggregate dry-run counts include both supported extensions. No account identity, filename, array index, or authentication content is added to public output.

## Testing

Add regression coverage proving automatic discovery includes both extensions, ignores unsupported extensions and nested files, explicit `.json` selection works, and unsupported explicit extensions still fail safely. Update installer and documentation assertions to state `.txt` plus `.json` consistently.
