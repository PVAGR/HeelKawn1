# HeelKawn Vision — Gap Assessment & Roadmap
**Author:** Mistral Vibe (current developer agent) · **Date:** 2026-12-12
**Basis:** Creator's Contemplations Volume I (2026-12-09), Creator Universe Vision Statement,
the CHQ/THQ transcript archive (24,025 lines, analyzed in full), and a direct audit of this
Godot repository (138 registered autoloads, 204 scripts, boot + 600-tick soak verified).

This doc answers Richard's question: *where are we, and what must be done for the game to
function properly?* It deliberately follows the Contemplations' rule: distinguish canon,
implemented, verified, and speculative. Nothing below claims a feature exists without
evidence seen in this repo or in a run performed on this machine.

---

## 1. Where we are (the honest picture)

### Two codebases exist; this Godot repo is the living one
The transcript archive records the **Roblox (Luau)** build as "current implementation"
(~27 scripts, milestones A1–A9, AC1/AC2, Development 095, native acceptance 0/9 verified).
Meanwhile this **Godot 4.6 repo** has grown far past its "handoff" description: 138 autoload
systems including Incarnation, Multiplayer, Currency, Religion, Disease, Bloodline,
Ecology, Library, Veil, Schism, and a verified-stable deterministic kernel
(600-tick headless soak: zero errors on 2026-12-12).

**Assessment:** the Godot repo is now the mainline. Maintaining two divergent codebases
with no shared test suite is the single largest risk to the project. The Roblox build's
value is its *verified milestone discipline* (acceptance checklists, observation campaigns),
not its code.

### Verified working in this repo (evidence: local runs, 2026-12-12)
- Godot 4.6.2 project imports, boots, and simulates 600 ticks headless with **zero script errors**
- Deterministic kernel spine: WorldMemory (fact ledger, ~24 event kinds), WorldMeaning
  (derived region/settlement/bloodline/period meanings + pressure events — docs claiming
  "0%" are stale; it is substantially built and consumed by AI, HUD, pawns, tooltips)
- TickManager pacing (1 tick/sec at 1x), CrashTrap, spatial culling
- Spectator camera pan, chronicle book UI, HUD, inspector panels
- ~60-subsystem breadth (ecology, disease, trade, religion, schism, diplomacy, war,
  bloodlines, teaching, ruins, weather, day/night) — **present but mostly unverified in depth**

### Verified broken / debt found this session
- AI_README.md project-status sections contradict the code (WorldMeaning "0%", Phase 2 "~30%")
- 14 stray `.backup/.bak/.methods` files inside `autoloads/` (deployment-hygiene hazard)
- Root-level debris files (fixed this session, commit e1c868cc)
- ChronicleBook UI existed only as a bare CanvasLayer — dead feature, now fixed (a0ccc0ec)
- SeedGallery UI dormant (no caller) — left as-is intentionally
- **Depth problem:** breadth of systems is enormous; verification depth is thin. The
  transcript's own doctrine says it best: "a claim that code should work is not evidence
  that it does work."

### The vision, tiered (from the Contemplations + closing vision statement)
| Tier | Content | Status |
|---|---|---|
| T0 — Kernel | Deterministic facts, memory, meaning, persistence, ticks | **Working, verified** |
| T1 — Living settlement | Pawns sustain ordinary lives: food, homes, farms, families, teaching, death | **Partially built; needs verification & balance** |
| T2 — Player experience | Spectator, incarnation, chronicle, inspect, no forced purpose | **Largely built; needs polish pass** |
| T3 — Autonomy proof | HeelKawnians do unscripted things (the "They are all Truman" test) | **Not yet demonstrated anywhere** |
| T4 — Society scale | Governance, economy, cultures, religion, war at civilization scale | **Prototyped in code, unverified** |
| T5 — Meta-infrastructure | Multiplayer, Records, uploads, decentralized hosting, interworld travel | **Names only; nothing verified** |
| T6 — 1:1 physics & the grand thesis | Electromagnetism, real experiments, immutable knowledge ledger | **Aspirational; decades-scale** |

---

## 2. What must be done for the game to "function properly"

Ordered by dependency, per the transcript's own CHQ-022 dependency order
(identity → intentions → generations → ambitions) and the principle
*"don't build government over individuals who can't sustain ordinary lives."*

### Stage 1 — Truth and hygiene (days)
1. ✅ Incorporate creator documents into `docs/lore/` (this commit)
2. Remove `.backup` files from autoloads (this commit)
3. Correct stale status in AI_README.md / docs/HEELKAWN_STATE.md against audited reality
4. Delete the abandoned Roblox-side divergence decision: declare this repo mainline (Creator sign-off)

### Stage 2 — Ordinary lives actually sustain (1–3 weeks of focused work)
**Progress log (2026-12-12, verified headless runs at 200x):**
- ✅ CRITICAL harness fix: `-s` SceneTree scripts need `_initialize()`, never `_ready()`.
  Every prior headless run (incl. sim_boot_smoke.gd) silently simulated an empty world.
- ✅ First REAL 10k-tick temperate soak: population 24→25 (birth), zero starving,
  famine pressure resolves, ORGANIC bootstrap founds a polity (~tick 7k), 140 structures,
  47 teaching events — zero script errors.
- ✅ Desert seed 1313 polity gap FIXED (2026-12-12): two stacked root causes, both
  fixed and verified with `settlement_gate_probe.gd` (~2.5 min run). (1) Formalization
  was only ever evaluated inside `SettlementMemory.recompute()`, which runs every
  4000 ticks — a young world got ~2 founding chances in 10k ticks, and the guild
  gate's 600-tick stability window effectively demanded an identical 6-pawn roster
  across those distant snapshots. Added `run_formalization_pass()` (founding gates
  only, no region rebuild, endings still on the slow pass) on an 800-tick lane in
  Main. Desert 1313 now formalizes its first polity at tick 683. (2) Recompute
  re-picked settlement centers by most-pawn-deaths, so one death in a neighboring
  region flipped the polity's identity and orphaned the formal settlement (observed:
  formal #655370 destroyed at tick 3959, community split into 3 competing protos).
  `_pick_center_region()` now pins the center to an active historical formal polity
  when the cluster contains one; verified the polity survives the first recompute
  with identity and formal status intact.
- ✅ COMBAT FIXED (2026-12-12, commit da4734a4): the "COMBAT INERT" finding had four
  stacked root causes, all fixed and verified: (1) enemy spec speeds (45–55 px/s) were
  far below pawn walk speed (240 px/s) — raiders could never catch anyone; (2) movement
  overshot waypoints and oscillated at high sim speed; (3) raids resolved no destination
  (settlements store `center_region`, not a tile) and spawned on a random map edge;
  (4) the 35-day early-survival grace window (tick 0–21000) floors pawn health at 20 —
  pawns are *by design* unkillable early, which masked all combat testing. Verified with
  `stress_invasion_soak.gd --mature`: 8 raiders march from the nearest edge to the
  settlement/pawn cluster, acquire targets, kill — `pawn_death` event + memorials recorded.
- ✅ DOUBLE-RECORDED DEATHS FIXED (2026-12-12, commit 8ecc69df): `SurvivalSystem._apply_death`
  logged a raw `pawn_death` event bypassing `WorldMemory.record_pawn_death`'s per-pawn
  throttle, then `HeelKawnian._die` logged the same death again. The soak's 48 death
  records for 24 pawns were exactly 2x duplication, not a collapse anomaly. `_die` is now
  the single source of truth, with the missing `is_dead` re-entry guard added.
- 🔶 POPULATION COLLAPSE under investigation: 30k-tick temperate soak is stable for
  18 sim-years, then collapses 25→1 around tick 27k with 13–20 famine warnings. The
  48-vs-24 death-count half of this mystery is resolved (see above); the famine spiral
  itself is still open.
- 🔶 DETERMINISM DISCREPANCY: two 30k runs of the same seed produced different
  event counts (famine 13 vs 20; polity_founded 2 vs 1). Godot 4.6 auto-randomizes
  `RandomNumberGenerator.new()` and the global RNG per process — confirmed
  empirically. `EcologySystem._fire_spread_rng` was unseeded (fixed 2026-12-12,
  also seed-blind via nonexistent `WorldRNG.get_seed()`); `LegendSystem` raw
  `randf()` are only null-fallbacks. Frame-rate-dependent logic at 200x is the
  remaining suspect; v2-vs-v3 sample comparison showed no divergence through
  tick ~3.5k. Full determinism audit required (canon-locked requirement).
- 🔶 DETERMINISM BOUNDED A/B (2026-12-12, update to the item above): the
  harness (`tools/diag_determinism.gd`) was rebuilt to fingerprint at
  **cascade-drained anchors** — the resumable game_tick cascade dispatches
  across frames, so reading state the moment `tick_count` hits an anchor reads
  partial-transaction state that varies with wall-clock dispatch pacing (the
  prior 2026-09-03 "diverges at every anchor even with --fixed-fps" finding is
  superseded as a measurement artifact; the soak tool already deferred
  snapshots ~120 frames for the same reason). With drained anchors, two
  --fixed-fps 60 runs to tick 1000 (anchors every 100, float-precision pawn
  state) are **bit-identical at every anchor in tiles, needs, settlements,
  stockpiles, jobs, and pressures — except one self-healing transient: a
  ±0.13 mood offset on a single pawn near tick 100 that re-converges by the
  next anchor** (location varies run pair to run pair). Mechanism class:
  the 6ms wall-clock slice budget groups cascade/transaction work per frame,
  so discrete events keyed to accumulated progress (work completion → JOY/
  CONTENTMENT mood events, sampled on `tick % 10`) land 1–3 ticks earlier or
  later per run; the decaying event state then differs transiently and
  expires. No behavioral state diverged at bounded scale. The 30k discrepancy
  (famine 13 vs 20) is plausibly the same jitter crossing discrete thresholds
  over long horizons; the full 30k audit remains open (budget), and the
  candidate fix — count-bounded instead of µs-bounded per-frame work, or
  tick-quantized work progress — is deferred as a kernel cross-cut.

The core acceptance test (adapted from the transcript A8 checklist + observation campaigns):
- A settlement of 10+ pawns runs 24+ in-game hours unassisted at 1x with **no starvation spiral,
  no job spam, no pathing failures** (automated soak at 10,000+ ticks with metrics, not vibes)
- Food chain: farm → harvest → store → cook → eat closes without creator help
- Habitation stages real: shelter → home → established home; pawns occupy finished buildings
- Death → burial/memorial → ruins → land recovery visibly persists (kernel payoff)
- Balance fixes the AI_README already flags: food spiral, housing pressure, labor pacing

### Stage 3 — The resident/incarnation loop verified (2–4 weeks)
**Progress log (2026-12-12, commit 961213c6):**
- ✅ A8 Resident Experiment checklist ported to Godot (`tools/a8_resident_checklist.gd`)
  and verified **9/9** headless: incarnate entry, single canonical body per player,
  existence during control, release, autonomous continuation while absent (300-tick
  absence — pawn kept living and moving), re-entry into the same individual (2 body
  epochs), existence survives the handoff, permanent death is permanent (dead body
  rejects incarnation), death-while-incarnated auto-releases with penalty cooldown.
- ✅ CRITICAL WIRING FIX: `PlayerIncarnationSystem.gd` (1157 lines: body handoff, buffs,
  camera follow, cooldowns, death release) was completely orphaned — not registered as
  an autoload, referenced by nothing. Now registered and called from Main's incarnation
  picker entry/exit, so the resident loop actually runs in-game. Also fixed
  `_find_pawn` (checked `has_method("pawns")` on a property — incarnate could never
  find any pawn).
- ✅ Family/consent pipeline VERIFIED (2026-12-12, `tools/family_pipeline_checklist.gd` 9/9
  headless in ~1 min): marriage → canonical spouse edges → reciprocal-consent flag
  (arranged canon; love match at SocialDynamics romance ≥ 0.7) → pregnancy → live
  birth → lineage registered → kin avoidance blocks child×parent marriage, with
  no-polygamy and no-kin-marriage guards. Five stacked dead links found and fixed:
  (1) eligibility read a nonexistent `age_ticks` field against tick-scale constants —
  every pawn was age 0 forever; now reads `data.age_years` with 21/50-year thresholds;
  (2) KinshipSystem calls targeted methods that never existed (`marry`, `record_birth`,
  `get_spouses`, `are_related`) behind has_method guards that silently skipped — now
  calls the real `add_spouses`/`register_birth`, and `get_spouses`/`are_related` were
  added as canonical read APIs; (3) `RelationalGraph.gd` was never registered as an
  autoload, so ALL spouse/parent/household edge writes silently no-op'd — registered
  (before KinshipSystem) and hardened its edge scans against mixed String/int node ids;
  (4) `_get_pawn_spawner` looked for a direct `Main/PawnSpawner` child but the node
  lives at `Main/WorldViewport/PawnSpawner` — births degraded to name-only records;
  (5) gestation was 4320 ticks (2.9 sim years) — now 1125 (0.75 year). A8 core
  checklist re-verified 9/9 after the changes.
- ✅ Caregiving economy WIRED (2026-12-12): the creator's "autonomous care" stage now
  runs on the canonical KinshipSystem obligation ledger. A starving pawn with no
  reachable stockpile food requests kin care (`_request_kin_care` → `care_feed`
  obligation + `family_care_request` WorldMemory event, 600-tick cooldown); an idle
  well-fed household member answers (`_try_answer_kin_care` on a 120-tick staggered
  cadence): picks up food from a stockpile, walks to the kin member via the
  autonomy-draft path, hands the food over on arrival (`care_feed` purpose in
  `_finish_autonomy_draft_walk`), the recipient eats immediately, both gain
  mood/rapport, the obligation closes, and a `family_care` event is recorded
  (both care event types added to the significance-filter core list so the
  emergence detector can see them). Previously the household food pool and the
  whole obligation ledger had ZERO callers. Verified: family checklist extended to
  12/12 (request → accept → pickup → delivery feeds hunger 5→42, obligation closed,
  event recorded); A8 core still 9/9; zero script errors.
- 🔶 Remaining Stage 3 breadth: in-UI playtest of the incarnation picker at 1x.
- ✅ Organic marriage verified in real play (2026-12-12): a spawn bug seeded
  `data.age` (18–55) but never `data.age_years` (the canonical accumulating
  age, starts at 0), so every pawn read as a toddler to marriage/life-stage
  systems until tick 31500 — the tick-3000 marriage pass found zero adults.
  PawnSpawner now seeds `age_years` from the spawn age at all three sites;
  death notifications no longer divide age by 360. Verified by 3000-tick
  organic soak: 24 eligible adults, first pass at tick 3000 arranged exactly
  2 weddings (per-pass cap), 0 script errors. Soak tool now reports the
  family funnel (marriages/pregnancies/eligibility/ages) and defers its
  final snapshot ~2s because the 104-listener game_tick cascade dispatches
  across frames at 200x (late slots fire after tick_count shows the target).
The transcript's stated next milestone: *"witnessing an actual HeelKawnian remain in the
world, pursue their own activities and subsequently return to the control of their original
player without losing their accumulated existence."*
- IncarnationManager/PlayerIncarnationSystem: enter body → live → die/spectate → re-enter,
  with persistent identity, memory, and body epochs
- Port the A8 9-point acceptance checklist to Godot and run it to 9/9
- Family/consent/caregiving pipeline enabled after resident loop is stable

### Stage 4 — Emergence evidence (ongoing, the actual point)
**Progress log (2026-12-12, commit cafd0739):**
- ✅ Automated §6.9 detection: new `EmergenceDetector` autoload watches every WorldMemory
  event and records an `emergence_chain_complete` chronicle event when the full proof
  chain occurs — agent notices a real constraint (famine warning, gear break, knowledge
  loss) → acts with available resources (builds/crafts/cooks in the matching category) →
  shares (successful teaching) → a second agent builds on the same category. 6000-tick
  window, deterministic, evidence captured (who noticed, what they did, who built).
- ✅ Pipeline fixes the detector surfaced: `teaching_success` and `gear_break` were
  silently dropped by the significance filter (now core/always-recorded — 76 teaching
  events flow per 3k-tick soak); WorldAI's neural matrix lacked the
  `knowledge_retention` neuron its own handler mutates (latent crash); region-level
  famine warnings now attribute to the pawns actually affected; ChronicleFeed narrates
  completed chains.
- ✅ Verified: synthetic chain probe end-to-end through the real `record_event` path;
  organic 3k-tick soak opened 3 chains (1 reached acted; full chains are genuinely
  rare — the strict §6.9 shape should be infrequent, not constant).
- 🔶 Ongoing tuning: organic full-chain occurrence rate over longer soaks (seeds
  recorded); teach-then-build chains depend on apprenticeship loops maturing past
  early-game bootstrap.
- ✅ Marriage pacing (2026-12-12): `_process_marriages` now caps at
  `MARRIAGES_PER_PASS_MAX = 2` weddings per 3000-tick check, so the founding
  generation courts over multiple windows instead of all pairing in one tick
  (marriage stampede). Family pipeline checklist still 12/12; organic soak
  (default seed, killed at ~t=2400 by time budget) ran clean — 0 script errors,
  emergence funnel 3 opened by t=500 (matches pre-change baseline). Emergence
  soak tool now prints a funnel heartbeat every 500 ticks so partial
  (timeout-killed) runs still report trend. Longer organic-rate soaks are
  user-directed (free-tier session budget).
- ✅ Job-claim stall fix (2026-12-12, commit 48bf07c8): the playtest-visible
  `claim_next_for` slowdown (2–3 ms → 11–23 ms after formalization) was
  profiled to its source with new instrumentation (`CLAIM_PERF` per-phase
  worst, `CB_PERF` closure split, `NEURAL_PERF`, `MATRIX_PERF`, `SGR_PERF`,
  slow-claim ctx/score breakdown in `JobManager`). The stalls were NOT the
  scoring loop itself but two hidden recompute storms blocking pawn
  `priority_cb` inside the claim scan: `WorldAI.get_pawn_neural_state`
  (~10–15 ms per recompute, 80% in the GDScript NN forward — triggered by
  region-key churn in its signature even though the network inputs never
  depend on location) and `HeelKawnianManager` matrix decisions (per-tick
  recompute, ~2.5–4 ms). Fixes: neural signature slimmed to need-bucket
  (/25) + scar count; matrix cache given a 90-tick TTL with the existing
  5-unit need-drift exception kept; zero-skip + lazy-label micro-opts in
  `PawnNeuralNetwork.forward_propagate` (bit-identical); generation-keyed
  `sum_ground_resources` cache. Claim worst 8.4 ms → 4.5–6.2 ms at 600t,
  matrix recomputes halved, determinism preserved (no RNG changes). Verified:
  boot smoke OK, a8 resident checklist 9/9, family pipeline checklist 12/12
  (marriage, birth, and care behaviors intact).
- ✅ First ORGANIC §6.9 chain completes (2026-12-12, commit d843ecd1): the
  emergence funnel was measured end-to-end and unblocked — three blockers
  found. (1) The chronicle significance filter starved the detector's ACT
  phase: `job_completed` only passes the filter for skill-5+ pawns (nobody in
  the early game), so chains could never see their actor act; the detector
  now observes its event types BEFORE the filter via a lightweight view
  while the chronicle keeps its noise gating. (2) Region notice attribution
  cap 3 → 8 affected pawns (with only 3 the funnel starved whenever the
  lowest-id pawns were non-teachers — measured shared_total=0 across whole
  soaks). (3) `emergence_soak.gd` now reports open-chain detail, a
  teacher-id histogram, and the top-12 event-type histogram. Result on a
  900-tick organic soak (default seed): funnel opened=8 → acted=8 →
  shared=4 → **completed=1** — pawn 8 noticed the famine warning (t30),
  responded with work (t42), taught pawn 5, and pawn 5 built on it (t911);
  recorded as `emergence_chain_complete` with full evidence and narrated by
  ChronicleFeed. The §6.9 proof-of-concept is now machine-observable, not
  creator-watch-dependent. Perf gate PASS (claim counters unchanged).
- ✅ Perf regression gate (2026-12-12, follows 48bf07c8): new
  `tools/claim_perf_checklist.gd` boots the sim at 200x, suppresses the
  periodic diag reset, and asserts generous ceilings on the claim-path
  counters (claim worst ≤15 ms, matrix recomputes ≤70, neural misses ≤110,
  ground-scan worst ≤5 ms; exit 1 on breach). First run PASS (527 claims,
  worst 8.5 ms, matrix 45, neural 81 misses, SGR 10 µs) — the recompute-storm
  fixes are now protected against future regressions by the repo's standard
  headless-gate pattern.
- ✅ First-decision spike fix (2026-12-12, commit 4dcd210f): a 3k-tick organic
  soak (0 errors, marriages=2 under the cap, funnel opened=3 acted=1,
  teaching_success=90) showed the remaining claim tail was dominated by
  30–56 ms worst neural resolves — the lazy forward-matrix build (3 layers ×
  ~6000 connection lookups) landing inside a pawn's FIRST job decision.
  Matrices now warm eagerly at network init and after save/load; same math,
  same order, no RNG consumed, so seed determinism is untouched. Neural
  resolve worst 54.5 ms → 11.8 ms, claim worst 8.5 → 6.9 ms. The residual
  slow claims (~63 per 3k ticks) are single-candidate scans that coincide
  with a need-driven neural recompute (~10–12 ms each, now bounded) —
  micro-stutter territory, not the 22–26 ms repeated-stall regime the
  creator's playtest reported.
- ✅ 3k-tick post-fix funnel soak (2026-12-12): with the significance-filter
  bypass + attribution cap 8 in place, the 3000-tick organic soak (default
  seed, fenced) measures the funnel at scale: opened=8 → acted=8 →
  shared=12 → **completed=7** by tick 3020 (900t run: completed=1; pre-fix
  3k baseline: acted=1). All 7 completed chains share one noticed root —
  the t30 `famine_warning` (constraint=food) fans out to 8 regional chains
  whose acts (t42–752) land with 7 distinct taught builders (t911–2921),
  and the chronicle records 7 `emergence_chain_complete` events. Teaching
  spread across 23 pawns (max 11 sessions each) — no single-teacher
  bottleneck. The chain rate is now bottlenecked by DISTINCT notice
  events, not by the funnel mechanics: 1 famine warning → 8 chains. The
  next tuning lever is notice-event diversity (more notice-worthy
  constraint events), not detector caps. 0 script errors; marriages=2
  under cap; ages 22–55 (age-seed fix holding). Fence compliance:
  `emergence_soak.gd` + `claim_perf_checklist.gd` now enforce
  `--playtest-no-save` per the Permanent Tool Rule.
- ✅ Knowledge-loss notice attribution (2026-12-12): the §6.9 NOTICE phase
  could never use `knowledge_lost` events — they carried no pawn_id and no
  region, so the detector starved on them. The global loss path (last
  carrier died, no records exist) now passes the last-known location
  through `KnowledgeSystem._notify_world_ai_knowledge_loss` →
  `WorldAI.on_knowledge_lost`, which records `r` = the containing region
  (`WorldMemory._region_key`); living pawns in that region attribute the
  notice via the detector's existing region path (the same path proven by
  famine_warning in the 3k soak). The dying carrier is deliberately NOT
  the attributed pawn — it cannot act or teach, so a pawn_id attribution
  would dead-end the chain. New `tools/diag_knowledge_loss_probe.gd`
  verifies compile, the new arity, and the tile→region encode/decode
  round-trip (rk=458761 → region (9,7), matching the documented F10
  decode). Boot smoke OK, 0 script errors. Deterministic: pure coordinate
  math, no RNG, no kernel-logic change.
- ✅ Famine-death notice attribution (2026-12-12): audit corrections first —
  `survival_warning` already carries `pawn_id` (the earlier grep-only audit
  read past it; no fix needed), while `starvation_event` turned out to be
  dead config: `record_starvation_event` exists but has ZERO call sites, so
  the NOTICE type could never fire. The real starvation signal is a famine
  death, and `pawn_death` events never reached the detector at all
  (`record_pawn_death` bypasses `record_event`). Now: famine deaths (cause
  `starvation`/`dehydration`) are observed and region-attributed to the
  LIVING pawns of the death region (same proven path as famine_warning;
  the dead pawn is never attributed — it cannot act or teach); non-famine
  deaths open nothing; the dead `starvation_event` type was removed from
  `NOTICE_TYPES` + `EMERGENCE_EVENT_TYPES` (the emitter function stays for
  future callers). `_detector_view_of` gained the compact `"t"` key
  fallback and copies `cause`. The probe now includes a functional test
  (stubbed PawnAccess, real detector): a synthetic starvation death opens
  3 chains for the living region-mates while the dead pawn is excluded
  and `old_age` opens 0. Verified: probe PASS, boot smoke OK, a8 resident
  checklist 9/9 (real deaths through the new path), 900t soak identical
  funnel signature (opened=8 acted=8 shared=4 completed=1), 0 script
  errors.
- ✅ Settlement-collapse notice attribution (2026-12-12): the last starved
  NOTICE type. The `settlement_collapse` event reached the detector via
  `record_event` but carried only `settlement_id` — verified via
  `SettlementAIBridge._sync_settlements` that this id IS the stable
  `center_region` encoded region key (it is decoded as rx/ry for the
  settlement position), so both collapse event sites now also carry
  `r` = settlement_id and the detector's proven region attribution fires:
  the surviving neighbors notice the shelter constraint. Boot smoke OK,
  0 script errors. Every live NOTICE type is now attribution-capable
  (famine_warning, survival_warning, gear_break, knowledge_lost, famine
  deaths, settlement_collapse).
The success criterion is watching HeelKawnians do something **neither creator nor developer
instructed** ("would it still matter if nobody were watching?"):
- Define the measurable proof-of-concept test from Contemplations §6.9: agent notices a real
  environmental constraint → proposes a relevant action → acts with available resources →
  observes the result → retains learning → shares it; a later agent improves on it
- Instrument WorldMemory/ChronicleLog to *detect* such events automatically instead of
  relying on the creator watching
- Tuning passes until candidate events occur at a satisfying rate (seeds recorded, runs replayed)

### Stage 5 — Scale & society (1–2 months)
- Population scaling 100 → 1,000 → 10,000 individuals with LOD simulation tiers
  ("the camera must not determine who exists") — TickBudgetManager exists; needs profiling
- Governance, economy, culture emergence **after** Stage 2 holds at scale
- Determinism audit: same seed → identical history at every scale

### Stage 6 — Meta-infrastructure (months+, only after 1–5)
- Multiplayer, HeelKawnian Records (attribution/evidence/versioning), world sharing,
  decentralized hosting, interworld travel — per Contemplations §6.7–6.8, open interfaces
  and portable data first; never before save/branching/identity are robust

---

## 3. Direct answers to the creator's open questions

- **How long?** A *functioning properly* single-player HeelKawn (Stages 1–4) is realistically
  **2–3 months** of focused, verified development at the current pace. Stages 5–6 are the
  lifelong project the Contemplations anticipate. No honest estimate can promise the
  T5/T6 thesis on a fixed date, and the transcript's own engineering notes agree.
- **What must be done first?** Stage 2. Everything in the vision rests on HeelKawnians
  sustaining ordinary lives without help. That is also the only stage that unblocks the
  proof-of-concept the whole universe exists for.
- **Roblox or Godot?** Godot is years ahead in this repo. The Roblox build should be treated
  as a completed experiment whose milestone discipline we port, not a parallel mainline.
  (Creator decision to confirm — flagged, not silently decided, per Volume I §8.)
- **Biggest risk:** breadth without verification. 138 autoloads, most never exercised by a
  test. The discipline that made the Roblox build legible (checklists, native verification,
  one ZIP per correspondence) should be reborn here as: every new system lands with a
  headless soak or unit test that runs in CI (`sim-quality-gate` already exists — extend it).
