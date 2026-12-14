---
name: ha-direct-access
description: >
  Direct access to your Home Assistant instance via Desktop Commander.
  Use this skill whenever making any change to Home Assistant — editing config files,
  writing automations, running CLI commands, calling the REST API, or performing QA checks.
  This skill is required for all HA work on your instance. Always read it before touching anything
  in HA, including simple tasks like reloading automations or checking entity states.
---

# Home Assistant Direct Access

## Connection Details

Real connection details (host, SSH key path, API token) live in
`{{SKILL_PATH}}/.secrets/connection.md` — a folder that is gitignored, never
committed, and never packaged into the `.skill` upload. Read that file first
(via Desktop Commander / filesystem access) and substitute its values for every
`{{HA_IP}}`, `{{SSH_KEY_PATH}}` and `{{HA_TOKEN}}` placeholder in the commands
below. If `.secrets/` doesn't exist yet, run `configure.sh` or copy
`.secrets.example/` to `.secrets/` and fill it in by hand.

**Never write real values back into this file.** It is meant to stay safe to
share, sync to git, and package.

### Prefer the Home Assistant MCP server when it covers the task

If a Home Assistant MCP server is connected, use it first for what it covers
(entity state, service calls, automations/scripts, history, logs). Its tool
calls never put the bearer token in a visible command. Fall back to the SSH and
REST patterns below for what it doesn't expose — raw YAML edits, `ha core check`,
log grepping, MQTT test payloads.

---

## SSH Access

Use **key-based auth** (see SETUP.md). With an `~/.ssh/config` alias
(e.g. `Host ha` → `root@{{HA_IP}}`, `IdentityFile` = your key), plain
`ssh ha 'YOUR COMMAND'` works for one-liners.

### Standard paramiko pattern (multi-command, SFTP)

`{{SSH_KEY_PATH}}` must be an absolute path — paramiko does not expand `~`.

```python
python3 -c "
import paramiko
client = paramiko.SSHClient()
client.load_system_host_keys()   # trust only the key recorded in ~/.ssh/known_hosts
client.connect('{{HA_IP}}', port=22, username='root', key_filename='{{SSH_KEY_PATH}}',
               timeout=10, banner_timeout=10, auth_timeout=10)
stdin, stdout, stderr = client.exec_command('YOUR COMMAND HERE', timeout=30)
print(stdout.read().decode())
client.close()
"
```

The host key must already be in `~/.ssh/known_hosts` (SETUP.md's `ssh ... 'echo ok'`
test records it). paramiko then refuses any other key, so a machine pretending to
be HA can't collect your commands. If HA's SSH add-on is reinstalled or restored,
its key changes and the connection is refused: run `ssh-keygen -R YOUR_HA_IP`,
then the SETUP.md test again, and only accept the new key if you just did that.

Always pass the timeouts: without them an unreachable HA or a stuck SSH add-on
hangs the session with no error. `exec_command(..., timeout=)` makes the
`stdout.read()` that follows raise instead of blocking; use `timeout=180` for
slow commands such as `ha core check`.

### Key files on HA

| File | Purpose |
|------|---------|
| `/homeassistant/automations.yaml` | All automations |
| `/homeassistant/scripts.yaml` | All scripts |
| `/homeassistant/configuration.yaml` | Core config, template entities |
| `/homeassistant/homekitbridge.yaml` | HomeKit Bridge filter config |
| `/homeassistant/secrets.yaml` | Passwords, tokens (never read aloud) |

---

## REST API Access

Use `urllib.request` (stdlib, always available). Do NOT use `requests` — it may not be installed.
Always pass `timeout=` to `urlopen` (15 s; 60 s for `check_config`) — without it a call to
an HA that is restarting or unreachable waits forever.

### GET states

```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/states',
    headers={'Authorization': f'Bearer {TOKEN}'}
)
resp = urllib.request.urlopen(req, timeout=15)
states = json.loads(resp.read())
[print(s['entity_id'], s['state']) for s in states if 'keyword' in s['entity_id']]
"
```

### POST service call

```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/services/DOMAIN/SERVICE',
    data=json.dumps({}).encode(),
    headers={'Authorization': f'Bearer {TOKEN}', 'Content-Type': 'application/json'},
    method='POST'
)
resp = urllib.request.urlopen(req, timeout=15)
print('Status:', resp.status)
"
```

---
## Targeted Reloads (no restart needed)

Always prefer targeted reloads over full HA restarts. Full restarts only required when adding a new integration or platform to `configuration.yaml`.

| What changed | Service to call |
|---|---|
| automations.yaml | `automation/reload` |
| scripts.yaml | `script/reload` |
| configuration.yaml templates | `template/reload` |
| homekitbridge.yaml | `homekit/reload` |
| All of the above | Call each in sequence |

### Reload all reloadable components

A reload cancels in-flight automation and script runs, so it first stops if any
alarm panel is arming, pending or triggered (an exit or entry countdown would be
cut off part-way, with every reload still printing OK). Use the same check before
a single targeted reload and before a restart.

```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
BASE = 'http://{{HA_IP}}:8123/api/services'
HEADERS = {'Authorization': f'Bearer {TOKEN}', 'Content-Type': 'application/json'}
states = json.loads(urllib.request.urlopen(urllib.request.Request(
    'http://{{HA_IP}}:8123/api/states', headers=HEADERS), timeout=15).read())
busy = [s['entity_id'] for s in states if s['entity_id'].startswith('alarm_control_panel.')
        and s['state'] in ('arming', 'pending', 'triggered')]
if busy:
    raise SystemExit(f'STOP: alarm busy {busy}; wait until it settles, then reload')
services = [
    'automation/reload', 'script/reload', 'scene/reload', 'template/reload',
    'homekit/reload', 'input_boolean/reload', 'input_number/reload',
    'input_select/reload', 'input_text/reload', 'input_datetime/reload',
    'timer/reload', 'counter/reload', 'schedule/reload', 'zone/reload'
]
for svc in services:
    req = urllib.request.Request(f'{BASE}/{svc}', data=b'{}', headers=HEADERS, method='POST')
    try:
        resp = urllib.request.urlopen(req, timeout=15)
        print(f'OK {svc}')
    except Exception as e:
        print(f'FAIL {svc}: {e}')
"
```

---

## QA — Required Before Closing Any Task

**A task is not complete until both checks pass clean.**

### 1. Config check

```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/config/core/check_config',
    data=b'{}',
    headers={'Authorization': f'Bearer {TOKEN}', 'Content-Type': 'application/json'},
    method='POST'
)
resp = urllib.request.urlopen(req, timeout=60)
result = json.loads(resp.read())
print(result.get('result'), result.get('errors', 'none'))
"
```

Expected: `valid None`

### 2. Core check via SSH

The repairs API is WebSocket-only — use HA CLI over SSH instead:

```python
python3 -c "
import paramiko
client = paramiko.SSHClient()
client.load_system_host_keys()   # trust only the key recorded in ~/.ssh/known_hosts
client.connect('{{HA_IP}}', port=22, username='root', key_filename='{{SSH_KEY_PATH}}',
               timeout=10, banner_timeout=10, auth_timeout=10)
stdin, stdout, stderr = client.exec_command('ha core check 2>&1', timeout=180)
print('Core check:', stdout.read().decode().strip())
client.close()
"
```

Expected: `Command completed successfully.`

For visual confirmation ask a household member to screenshot Settings → Repairs in the HA UI.

---

## Entity Reference

> Fill this section in with your own entity IDs as you discover them during sessions.
> This eliminates repeated SSH state queries and keeps sessions fast.
> Ask Claude to update this section at the end of any HA session.

### Structure to follow

```
### Lights & Switches
| Entity | Device | Location |
|--------|--------|----------|
| `light.den` | Hue bulb | Den |

### Fans
| Entity | Device | Location |
|--------|--------|----------|
| `fan.den_fan` | Smart fan | Den |

### Temperature Sensors
| Entity | Location |
|--------|----------|
| `sensor.downstairs_temperature` | Thermostat |

### Locks & Doors
| Entity | Device |
|--------|--------|
| `lock.front_door` | Smart lock |
| `binary_sensor.front_door` | Door contact sensor |
| `binary_sensor.doorbell_button` | Doorbell press |

### Alarm
| Entity | States |
|--------|--------|
| `alarm_control_panel.alarmo` | disarmed, arming, armed_home, armed_away, armed_night, pending, triggered |

### Z2M Device Friendly Names (MQTT topics)
| Friendly Name | Device | Notes |
|---------------|--------|-------|
| `Your Device Name` | Device type | Case-sensitive, special chars matter |
```

MQTT topic format: `zigbee2mqtt/FRIENDLY_NAME/set`

---

## VZM31-SN LED Reference

MQTT set topics:
- `zigbee2mqtt/Den Fan & Light Switch/set`
- `zigbee2mqtt/Bedroom Fan & Light Switch/set`

### LED effect payload
```json
{"led_effect": {"effect": "EFFECT_NAME", "color": COLOR_NUMBER, "level": 40, "duration": DURATION_SECONDS}}
```
`duration: 255` = persistent. Always follow with a clear after testing.

### Color numbers
| Color | Number |
|-------|--------|
| Red | 0 |
| Orange | 21 |
| Yellow | 42 |
| Green | 85 |
| Cyan | 127 |
| Blue | 170 |
| Violet | 212 |
| Pink | 234 |
| White | 255 |

### Effect names
| Effect | Use case |
|--------|----------|
| `solid` | Persistent armed states |
| `slow_blink` | Arming, door open/unlocked |
| `fast_blink` | Entry delay (pending) |
| `chase` | Triggered alarm |
| `clear_effect` | Reset LED to off |

### Clear payload
```json
{"led_effect": {"effect": "clear_effect", "color": 0, "level": 0, "duration": 0}}
```

### Kill default blue
```json
{"led_intensity_when_on": 0, "led_intensity_when_off": 0}
```

---

## HomeKit-Friendly Fan Template (Inovelli VZM31-SN + Canopy)

The VZM31-SN dimmer in fan mode (paired with the Blue Fan/Light Canopy Module over Z2M) exposes a fan entity with `preset_modes`. HA's HomeKit Bridge renders any fan with `preset_modes` as an expanded tile that hides tap-to-toggle — the fan can only be turned off by dragging the slider to 0. The fix is a percentage-only template fan that wraps the canopy. HomeKit treats it as a simple fan tile: tap toggles on/off (resuming the last speed), long-press opens the slider for speed. Mirrors the Lutron Aurora UX. See HA core issue [#105179](https://github.com/home-assistant/core/issues/105179) for the upstream cause.

**Breeze / smart mode:** the canopy's wind-pattern mode is a Z2M `preset_mode`, so it cannot live on the fan tile without re-breaking tap-to-toggle. The pattern below exposes it as a separate HomeKit **switch** tile per fan (Step 3b). Turning the switch on enters the pattern; turning it off returns the fan to its last steady speed. The Z2M preset name varies across firmware/converter versions — common values are `smart`, `breeze`, `Breeze`, `breeze_1`. **Always discover the actual name from the entity's `preset_modes` attribute before writing the YAML** — see the query in Step 3b. The switch is named "Fan Breeze" in this skill regardless of the underlying preset name; rename if `smart` makes more sense in your home.

### Step 1 — Confirm canopy fan entity IDs

Before applying anything, confirm the actual canopy fan `entity_id`s — names below are illustrative. Use the GET states pattern from earlier in this skill:

```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/states',
    headers={'Authorization': f'Bearer {TOKEN}'}
)
states = json.loads(urllib.request.urlopen(req, timeout=15).read())
[print(s['entity_id'], '->', s['state']) for s in states if s['entity_id'].startswith('fan.')]
"
```

Replace `fan.den_fan` / `fan.bedroom_fan` in the YAML below with whatever you find.

### Step 2 — Helpers (configuration.yaml)

```yaml
input_number:
  den_fan_last_speed:
    name: Den Fan Last Speed
    min: 33
    max: 100
    step: 33
    initial: 66
    icon: mdi:fan
  bedroom_fan_last_speed:
    name: Bedroom Fan Last Speed
    min: 33
    max: 100
    step: 33
    initial: 66
    icon: mdi:fan
```

### Step 3 — Template fans (configuration.yaml)

Deliberately omits `preset_modes` — that is what restores tap-to-toggle in HomeKit. `speed_count: 3` snaps the slider to 33/66/100 (low/med/high), matching the canopy module's discrete speeds.

```yaml
template:
  - fan:
      - name: "Den Fan"
        unique_id: den_fan_hk
        state: >
          {{ states('fan.den_fan') not in
             ['off', 'unavailable', 'unknown'] }}
        percentage: >
          {% set p = state_attr('fan.den_fan', 'percentage') | int(0) %}
          {% if p > 0 %}{{ p }}
          {% else %}{{ states('input_number.den_fan_last_speed') | int(66) }}
          {% endif %}
        speed_count: 3
        turn_on:
          - service: fan.set_percentage
            target:
              entity_id: fan.den_fan
            data:
              percentage: >
                {{ states('input_number.den_fan_last_speed')
                   | int(66) }}
        turn_off:
          - service: fan.turn_off
            target:
              entity_id: fan.den_fan
        set_percentage:
          - service: fan.set_percentage
            target:
              entity_id: fan.den_fan
            data:
              percentage: "{{ percentage }}"
          - if: >
              {{ percentage | int(0) > 0 and percentage | int(0) !=
                 states('input_number.den_fan_last_speed') | int(0) }}
            then:
              - service: input_number.set_value
                target:
                  entity_id: input_number.den_fan_last_speed
                data:
                  value: "{{ percentage }}"
      - name: "Bedroom Fan"
        unique_id: bedroom_fan_hk
        state: >
          {{ states('fan.bedroom_fan') not in
             ['off', 'unavailable', 'unknown'] }}
        percentage: >
          {% set p = state_attr('fan.bedroom_fan', 'percentage') | int(0) %}
          {% if p > 0 %}{{ p }}
          {% else %}{{ states('input_number.bedroom_fan_last_speed') | int(66) }}
          {% endif %}
        speed_count: 3
        turn_on:
          - service: fan.set_percentage
            target:
              entity_id: fan.bedroom_fan
            data:
              percentage: >
                {{ states('input_number.bedroom_fan_last_speed')
                   | int(66) }}
        turn_off:
          - service: fan.turn_off
            target:
              entity_id: fan.bedroom_fan
        set_percentage:
          - service: fan.set_percentage
            target:
              entity_id: fan.bedroom_fan
            data:
              percentage: "{{ percentage }}"
          - if: >
              {{ percentage | int(0) > 0 and percentage | int(0) !=
                 states('input_number.bedroom_fan_last_speed') | int(0) }}
            then:
              - service: input_number.set_value
                target:
                  entity_id: input_number.bedroom_fan_last_speed
                data:
                  value: "{{ percentage }}"
```

### Step 3b — Breeze / smart switches (configuration.yaml)

One template switch per fan. `state` reflects whether the canopy is currently in the wind-pattern preset. `turn_on` invokes the canopy's `set_preset_mode`; `turn_off` exits the preset by setting a steady percentage equal to the remembered last speed.

**Before writing this block, discover the actual preset name and substitute it everywhere `breeze` appears below.** Run:

```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/states/fan.den_fan',
    headers={'Authorization': f'Bearer {TOKEN}'}
)
print(json.loads(urllib.request.urlopen(req, timeout=15).read())['attributes'].get('preset_modes'))
"
```

Pick the wind-pattern entry from that list (commonly `smart`, `breeze`, `Breeze`, or `breeze_1`) and use it as the `preset_mode:` value AND in the `state:` comparison. The two must match exactly, including case.

```yaml
template:
  - switch:
      - name: "Den Fan Breeze"
        unique_id: den_fan_breeze
        icon: mdi:weather-windy
        state: >
          {{ state_attr('fan.den_fan', 'preset_mode') == 'breeze' }}
        turn_on:
          - service: fan.set_preset_mode
            target:
              entity_id: fan.den_fan
            data:
              preset_mode: breeze
        turn_off:
          - service: fan.set_percentage
            target:
              entity_id: fan.den_fan
            data:
              percentage: >
                {{ states('input_number.den_fan_last_speed') | int(66) }}
      - name: "Bedroom Fan Breeze"
        unique_id: bedroom_fan_breeze
        icon: mdi:weather-windy
        state: >
          {{ state_attr('fan.bedroom_fan', 'preset_mode') == 'breeze' }}
        turn_on:
          - service: fan.set_preset_mode
            target:
              entity_id: fan.bedroom_fan
            data:
              preset_mode: breeze
        turn_off:
          - service: fan.set_percentage
            target:
              entity_id: fan.bedroom_fan
            data:
              percentage: >
                {{ states('input_number.bedroom_fan_last_speed') | int(66) }}
```

### Step 4 — HomeKit filter (homekitbridge.yaml)

Hide the raw canopy fan from HomeKit; expose only the template fan and the breeze switch. Otherwise Apple Home will show duplicate tiles.

```yaml
filter:
  exclude_entities:
    - fan.den_fan
    - fan.bedroom_fan
  include_entities:
    - fan.den_fan_hk
    - fan.bedroom_fan_hk
    - switch.den_fan_breeze
    - switch.bedroom_fan_breeze
```

### Step 5 — Apply

Reload in this order — no restart needed:

| Service | Why |
|---|---|
| `input_number/reload` | Picks up the new helpers |
| `template/reload` | Picks up the new template fans |
| `homekit/reload` | Re-publishes the HomeKit Bridge with the filter change |

Then run the standard QA — config check + `ha core check` — before closing the task.

### Step 6 — Verify in HomeKit

Confirm on the iPhone:

- Tap the fan tile → toggles on (at last speed) / off
- Long-press the fan tile → slider appears, speeds snap to low/med/high
- Toggling off then back on resumes the last speed (not 100%)
- Tap the **Fan Breeze** switch tile → fan enters breeze pattern
- Tap the breeze switch off → fan returns to the last steady speed
- Tapping the fan tile or moving the slider while breeze is active also exits breeze (because it sends a steady percentage to the canopy)

If tap still doesn't toggle, check that the template fan does **not** have `preset_modes` in its definition — that is the single most common regression.

---

## Common Patterns

### Read large files via SSH (use sed ranges, not cat)
```python
client.exec_command('wc -l /homeassistant/automations.yaml', timeout=30)
client.exec_command('sed -n "100,200p" /homeassistant/automations.yaml', timeout=30)
```

### Full HA restart (confirm with your household first — ~60s downtime)
```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
HEADERS = {'Authorization': f'Bearer {TOKEN}', 'Content-Type': 'application/json'}
states = json.loads(urllib.request.urlopen(urllib.request.Request(
    'http://{{HA_IP}}:8123/api/states', headers=HEADERS), timeout=15).read())
busy = [s['entity_id'] for s in states if s['entity_id'].startswith('alarm_control_panel.')
        and s['state'] in ('arming', 'pending', 'triggered')]
if busy:
    raise SystemExit(f'STOP: alarm busy {busy}; wait until it settles, then restart')
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/services/homeassistant/restart',
    data=b'{}',
    headers=HEADERS,
    method='POST'
)
print('Restart sent:', urllib.request.urlopen(req, timeout=15).status)
"
```
Apple Home / HomeKit clients stay responsive during the restart.

### Never write `.storage/*` files while HA is running

HA keeps registries, dashboards and many integration configs (Alarmo, Lovelace,
entity/device registries) in memory and flushes them to `.storage/` on its own
schedule. A direct file edit is either ignored or silently overwritten — and can
leave dangling references that break things later. Always use the matching API:

| What | Write path |
|------|------------|
| Entity / device registry (rename, area, labels) | WebSocket `config/entity_registry/update`, `config/device_registry/update` |
| Dashboards (storage mode) | WebSocket `lovelace/config` → modify → `lovelace/config/save` → re-read to verify |
| Alarmo sensors | `POST /api/alarmo/sensors` (see Alarmo section) |

The file-editing methods below are for YAML config (`automations.yaml`,
`scripts.yaml`, `configuration.yaml`, …) only.

### Safe file editing — three methods

SFTP works with the official **Terminal & SSH** add-on. Some SSH setups have no
`sftp` subsystem (`open_sftp()` fails with `Channel closed`); there, edit a local
copy and push it with `scp`, then run `ha core check`. Avoid
`ssh host 'cat > file' < local` for important files — a dropped connection
truncates the target.

Never write a live YAML file in place: opening it with `'w'` or `'a'` changes
it before the new content has fully arrived, so a dropped connection leaves it
empty or half-written, and the next reload silently loses every automation in
it. Every method below reads the file, changes it in memory, then hands the
result to `safe_write`, which keeps a timestamped backup, writes a temp file
beside the original, renames it into place (all or nothing), and runs
`ha core check`, restoring the backup if the check fails. Nothing has been
reloaded at that point, so a failed check never reaches the running config.

```python
import shlex, socket, time
sftp = client.open_sftp()   # client from the standard paramiko pattern
PATH = '/homeassistant/automations.yaml'

def run(cmd, timeout=30):
    _, out, err = client.exec_command(cmd, timeout=timeout)
    text = out.read().decode() + err.read().decode()
    return out.channel.recv_exit_status(), text

def read_file(path):
    with sftp.open(path, 'r') as f:
        return f.read().decode()

def safe_write(path, new_content):
    stamp = time.strftime('%Y%m%d-%H%M%S')
    p = shlex.quote(path)
    tmp = shlex.quote(path + '.tmp')
    bak = shlex.quote(f'{path}.bak-{stamp}')
    code, msg = run(f'cp -p {p} {bak}')
    if code:
        raise SystemExit(f'Backup failed, nothing changed: {msg}')
    with sftp.open(path + '.tmp', 'w') as f:
        f.write(new_content)
    code, msg = run(f'mv {tmp} {p}')
    if code:
        raise SystemExit(f'Rename failed, original untouched: {msg}')
    try:
        code, msg = run('ha core check 2>&1', timeout=300)
    except socket.timeout:
        code, msg = 1, 'no answer from ha core check within 300 s'
    if code:
        try:
            rcode, rmsg = run(f'cp -p {bak} {tmp} && mv {tmp} {p}')
        except Exception as e:
            rcode, rmsg = 1, str(e)
        if rcode:
            raise SystemExit(f'CHECK FAILED AND RESTORE FAILED ({rmsg}). Copy {bak} over {p} by hand before any reload. Check said: {msg}')
        raise SystemExit(f'ha core check failed, backup restored: {msg}')
    print('Written and checked; backup at', bak)
```
Backups pile up as `*.bak-YYYYMMDD-HHMMSS` beside the file; HA ignores them.
Delete old ones now and then. Run `ha core check` once before editing: if it
already fails (a broken config, or `ha` can't reach the Supervisor from this
SSH shell), `safe_write` would roll back every edit, so fix that first.
`ha core check` exits 0 only when the check result is ok, and 1 for an invalid
config *and* for an API error such as a 401, so read its output to tell them
apart. A 401 in a non-interactive SSH command means the shell has no
`SUPERVISOR_TOKEN`: current Terminal & SSH add-ons pass it to every SSH
session, older ones only to login shells, so update the add-on.
The helper has no double quotes or `$`, so it is safe inside the
`python3 -c "..."` wrapper; keep it that way when adapting it.

**Method 1 — Append (preferred for new automations/scripts)**
Heredoc quoting breaks on YAML special characters. Always go through SFTP:
```python
content = read_file(PATH)
if not content.endswith('\n'):
    content += '\n'
safe_write(PATH, content + yaml_block)
```

**Method 2 — Delete lines by number**
```python
# Confirm line numbers first
code, text = run('grep -n ' + shlex.quote('target') + ' ' + PATH)
print(text)
lines = read_file(PATH).split('\n')   # not splitlines(): it numbers lines differently from grep -n
del lines[START - 1:END]   # 1-based, inclusive, as grep -n shows them
safe_write(PATH, '\n'.join(lines))
```

**Method 3 — String replace (handles quotes, slashes, ampersands)**
```python
content = read_file(PATH)
n = content.count('old_string')
if n != 1:
    raise SystemExit(f'Expected exactly 1 match, found {n}; nothing changed')
safe_write(PATH, content.replace('old_string', 'new_string', 1))
```

### HA log access
```python
client.exec_command('tail -100 /homeassistant/home-assistant.log', timeout=30)
client.exec_command('grep -i "keyword" /homeassistant/home-assistant.log | tail -50', timeout=30)
```

### Automation trace (why did/didn't it fire?)
```python
python3 -c "
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/trace/automation/AUTOMATION_ENTITY_ID',
    headers={'Authorization': f'Bearer {TOKEN}'}
)
traces = json.loads(urllib.request.urlopen(req, timeout=15).read())
if traces:
    t = traces[0]
    print('Last run:', t.get('timestamp'))
    print('Trigger:', json.dumps(t.get('trigger'), indent=2))
"
```
Replace AUTOMATION_ENTITY_ID with e.g. `automation.chime_front_door_open`.

### MQTT publish (testing Z2M effects)
```python
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
HEADERS = {'Authorization': f'Bearer {TOKEN}', 'Content-Type': 'application/json'}
# Check the device is online first: a write to a dead node fails silently and
# can hold up the commands queued behind it. Use any entity of the target device.
ENTITY = 'light.den_fan_light_switch'
state = json.loads(urllib.request.urlopen(urllib.request.Request(
    'http://{{HA_IP}}:8123/api/states/' + ENTITY, headers=HEADERS), timeout=15).read())['state']
if state == 'unavailable':
    raise SystemExit(f'{ENTITY} is unavailable; not sending')
req = urllib.request.Request(
    'http://{{HA_IP}}:8123/api/services/mqtt/publish',
    data=json.dumps({
        'topic': 'zigbee2mqtt/Den Fan & Light Switch/set',
        'payload': json.dumps({'led_effect': {'effect': 'slow_blink', 'color': 21, 'level': 40, 'duration': 10}})
    }).encode(),
    headers=HEADERS, method='POST'
)
urllib.request.urlopen(req, timeout=15)
```

### Get Z2M friendly names
```python
client.exec_command('mosquitto_sub -h localhost -t "zigbee2mqtt/bridge/devices" -C 1 | python3 -c "import json,sys; [print(d[\'friendly_name\']) for d in json.load(sys.stdin)]"', timeout=30)
```

---

## Alarmo sensor config: use the API, not `.storage/alarmo.storage`

Alarmo keeps its sensor/area/user/automation
config in an in-memory cache and writes it back to `.storage/alarmo.storage` on
its own schedule. Editing that file directly — even with a `config_entries`
reload afterward — does NOT stick: Alarmo overwrites your edits with its cached
copy, silently reverting every change. This once re-enrolled 7 deleted/renamed
sensors whose entities no longer existed; with `trigger_unavailable: true` they
blocked **every** arm attempt ("Alarm Failed to Arm — Open sensors: None ×N",
where "None" = the notification template reading `friendly_name` off entities
that no longer exist).

**Always mutate Alarmo sensors through its HTTP endpoint** `POST /api/alarmo/sensors`
(the same path its frontend uses). This updates memory AND persists correctly.

```python
import urllib.request, json
TOKEN = '{{HA_TOKEN}}'
HEADERS = {'Authorization': f'Bearer {TOKEN}', 'Content-Type': 'application/json'}

def alarmo_sensor(payload):
    req = urllib.request.Request('http://{{HA_IP}}:8123/api/alarmo/sensors',
        data=json.dumps(payload).encode(), headers=HEADERS, method='POST')
    return urllib.request.urlopen(req, timeout=15).status  # 200 = ok

# Remove a sensor
alarmo_sensor({'entity_id': 'binary_sensor.x', 'remove': True})
# Create / update a sensor (full field set)
alarmo_sensor({'entity_id': 'binary_sensor.y', 'type': 'motion',
    'modes': ['armed_away'], 'use_exit_delay': True, 'use_entry_delay': False,
    'arm_on_close': False, 'allow_open': False, 'always_on': False,
    'trigger_unavailable': False, 'auto_bypass': False, 'auto_bypass_modes': [],
    'area': 'YOUR_ALARMO_AREA_ID', 'enabled': True, 'entry_delay': None, 'delay_on': None})
# Rename: pass new_entity_id (deletes old, creates new with remaining fields)
alarmo_sensor({'entity_id': 'binary_sensor.old', 'new_entity_id': 'binary_sensor.new',
    'type': 'window', 'modes': ['armed_away','armed_home','armed_night']})
```

Field schema (all optional except `entity_id`): `type` (door/window/motion/
tamper/environmental…), `modes`, `use_exit_delay`, `use_entry_delay`,
`arm_on_close`, `allow_open`, `always_on`, `trigger_unavailable`, `auto_bypass`,
`auto_bypass_modes`, `area`, `enabled`, `entry_delay`, `delay_on`, `group`,
`new_entity_id`, `remove`.

**Verification (3 layers — disk alone is misleading due to debounced writes):**
1. In-memory truth via WebSocket `alarmo/sensors` (source of truth, instant).
2. Disk after ~15s (the Store flush is debounced; reading too early shows stale).
3. `alarmo/ready_to_arm_modes` (WebSocket, `entity_id` required) confirms the
   system can actually arm — does NOT arm it, no sirens. Safe to run anytime.

The panel's `open_sensors` **attribute** is a cached snapshot from the last arm
attempt; it does not refresh until the next arm cycle. Trust `ready_to_arm_modes`
over `open_sensors` when verifying a fix.

Notes:
- Motion sensors → `use_exit_delay: True` so an active sensor never blocks arming;
  `trigger_unavailable: False` so a brief mesh drop doesn't block arming either.
- Keypad motion sensors are intentionally `enabled: False` (they false-trigger as
  you approach to disarm). Don't "fix" them to enabled without a reason.
- Look up your Alarmo area id with WebSocket `alarmo/areas` — it's install-specific.
- Same caching caveat applies to other `.storage`-backed configs; prefer the
  matching API/WebSocket write path over direct file edits everywhere.

---

## Renaming Entities Safely (lessons)

- **WebSocket renames don't update references.** `config/entity_registry/update`
  with `new_entity_id` changes only the registry. Update every YAML file,
  dashboard, Alarmo sensor and `homekitbridge.yaml` entry in the same change.
- **HomeKit Bridge keeps the accessory** through an entity_id rename when the
  entity has a `unique_id` — the aid is keyed on it. Room, scene and automation
  assignments survive; the accessory's serial number shows the new entity_id.
  Still update the bridge filter to the new entity_id, then `homekit/reload`.
- **Recorder history follows the entity** through a registry rename.
- **Swapping two names that occupy each other's IDs:** stage through a temp
  ID — `A → ztmp_x`, `B → A`, `ztmp_x → B`. Never do a direct A ↔ B
  find-and-replace. Entity IDs cannot contain a double underscore
  (`sensor.__tmp` fails with "Invalid entity ID"), so use a prefix like `ztmp_`.
  Same three-pass rule for MQTT topic strings in YAML.
- **Zigbee2MQTT device rename** that also renames every HA entity of the device:
  publish to `zigbee2mqtt/bridge/request/device/rename` with
  `{"from": "Old", "to": "New", "homeassistant_rename": true}`. New entities
  show `unknown` until the device next reports. When swapping two names, rename
  the device that frees the target name first.
- **Check Alarmo without arming:** open the sensor while disarmed, then call
  WebSocket `alarmo/ready_to_arm_modes` (`entity_id: alarm_control_panel.<yours>`).
  A blocking sensor drops the returned modes to `[]`. No siren, no arm.
- **LED test effects:** use `duration` of 30–60 s (and a bright `chase`) when
  someone has to walk to the switch — short effects expire before they get there.

---

## Field Lessons — Sirens, HomePods, HomeKit, Garage, Night Mode (2026-09)

### Playing audio clips on HomePods (Apple TV integration / pyatv)
- pyatv 0.18.0 with miniaudio 1.71 (HA 2026.9.4) stalls ~10 s and then raises
  `DecodeError('failed to init decoder', -17)` when streaming an **HTTP** audio file larger than
  ~56 KB (observed with WAV/FLAC; upstream reports MP3/OGG too — a read deadlock in pyatv's HTTP buffer,
  pyatv PR #2850). WAVs written by macOS `say` also carry a `FLLR` padding chunk that the decoder skips
  with a relative seek, which pyatv's HTTP reader refuses, so they are likely to fail over HTTP even when
  small. The fix on recent HA versions: put clips in `/media/<folder>/` and play
  `media-source://media_source/local/<folder>/<clip>.wav` with `media_content_type: music` — the
  apple_tv integration hands pyatv the **local file path** and it decodes instantly. TTS output is served
  over HTTP too, so it hits the same limit.
- `continue_on_error: true` only swallows `HomeAssistantError` — and not even all of those
  (ServiceNotFound, TemplateError, ConditionError and vol.Invalid still abort the run). A pyatv/miniaudio
  exception aborts the whole automation, including a later "restore volume" step. Run each speaker's
  volume + play in its own small script started with `script.turn_on` (fire-and-forget) so one failure
  can't abort the caller, and restore volumes from the caller.
- A HomePod used as an Apple TV's default speaker can report `off` (and therefore no `volume_level`)
  while still connected. Use the matching `remote.*` entity (`on` = connected) to decide whether to
  target it.
- `play_media` over RAOP returns only after the clip finishes — time follow-up clips from the trigger,
  not from the call.

### Zooz ZSE50 siren: custom sounds
- No over-the-air upload. Connect a Micro-USB **data** cable; the siren mounts as a small FAT16 drive
  (it plays nothing while on USB). Back the drive up first.
- Slots are **not** set by filename. Zooz says fw 1.20+ gives each tone a fixed index; on our fw 1.40
  units each new file appeared to take the lowest free slot (so a freed slot gets reused). Others report
  renumbering even after 1.20, so copy one file at a time in the order you want and treat slot numbers
  as unknown until you read them back from the siren entity's `available_tones`.
- macOS writes `._*` AppleDouble files onto FAT volumes and the siren indexes them as junk slots. Copy
  with `cp -X`, then run `dot_clean -m <volume>` once at the end. Files deleted in Finder go to
  `.Trashes` **on the siren** and are still indexed — delete them from the Dock Trash with
  "Delete Immediately" rather than "Empty Trash" (which empties the whole Mac trash).
- After unplugging USB, put it back on wall power, wait ~5 min for indexing, then **Re-interview** the
  node ("Refresh values" does not reload the tone list). If new slots still show `[empty track]`,
  re-interview again a few minutes later.
- Keep names ASCII and short — a 31-character name came back as an 8.3 alias (built-in names up to
  26 characters display fine), so ≤ 20 characters including `.mp3` is a safe margin. Zooz supports
  .mp3/.wav at 128 or 192 kbps, < 1 MB each, 50 tones max; mono 128 kbps MP3 level-matched to the
  other tracks worked well. Built-in tracks 1-8 are **voice** clips ("door open", "door closed", …) —
  don't use them for countdown or arming beeps.
- With param 1 = "play once", a long alarm sound must be re-sent in a loop (e.g. every 8 s for a 9 s
  track) until disarm.

### HomeKit Bridge
- Apple Home caches a security system's valid modes (Home / Away / Night / Off). Dropping a mode in HA
  doesn't remove its button — only `homekit.reset_accessory` (or removing and re-adding the accessory)
  does, and the accessory then comes back as new: restore its name, room, and every Apple Home scene and
  automation that used it.
- Deleting a YAML script leaves its entity-registry entry behind (it reappears as a `restored`,
  `unavailable` state after the next restart); an input_boolean does the same if HA restarts before
  `input_boolean.reload` runs (a reload removes the registry entry itself). If the domain is bridged and
  the entity isn't excluded, HomeKit publishes it as a dead "No Response" tile, and Apple Home won't let
  you delete a single bridged tile. Remove the entry with WebSocket `config/entity_registry/remove`,
  then reload HomeKit. If the tile still lingers, temporarily re-create the entity with the same
  entity_id (so the bridge re-attaches the same accessory id), reload, then delete it again and reload.

### Konnected garage door opener (GDOv2-S) and unattended closing
- `cover.close_cover` makes the firmware play its own pre-close warning (buzzer + LED flash, plus an
  external strobe if wired to STR; a full 5 s on current firmware, per 16 CFR 1211.14(f)(3)) before
  pulsing the relay. Never press the separate warning button first.
- It has no obstruction sensing: the opener's photo-eye reverses the door and HA just sees it come back
  `open`. `closed` means "left the ceiling range sensor", not "on the floor". App/HA commands report
  `opening` / `closing`; wall-button and remote operations jump straight between `open` and `closed`.
- A safe Away-only auto-close: a heads-up push with a "Keep open" action a minute before; consume a
  latch boolean **before** the first attempt (so a restart can't grant extra tries); cancel with
  `stop_cover` only while the door is still fully open (a stop while moving is another relay pulse);
  never retry once the door reached `closed` and came back up (a reversal and someone reopening look
  identical); re-arm only on a physical door operation: a direct `open`↔`closed` transition while no
  auto-close run is active, and not a closed→open within ~90 s of a close (a reversal looks exactly like
  that). 16 CFR 1211.14(f)(4)(iii)–(iv) allows one retry after a reversal, then requires renewed input
  from a wall button/remote/keypad; this design is stricter and allows none after a reversal.
- Add `delay_off` (e.g. 60 s) to any alarm sensor built from the cover so a reversal can't set off the
  alarm in an empty house — trade-off: a real reopen within that window of a close is not seen by the
  alarm.

### Alarm, keypads and chimes
- Once armed, let the entry countdown own the sirens and keypads. On a Ring Keypad G2, writing a mode
  indicator switches the pad's mode, and even a chime beep on a generic-sound indicator (e.g. 96, pk9)
  knocked pads out of the entry-delay countdown.
- Don't push YAML changes while the alarm is pending or triggered — an automation/script reload restarts
  every automation or script whose config changed, cancelling its in-flight run, so an edit to the
  countdown/announcement logic stops it part-way through.
- Ring Keypad G2: the battery is sealed (there is no true power cycle), and the pinhole un-pairs the pad
  (tap during exclusion) or factory-resets it (10 s hold). When a pad ignores writes, check its
  `*_ac_mains_disconnected` sensor first — in one case every write to an unplugged pad failed with
  zwave-js ZW1405 (S2 frame could not be decoded) until it was plugged back in.
- Bedtime auto-lock: only lock a door whose contact sensor says **closed** (a smart lock without its
  own door sensor will throw the bolt into an open door), wait for `locked`, and report what actually
  locked — a successful `lock.lock` call doesn't mean the bolt threw (a jam only appears later as the
  `jammed` state), and `continue_on_error` hides the commands that fail outright (e.g. dropped Thread
  commands).

### One "Night Mode" switch instead of clock windows
- Replace scattered `now().hour >= 22` / `time: after/before` checks with one `input_boolean.night_mode`,
  turned on by a bedtime routine (with a fixed-time backup) and off by a morning routine. Keypad
  profiles, chime volumes, switch-LED levels, reminders and a bedtime check all key off it, so a late
  night or a lie-in shifts everything at once. Keep security sounds (entry countdown, alarm) at full
  volume at night.

---

## Context7 — Always Use for HA Syntax

Context7 is connected as an MCP server. Use it proactively before writing any HA config to avoid deprecated syntax errors.

**Always use Context7 before writing:**
- Automation/script YAML (triggers, conditions, actions)
- Template entity definitions
- Integration-specific service calls (Z-Wave JS, Zigbee2MQTT, Reolink, Alarmo)

### How to query
```
# Step 1
resolve-library-id: "home-assistant"

# Step 2
query-docs: "your question here"
  library_id: /home-assistant/core
```

**Common queries to always run through Context7:**
- "parallel action syntax in automations"
- "template fan entity modern syntax"
- "zwave_js.set_value service parameters"
- "homekit filter include_domains syntax"
- "mqtt.publish service payload format"

Do not rely on training memory for HA YAML syntax — always verify via Context7 first.

---

## Skill Update Workflow

This skill lives at `{{SKILL_PATH}}/SKILL.md`.

At the **end of any HA work session**, update this file with new patterns and gotchas
discovered during the session — **never** real hosts, tokens or passwords (those stay in
`.secrets/connection.md`). Then repackage with the repo's script, which skips `.secrets/`,
`.secrets.example/` and `.bak` files and refuses to package if a token-shaped string
appears anywhere:

```bash
python3 '{{SKILL_PATH}}/../package.py'
```

It writes `ha-direct-access.skill` next to this folder. Claude Code installs (in
`~/.claude/skills/`) don't need packaging.

At the **start of any HA work session**, read this file first:
```python
# Use Desktop Commander read_file on {{SKILL_PATH}}/SKILL.md, then {{SKILL_PATH}}/.secrets/connection.md
```

---

## Notes

- `sshpass` usually isn't installed on macOS — use key-based `ssh` or paramiko
- `requests` may not be available — always use `urllib.request`
- Z2M friendly names are case-sensitive; ampersands must be exact (`Den Fan & Light Switch`)
- VZM31-SN `duration: 255` effects persist until cleared — always send `clear_effect` after testing
- SSH add-on may need a restart if connections are refused (e.g. `authorized_keys` not saved in the add-on config)
