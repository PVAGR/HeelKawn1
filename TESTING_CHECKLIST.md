# 🧪 HeelKawn Testing Checklist

**For:** Human tester (PVAGR)  
**Version:** v1.0 RC (Release Candidate)  
**Date:** May 6, 2026  

---

## 🎯 How to Use This Checklist

1. Open Godot 4.6.2
2. Open HeelKawn project
3. Run `scenes/main/Main.tscn`
4. Check each item below
5. **Paste any errors to AI** — AI will fix immediately

---

## ✅ Startup Tests

- [ ] Godot opens project without errors
- [ ] No red parse errors in Output panel
- [ ] Game runs at 60+ FPS (1x speed)
- [ ] No console warnings about missing nodes/scripts

**If errors:** Paste full error text to AI.

---

## ✅ UI Tests (New Systems)

### SurvivalHUD (Top-Left of Screen)
- [ ] Hunger bar visible (green/yellow/red based on value)
- [ ] Thirst bar visible
- [ ] Energy bar visible
- [ ] Temperature display (shows °C value)
- [ ] Health bar visible
- [ ] Status effects show when applicable (injuries, moodlets)

**Expected:** 4-5 bars stacked vertically, top-left corner

---

### PlayerInventory (Press `I` to Toggle)
- [ ] Inventory panel appears when pressing `I`
- [ ] Shows resource icons (🪵 Wood, 🪨 Stone, 🫐 Berries, etc.)
- [ ] Shows quantities (x5, x10, etc.)
- [ ] Closes when pressing `I` again

**Expected:** Grid of items with emoji icons

---

### PawnInfoPanel (Select a Pawn)
- [ ] Panel appears on right side when a HeelKawnian is selected
- [ ] Shows HeelKawnian name, age, profession
- [ ] Has tabs: ID, Needs, Social, Narrative, **Consciousness**
- [ ] Click "Consciousness" tab → Shows:
  - Self-Awareness level
  - Trauma bar (0-100)
  - Growth points
  - Recent Dreams section
  - Significant Memories section
  - Core Beliefs section

**Expected:** 5 tabs, Consciousness tab shows pawn psychology

---

### MemorialInscriptionUI (Click Memorial Tile)
- [ ] Click on memorial tile → Popup appears
- [ ] Shows memorial type (Grave Marker, Battle Monument, etc.)
- [ ] Shows inscription text
- [ ] Shows year (Year X.X)
- [ ] Lists associated HeelKawnian names
- [ ] "Read [Pawn]'s Story" buttons clickable
- [ ] "Close" button works

**If no memorials exist:**
- Spawn one via F10 → 47 → Check report prints
- Or wait for a HeelKawnian death → Memorial should auto-create

---

## ✅ F10 Debug Menu Tests

- [ ] Press F10 → Debug menu appears
- [ ] Scroll to "Pawns · specialization" section
- [ ] Find button: **"47 · Memorial System"**
- [ ] Click it → Check Output panel for report

**Expected Output:**
```
=== HEELKAWN MEMORIAL SYSTEM ===
Generated: [timestamp]
Game Tick: [number]

--- MEMORIAL STATISTICS ---
Total memorials: [number]
  grave_marker: [number]
  ...

--- SACRED GEOGRAPHY ---
Remembered tiles: [number]
Sacred tiles: [number]
Holy Ground tiles: [number]

=== END MEMORIAL SYSTEM REPORT ===
```

---

## ✅ Memorial System Tests

### Auto-Creation on Events
- [ ] Let a HeelKawnian die (starvation, enemy, etc.)
- [ ] Check death tile → Grave marker should appear
- [ ] Press F10 → 47 → Memorial count should increase by 1

### Sacred Geography
- [ ] Wait for multiple deaths at same location (battle)
- [ ] Tile should become "sacred" (3-4 memorials) or "holy ground" (5+)
- [ ] HeelKawnians crossing tile should slow down (reverence)

### Pilgrimage AI
- [ ] Select a HeelKawnian with family deaths
- [ ] Wait while HeelKawnian is IDLE
- [ ] HeelKawnian should occasionally pathfind to memorial tile
- [ ] On arrival: stands still briefly, then continues

---

## ✅ Job Claim Snapshot Runtime Verification

**Purpose:** Verify the indexed claim path (`get_indexed_candidate_snapshot` + `claim_from_snapshot`) is deterministic, does not regress into O(N) full scans, and produces sane claim telemetry.

### Claim latency and null claims
- [ ] Run at 1x for 2–3 minutes with an active settlement.
- [ ] Check `[JOB_DIAG]` output:
  - [ ] `claim_next_for` warnings (if any) are rare, not every tick
  - [ ] No sustained `> 2ms` claim latency warnings
  - [ ] `null_claim_with_open` does not grow rapidly while open jobs exist
- [ ] Run at 100x for 2–3 minutes.
  - [ ] No claim-latency death spiral
  - [ ] `claim_next_for` warnings do not dominate the log

### Job health snapshot (F10 WORK)
- [ ] Open F10 → WORK / job-health panel.
- [ ] Confirm the snapshot shows:
  - [ ] Non-negative `open` and `claimed` counts
  - [ ] `posted_lifetime`, `completed_lifetime`, `cancelled_lifetime`, `abandoned_lifetime` increasing plausibly
  - [ ] `null_claim_with_open` not exploding while jobs are available
  - [ ] `top_cancel_reason` is a real reason string, not `none` when cancels are occurring

### Index integrity
- [ ] Trigger the index integrity check (`_verify_index_integrity`) via the available debug/F10 path or a test hook.
- [ ] Confirm:
  - [ ] `valid: true`
  - [ ] No `Open job ... missing from _open_index_by_id` errors
  - [ ] No `index mismatch` errors
  - [ ] No duplicate stable job IDs across open+claimed

### Determinism spot-check
- [ ] With the same save/seed, run the same 60-second window twice at the same speed.
- [ ] Confirm:
  - [ ] Same set of jobs claimed (by job ID) in the same order where observable
  - [ ] No nondeterministic “race_condition” spam
  - [ ] No pawn repeatedly failing to claim while eligible jobs exist

---

## ✅ Phase B Systems Runtime Verification

### Matrix AI / development profiles
- [ ] Open F10 → `49 · HeelKawnians`.
- [ ] Confirm sampled pawns show:
  - [ ] Non-empty development profile (soul id, phase, drive, next need)
  - [ ] Matrix job pulls / rationale where applicable
  - [ ] No error spam from identity/manager lookups

### Settlement ambition chains
- [ ] Let a settlement run for several in-game days.
- [ ] Check `WorldMemory` / F10 observability for:
  - [ ] `chain_start`, `step_complete`, `step_retry`, `chain_complete` events
  - [ ] No permanent chain lock (chains eventually advance or clear)
  - [ ] No chain-step false positives on dense settlements

### Egregore norms and pressures
- [ ] Open ColonyHUD watch mode.
- [ ] Confirm:
  - [ ] `Egregore[...]` line renders without errors
  - [ ] Settlement cohesion and top pressures update over time
  - [ ] Norm emergence/fade events appear in `WorldMemory` when thresholds are crossed

### Preservation and learning
- [ ] Let pawns go idle with knowledge/teaching opportunities nearby.
- [ ] Confirm:
  - [ ] `matrix_preservation_action` events appear when applicable
  - [ ] `matrix_learning_seed` events appear when applicable
  - [ ] No unbounded job posting / queue amplification at 26x/50x/100x

---

## ✅ Performance Tests

### Frame Rate
- [ ] 1x speed: 60+ FPS
- [ ] 26x speed: 30+ FPS
- [ ] 100x speed: Playable (may drop to 20-30 FPS)

### Memory
- [ ] Run for 5 minutes (real time)
- [ ] No memory leak warnings
- [ ] FPS stays stable (no gradual degradation)

---

## ❌ Known Issues / Limitations

**None currently reported.** If you find issues, paste errors to AI.

---

## 📝 Error Reporting Format

**When you find an error, paste this format:**

```
ERROR FOUND:
[Copy full error text from Godot Output panel]

What I was doing:
[Testing SurvivalHUD / Clicking memorial / etc.]

Game Tick:
[If visible in F10 menu]
```

**AI will respond with:**
1. Fix explanation
2. Code changes
3. Instructions to retest

---

*Testing checklist v1.0 — May 6, 2026; runtime verification section added 2026-12-03.*
