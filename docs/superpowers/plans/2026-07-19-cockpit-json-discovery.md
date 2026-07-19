# Cockpit JSON Discovery Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Allow the Cockpit account pool to discover and explicitly select both `.txt` and `.json` account-array files.

**Architecture:** Keep parsing and account orchestration unchanged. Expand only the source-file extension whitelist and automatic top-level enumeration, then align installer guidance and user documentation.

**Tech Stack:** Windows PowerShell 5.1, self-contained PowerShell tests, Markdown, Git.

---

## File Structure

- Modify `tests/run-cockpit-tests.ps1`: regression coverage for automatic and explicit JSON discovery.
- Modify `scripts/CockpitPool.psm1`: supported-extension validation and top-level enumeration.
- Modify `install-cockpit-wrapper.ps1`: installed Agent rule for `.txt` and `.json` scanning.
- Modify `README.md`, `SECURITY.md`, `docs/API.md`, `docs/ARCHITECTURE.md`, `docs/TROUBLESHOOTING.md`, and `examples/prompts.md`: public contract updates.

### Task 1: Test and implement JSON discovery

- [ ] **Step 1: Write failing discovery tests**

Update the pool discovery fixture so one valid account is stored in a top-level `.json`, retain a top-level `.txt`, add an ignored unsupported extension, and assert both supported files are counted. Add explicit `.json` `AccountFile` and `AccountIndex` assertions. Keep an unsupported explicit extension assertion:

```powershell
$jsonPath = Join-Path $root 'selected.json'
Write-TestJson -Path $jsonPath -Value @((New-FakeCockpitAccount))
$jsonExact = & $poolModule {
    param($Directory, $File)
    Get-CockpitPoolSnapshot -AccountDirectory $Directory -AccountFile $File -AccountIndex 1
} $root $jsonPath
Assert-Equal 1 $jsonExact.ValidAccounts 'explicit JSON selection must be supported'
```

- [ ] **Step 2: Run the Cockpit tests and verify RED**

Run:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run-cockpit-tests.ps1
```

Expected: JSON discovery/selection assertions fail because only `.txt` is supported.

- [ ] **Step 3: Implement the minimal extension change**

In `Get-CockpitPoolSnapshot`, accept only `.txt` and `.json` explicitly and enumerate both extensions without recursion:

```powershell
$supportedExtensions = @('.txt', '.json')
$extension = [IO.Path]::GetExtension($AccountFile)
if ($extension -notin $supportedExtensions) {
    throw 'AccountFile must use the TXT or JSON extension.'
}

$files = @(
    Get-ChildItem -LiteralPath $AccountDirectory -File |
        Where-Object { $_.Extension -in $supportedExtensions } |
        Sort-Object -Property FullName
)
```

- [ ] **Step 4: Run the Cockpit tests and verify GREEN**

Run the same Cockpit test command. Expected: all tests pass, including JSON discovery and explicit selection.

### Task 2: Update public guidance and verify

- [ ] **Step 1: Update installer and documentation**

Replace TXT-only discovery wording with top-level `.txt` and `.json` wording. Preserve all existing non-recursive, multi-account-array, security, retry, and routing constraints.

- [ ] **Step 2: Run the full suite**

```powershell
npm.cmd test
```

Expected: MCP and Cockpit suites report zero failures.

- [ ] **Step 3: Deploy and run installed dry-run**

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install-cockpit-wrapper.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File D:\CodexTools\gpttoimage-session\generate-current-account.ps1 -Prompt dry-run -Out D:\Downloads\gpttoimage-tests\account-pool-20260719\dry-run.png -DryRun
```

Expected: installed dry-run scans all four current top-level account files, reports the aggregate valid-unique and duplicate counts accurately, and does not create the output PNG.

- [ ] **Step 4: Commit and push main**

```powershell
git add scripts/CockpitPool.psm1 tests/run-cockpit-tests.ps1 install-cockpit-wrapper.ps1 README.md SECURITY.md docs/API.md docs/ARCHITECTURE.md docs/TROUBLESHOOTING.md examples/prompts.md docs/superpowers/specs/2026-07-19-cockpit-json-discovery-design.md docs/superpowers/plans/2026-07-19-cockpit-json-discovery.md
git commit -m "feat: discover Cockpit JSON account files"
git push origin main
```
