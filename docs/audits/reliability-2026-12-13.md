# Reliability audit: ha-direct-access-skill

- Repo: ha-direct-access-skill
- Date: 2026-12-13
- Stack: Python and shell recipes in a Claude skill (SKILL.md), plus a shell setup script and a Python packaging script. There are no live automations or scripts.
- Skipped: tests (none), dependencies, build output, .gitignore patterns
- Status: all 7 findings fixed on 2026-12-13, in the commit after this report. A reviewer pass on the fixes also made the edit recipes shell-safe and added handling for a check that times out or a restore that fails.
- Note: most of the "code" here is recipes that Claude copies and runs against a live Home Assistant. A weakness in a recipe repeats every time someone uses it.

## Summary

| Concept | Findings | Worst severity |
|---|---|---|
| Timeouts | 3 | Med |
| Retries | none found | n/a |
| Exponential backoff | none found | n/a |
| Idempotency | 4 | High |
| Caching | none found | n/a |
| Rate limiting | none found | n/a |

## High

### 1. "Safest" file-edit recipe empties the live file before writing it
- Concept: Idempotency
- Severity: High
- Location: `ha-direct-access/SKILL.md:580-589` (Method 3); also `:562-569` (Method 1 append) and `:577` (Method 2 `sed -i`)
- What's wrong: Method 3 reopens `automations.yaml` with mode `'w'`. That empties the file first, then writes the new content over the same SSH connection. There's no backup and no temp-file-then-rename step.
- Why it matters: if the connection drops between those two steps, `automations.yaml` is left empty or half-written. The next reload then quietly removes every automation, alarm and lock logic included. The skill warns about exactly this for `cat >` (`:557-559`), then labels a recipe with the same weakness "safest".
- Fix direction: write to a temp file next to the original, keep a timestamped backup, run `ha core check`, then `mv` the temp file into place.

### 2. Reload-all and restart recipes don't check that the alarm is idle
- Concept: Idempotency
- Severity: High (Med base, raised once as a silent safety-path failure)
- Location: `ha-direct-access/SKILL.md:120-142` (reload all), `:522-535` (restart)
- What's wrong: both recipes run right away. The skill's own lesson (`:813-815`) says a reload while the alarm is pending or triggered cancels the countdown part-way, but neither recipe checks the alarm state first.
- Why it matters: run mid-countdown, the loop prints `OK` for every service while the entry-delay or siren run has quietly stopped.
- Fix direction: add a first step that reads the `alarm_control_panel` state and stops if it's `pending`, `arming` or `triggered`.

## Med

### 3. REST calls have no timeout
- Concept: Timeouts
- Severity: Med
- Location: `ha-direct-access/SKILL.md:84, 102, 137, 162, 302, 424, 533, 607, 629, 662`
- What's wrong: every `urllib.request.urlopen(...)` leaves out `timeout=`, so it waits with no limit.
- Why it matters: if HA is mid-restart or the network blips, the command hangs and the Claude session stalls. In the 14-service reload loop, one hang blocks every call after it.
- Fix direction: add `timeout=15` to every `urlopen`, and longer for `check_config`.

### 4. SSH connect and commands have no timeout
- Concept: Timeouts
- Severity: Med
- Location: `ha-direct-access/SKILL.md:51-52, 179-180`; recipes at `:518-519, 574-577, 594-595, 634`
- What's wrong: `client.connect(...)` sets no `timeout`, `banner_timeout` or `auth_timeout`. `exec_command(...)` and the `stdout.read()` after it can block forever. That includes the slow `ha core check` and the `mosquitto_sub` call at `:634`.
- Why it matters: an unreachable host or a stuck SSH add-on (which the skill notes may need a restart, `:910`) freezes the session with no error.
- Fix direction: pass `timeout=10` to `connect` and a `timeout=` to `exec_command`, longer for `ha core check`.

### 5. Device-write recipe doesn't check the device is reachable
- Concept: Timeouts
- Severity: Med
- Location: `ha-direct-access/SKILL.md:616-630`, with the related advice at `:816-819`
- What's wrong: the MQTT LED-effect test sends to the switch without first checking whether its entity is `unavailable`. The keypad advice (check `*_ac_mains_disconnected` first) is written as a lesson, but no recipe does that check.
- Why it matters: a write to a dead node waits out the radio's own timeout and can hold up the commands queued behind it. When the write fails, the recipe gives no sign that anything went wrong.
- Fix direction: add a "state is not `unavailable`" check before any device-write recipe.

## Low

### 6. Template fan writes the speed helper on every call
- Concept: Idempotency
- Severity: Low
- Location: `ha-direct-access/SKILL.md:365-371, 401-407`
- What's wrong: `input_number.set_value` runs on every non-zero `set_percentage`, even when the value hasn't changed.
- Why it matters: extra state writes and recorder rows. Annoying, but harmless.
- Fix direction: only write when the new value differs from the stored one.

### 7. Packaging and setup scripts write in place
- Concept: Idempotency
- Severity: Low
- Location: `package.py:34-36`; `ha-direct-access/configure.sh:50-70`
- What's wrong: `package.py` writes the zip straight to its final name. `configure.sh` copies the example file, then edits it in place.
- Why it matters: a failure partway leaves a corrupt `.skill` file or a secrets file still holding placeholders. Re-running either script fixes it.
- Fix direction: write the zip to a temp name and `os.replace` it into place.

## Unsure
- `ha-direct-access/SKILL.md:774-775` (Retries): advises re-sending a "play once" alarm sound every 8 s until disarm, but shows no loop. A real version needs to stop when the alarm leaves `triggered`. Can't be judged without an implementation.

## Not reliability
- `ha-direct-access/SKILL.md:50, 178`: paramiko `AutoAddPolicy` accepts any SSH host key (man-in-the-middle risk). For /security-review.
- `ha-direct-access/configure.sh:55-57`: `sed` substitution uses `|` as its delimiter, so a value containing `|` or `&` would corrupt the secrets file. This is a correctness bug.
- `ha-direct-access/configure.sh:61`: an SSH password, if given, is stored in plain text in the git-ignored `.secrets/` folder.
- `ha-direct-access/SKILL.md:869-895`: the packaging snippet duplicates `package.py` and can drift from it.

## Coverage (Home Assistant only)
No `automations.yaml`, `scripts.yaml` or packages in the repo: 0 automations, 0 scripts, 0 waits without timeout, 0 rest/shell/command_line commands. Read: 11 REST snippets, 6 SSH snippets and 4 YAML examples in SKILL.md, in full. README.md, SETUP.md and the secrets example are prose and placeholders, and were searched rather than read line by line.
