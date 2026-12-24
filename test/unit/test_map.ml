(* Unit + QCheck2 property tests for bp3_map / Quest_map (quest-maps map.1). *)
open OUnit2

let predictor_map_json = {|
{
  "version": 1,
  "id": "2026-11-30-post-v050",
  "title": "Post-v0.5.0 Multi-Track Quest Chain",
  "tldr": "Four parallel tracks from foundation through micro-live ramp.",
  "context": "Track 0 lands shared strategy primitives before Tracks 2 and 3 fan out.",
  "refs": ["docs/CONCEPTS.md"],
  "status": "active",
  "overlap_files": ["README.md", "house/cmd/predictor/cli.ml"],
  "tracks": [
    {"id": "foundation", "title": "Track 0: Foundation", "context": "Core primitives"},
    {"id": "ops", "title": "Track 1: Ops", "context": "Mac mini & Discord"},
    {"id": "strategy", "title": "Track 2: Strategy", "context": "Feeds & pitch"},
    {"id": "traders", "title": "Track 3: Traders", "context": "Catalog & kill switch"},
    {"id": "live", "title": "Track 4: Live", "context": "Micro-live ramp"}
  ],
  "quests": [
    {
      "slug": "q-foundation",
      "label": "0.1",
      "track": "foundation",
      "summary": "Core strategy primitives",
      "depends_on": [],
      "owns": ["libs/strategies/position/", "libs/desk/spec.ml", "README.md"]
    },
    {
      "slug": "q-mini-manual",
      "label": "1.0",
      "track": "ops",
      "manual": true,
      "summary": "Physical NY Mac mini bring-up",
      "depends_on": [],
      "owns": ["house/MINI.md"]
    },
    {
      "slug": "q-ops-alerts",
      "label": "1.1",
      "track": "ops",
      "summary": "Discord alerts & supervisor deploy",
      "depends_on": [],
      "owns": ["libs/ui/discord/**", "house/cmd/alerts/**", "README.md"]
    },
    {
      "slug": "q-journal",
      "label": "2.2",
      "track": "strategy",
      "summary": "Mine manual fills into desk candidates",
      "depends_on": [],
      "owns": ["libs/journal/analyze.ml", "house/cmd/retro/"]
    },
    {
      "slug": "q-data-packs",
      "label": "2.1",
      "track": "strategy",
      "summary": "Historical & live data feeds",
      "depends_on": ["q-foundation"],
      "owns": ["libs/feeds/**", "house/cmd/feeds/**"]
    },
    {
      "slug": "q-traders",
      "label": "3.1",
      "track": "traders",
      "summary": "Trader catalog",
      "depends_on": ["q-foundation"],
      "owns": ["libs/strategies/trade/**"]
    },
    {
      "slug": "q-kill-switch",
      "label": "3.2",
      "track": "traders",
      "summary": "Drawdown kill switch",
      "depends_on": ["q-foundation", "q-courier-ext"],
      "owns": ["libs/courier/**", "house/control/**"]
    },
    {
      "slug": "q-prompt-strategy",
      "label": "2.3",
      "track": "strategy",
      "summary": "Prompt to strategy workbench",
      "depends_on": ["q-foundation", "q-data-packs", "q-traders"],
      "owns": ["libs/strategies/predict/**", "docs/hypotheses/**"]
    },
    {
      "slug": "q-backup-ssd",
      "label": "1.2",
      "track": "ops",
      "summary": "Backup prune SSD",
      "depends_on": ["q-ops-alerts"],
      "owns": [],
      "icebox": ["docs/icebox/2026-11-24-backup-prune-ssd.md"],
      "trigger": "past/feeds/ > 10GB"
    },
    {
      "slug": "q-tiny-live",
      "label": "4.0",
      "track": "live",
      "summary": "Micro-live ramp",
      "depends_on": ["q-prompt-strategy", "q-kill-switch"],
      "owns": [],
      "icebox": ["docs/icebox/2026-11-24-tiny-live-ramp.md"],
      "trigger": "KEEP + Tier-2 + owner go"
    }
  ]
}
|}

let must_parse s =
  match Quest_map.parse_string s with
  | Ok spec -> spec
  | Error errs -> assert_failure ("unexpected parse error: " ^ String.concat "; " errs)

let contains_sub ~sub s =
  let n = String.length s and m = String.length sub in
  if m = 0 then true
  else
    let rec go i =
      if i + m > n then false
      else if String.sub s i m = sub then true
      else go (i + 1) in
    go 0

let case_parse_valid_and_statuses _ =
  let spec = must_parse predictor_map_json in
  assert_equal 1 spec.version;
  assert_equal "2026-11-30-post-v050" spec.id;
  assert_equal Quest_map.Map_active spec.status;
  assert_equal 5 (List.length spec.tracks);
  assert_equal 10 (List.length spec.quests);
  let manual_q = List.find (fun q -> q.Quest_map.q_slug = "q-mini-manual") spec.quests in
  assert_bool "manual flag parsed" manual_q.q_manual;
  List.iter (fun (st_str, st) ->
    assert_equal (Some st) (Quest_map.map_status_of_string st_str);
    assert_equal st_str (Quest_map.map_status_to_string st))
    [ ("proposed", Quest_map.Map_proposed); ("active", Quest_map.Map_active);
      ("landed", Quest_map.Map_landed); ("canceled", Quest_map.Map_canceled) ];
  assert_equal None (Quest_map.map_status_of_string "archived")

let case_parse_invalid_and_reserved _ =
  let bad_version = {|{"version":2,"id":"m","title":"t","tldr":"x","context":"c","status":"active","tracks":[{"id":"a","title":"A"}],"quests":[]}|} in
  (match Quest_map.parse_string bad_version with
   | Error errs -> assert_bool "version err" (List.exists (contains_sub ~sub:"version") errs)
   | Ok _ -> assert_failure "expected version error");
  let bad_self_dep = {|{"version":1,"id":"m","title":"t","tldr":"x","context":"c","status":"active","tracks":[{"id":"a","title":"A"}],"quests":[{"slug":"q1","track":"a","summary":"s","depends_on":["q1"]}]}|} in
  (match Quest_map.parse_string bad_self_dep with
   | Error errs -> assert_bool "self-dep err" (List.exists (contains_sub ~sub:"depend on itself") errs)
   | Ok _ -> assert_failure "expected self-dep error");
  let dup_slug = {|{"version":1,"id":"m","title":"t","tldr":"x","context":"c","status":"active","tracks":[{"id":"a","title":"A"}],"quests":[{"slug":"q1","track":"a","summary":"s"},{"slug":"q1","track":"a","summary":"s2"}]}|} in
  (match Quest_map.parse_string dup_slug with
   | Error errs -> assert_bool "dup slug err" (List.exists (contains_sub ~sub:"duplicate quest slug") errs)
   | Ok _ -> assert_failure "expected dup slug error");
  let reserved_id = {|{"version":1,"id":"wave","title":"t","tldr":"x","context":"c","status":"active","tracks":[{"id":"a","title":"A"}],"quests":[]}|} in
  (match Quest_map.parse_string reserved_id with
   | Error errs -> assert_bool "reserved verb id rejected" (List.exists (contains_sub ~sub:"reserved slug") errs)
   | Ok _ -> assert_failure "expected reserved slug error for id=wave");
  let reserved_q = {|{"version":1,"id":"m","title":"t","tldr":"x","context":"c","status":"active","tracks":[{"id":"a","title":"A"}],"quests":[{"slug":"ls","track":"a","summary":"s"}]}|} in
  (match Quest_map.parse_string reserved_q with
   | Error errs -> assert_bool "reserved verb quest slug rejected" (List.exists (contains_sub ~sub:"reserved slug") errs)
   | Ok _ -> assert_failure "expected reserved slug error for quest=ls");
  let bad_status = {|{"version":1,"id":"m","title":"t","tldr":"x","context":"c","status":"archived","tracks":[{"id":"a","title":"A"}],"quests":[]}|} in
  (match Quest_map.parse_string bad_status with
   | Error _ -> ()
   | Ok _ -> assert_failure "expected invalid status error for archived");
  let brace_owns = {|{"version":1,"id":"m","title":"t","tldr":"x","context":"c","status":"active","tracks":[{"id":"a","title":"A"}],"quests":[{"slug":"q1","track":"a","summary":"s","owns":["libs/{a,b}/**"]}]}|} in
  (match Quest_map.parse_string brace_owns with
   | Error errs -> assert_bool "brace owns err" (List.exists (contains_sub ~sub:"brace expansion") errs)
   | Ok _ -> assert_failure "expected brace expansion error in owns");
  let brace_overlap = {|{"version":1,"id":"m","title":"t","tldr":"x","context":"c","status":"active","overlap_files":["docs/{a,b}.md"],"tracks":[{"id":"a","title":"A"}],"quests":[]}|} in
  (match Quest_map.parse_string brace_overlap with
   | Error errs -> assert_bool "brace overlap err" (List.exists (contains_sub ~sub:"brace expansion") errs)
   | Ok _ -> assert_failure "expected brace expansion error in overlap_files")

let case_rewrite_map_status_json _ =
  match Quest_map.rewrite_map_status_json ~new_status:Quest_map.Map_landed predictor_map_json with
  | Error msg -> assert_failure ("rewrite failed: " ^ msg)
  | Ok updated ->
      let spec = must_parse updated in
      assert_equal Quest_map.Map_landed spec.status;
      assert_equal "2026-11-30-post-v050" spec.id;
      assert_equal 10 (List.length spec.quests);
      assert_equal [ "README.md"; "house/cmd/predictor/cli.ml" ] spec.overlap_files

let case_predictor_waves_and_lifecycle _ =
  let spec = must_parse predictor_map_json in
  let all_proposed =
    [ ("q-foundation", Quest_map.Proposed);
      ("q-mini-manual", Quest_map.Proposed);
      ("q-ops-alerts", Quest_map.Proposed);
      ("q-journal", Quest_map.Proposed);
      ("q-data-packs", Quest_map.Proposed);
      ("q-traders", Quest_map.Proposed);
      ("q-kill-switch", Quest_map.Proposed);
      ("q-prompt-strategy", Quest_map.Proposed);
      ("q-backup-ssd", Quest_map.Icebox);
      ("q-tiny-live", Quest_map.Icebox) ] in
  let base_facts = {
    Quest_map.empty_facts with
    lf_quest_states = all_proposed;
    lf_external_states = [ ("q-courier-ext", Dep_ref.Resolved Quest_map.Landed) ];
    lf_map_branch = Some "map/2026-11-30-post-v050";
  } in
  let ev = Quest_map.evaluate spec base_facts in
  assert_equal
    [ [ "q-foundation"; "q-journal"; "q-mini-manual"; "q-ops-alerts" ];
      [ "q-data-packs"; "q-kill-switch"; "q-traders" ];
      [ "q-prompt-strategy" ] ]
    ev.ev_waves;
  assert_equal [ "q-foundation"; "q-journal"; "q-mini-manual"; "q-ops-alerts" ] ev.ev_ready;
  assert_equal 2 (List.length ev.ev_icebox);

  let ck = Quest_map.check spec base_facts in
  assert_bool "check ok (README.md suppressed by overlap_files)" ck.ck_ok;
  assert_equal [] ck.ck_errors;

  let wp = Quest_map.wave_plan spec base_facts in
  assert_bool "wave_plan ok" wp.wp_ok;
  assert_equal [ "q-foundation"; "q-journal"; "q-ops-alerts" ]
    (List.map (fun it -> it.Quest_map.wl_slug) wp.wp_launchable);
  assert_equal [ "q-mini-manual" ]
    (List.map (fun it -> it.Quest_map.wl_slug) wp.wp_manual_ready);
  assert_equal
    "bp3 harness desk prepare --quest q-foundation --base map/2026-11-30-post-v050"
    (List.hd wp.wp_launchable).wl_desk_cmd;
  assert_equal [ "q-data-packs"; "q-kill-switch"; "q-traders" ] wp.wp_next_wave_preview;

  let f_rtp = {
    base_facts with
    lf_quest_states =
      ("q-foundation", Quest_map.Ready_to_promote)
      :: List.remove_assoc "q-foundation" all_proposed;
  } in
  let ev_rtp = Quest_map.evaluate spec f_rtp in
  assert_equal [ "q-foundation" ] ev_rtp.ev_ready_to_promote;
  assert_bool "q-foundation stays in wave 1 while ready_to_promote"
    (List.mem "q-foundation" (List.hd ev_rtp.ev_waves));
  assert_bool "q-data-packs held in wave 2"
    (not (List.mem "q-data-packs" ev_rtp.ev_ready));
  let wp_rtp = Quest_map.wave_plan spec f_rtp in
  assert_equal [ "q-foundation" ] wp_rtp.wp_waiting_promotion;

  let f_lim = {
    base_facts with
    lf_quest_states =
      ("q-foundation", Quest_map.Landed_in_map)
      :: List.remove_assoc "q-foundation" all_proposed;
  } in
  let ev_lim = Quest_map.evaluate spec f_lim in
  assert_equal [ "q-foundation" ] ev_lim.ev_landed_in_map;
  assert_equal
    [ "q-data-packs"; "q-journal"; "q-kill-switch"; "q-mini-manual"; "q-ops-alerts"; "q-traders" ]
    ev_lim.ev_ready;
  let wp_lim = Quest_map.wave_plan spec f_lim in
  assert_equal [ "q-foundation" ] wp_lim.wp_landed_in_map;

  let f_blk = {
    base_facts with
    lf_quest_states =
      ("q-foundation", Quest_map.Blocked)
      :: List.remove_assoc "q-foundation" all_proposed;
  } in
  let ev_blk = Quest_map.evaluate spec f_blk in
  assert_equal
    [ ("q-foundation", [ "q-data-packs"; "q-kill-switch"; "q-prompt-strategy"; "q-traders" ]) ]
    ev_blk.ev_starved;
  let wp_blk = Quest_map.wave_plan spec f_blk in
  assert_bool "wave_plan ok when blocked" wp_blk.wp_ok;
  assert_bool "wave_plan includes Blocked Wave-1 quest in wp_in_flight"
    (List.mem "q-foundation" wp_blk.wp_in_flight);

  (* Diamond DAG: starved dependents deduplicated + Planned in wp_needs_framing + W_DEPENDENCY_CANCELED *)
  let diamond_json = {|
  {
    "version": 1,
    "id": "diam",
    "title": "Diamond",
    "tldr": "t",
    "context": "c",
    "status": "active",
    "tracks": [{"id": "t1", "title": "T1"}],
    "quests": [
      {"slug": "qb", "track": "t1", "summary": "root", "owns": ["a/**"]},
      {"slug": "qc1", "track": "t1", "summary": "l", "depends_on": ["qb"], "owns": ["b/**"]},
      {"slug": "qc2", "track": "t1", "summary": "r", "depends_on": ["qb"], "owns": ["c/**"]},
      {"slug": "qd", "track": "t1", "summary": "join", "depends_on": ["qc1", "qc2"], "owns": ["d/**"]},
      {"slug": "qp", "track": "t1", "summary": "planned", "owns": ["e/**"]},
      {"slug": "qcan", "track": "t1", "summary": "canceled", "owns": ["f/**"]},
      {"slug": "qdep", "track": "t1", "summary": "depends on canceled", "depends_on": ["qcan"], "owns": ["g/**"]}
    ]
  }|} in
  let dspec = must_parse diamond_json in
  let dfacts = {
    Quest_map.empty_facts with
    lf_quest_states = [
      ("qb", Quest_map.Blocked); ("qc1", Quest_map.Proposed); ("qc2", Quest_map.Proposed);
      ("qd", Quest_map.Proposed); ("qp", Quest_map.Planned);
      ("qcan", Quest_map.Canceled); ("qdep", Quest_map.Proposed);
    ];
  } in
  let dev = Quest_map.evaluate dspec dfacts in
  assert_equal [ ("qb", [ "qc1"; "qc2"; "qd" ]) ] dev.ev_starved;
  let dck = Quest_map.check dspec dfacts in
  assert_bool "W_DEPENDENCY_CANCELED emitted"
    (List.exists (fun w -> w.Quest_map.d_code = "W_DEPENDENCY_CANCELED") dck.ck_warnings);
  let dwp = Quest_map.wave_plan dspec dfacts in
  assert_equal [ "qb" ] dwp.wp_in_flight;
  assert_equal [ "qp" ] dwp.wp_needs_framing

let case_globs_and_overlap_files _ =
  assert_bool "dir prefix overlaps file" (Quest_map.globs_overlap "src/map/" "src/map/quest_map.ml");
  assert_bool "disjoint dirs" (not (Quest_map.globs_overlap "src/map/**" "src/warden/**"));
  assert_bool "single-seg wildcard vs file" (Quest_map.globs_overlap "src/quest/*.ml" "src/quest/main.ml");
  assert_bool "single-seg wildcard does not cross /"
    (not (Quest_map.globs_overlap "src/quest/*.ml" "src/quest/sub/main.ml"));
  assert_bool "crossed wildcards overlap" (Quest_map.globs_overlap "src/quest/*_tx.ml" "src/quest/pi_*.ml");
  assert_bool "disjoint suffixes do not overlap"
    (not (Quest_map.globs_overlap "src/quest/*_a.ml" "src/quest/*_b.ml"));
  assert_bool "doublestar zero segments" (Quest_map.globs_overlap "a/**/b.ml" "a/b.ml");
  assert_bool "doublestar many segments" (Quest_map.globs_overlap "a/**/b.ml" "a/x/y/b.ml");
  assert_bool "overlap_files concrete file suppressed"
    (Quest_map.is_overlap_file ~overlap_files:[ "README.md"; "house/cmd/predictor/*.ml" ] "house/cmd/predictor/cli.ml");
  assert_bool "overlap_files never silences broad doublestar"
    (not (Quest_map.is_overlap_file ~overlap_files:[ "README.md" ] "**"))

let case_check_overlap_and_cycle_and_warnings _ =
  let overlap_json = {|
  {
    "version": 1,
    "id": "ov",
    "title": "Overlap test",
    "tldr": "t",
    "context": "c",
    "status": "active",
    "overlap_files": ["README.md"],
    "tracks": [{"id": "t1", "title": "T1"}],
    "quests": [
      {"slug": "qa", "track": "t1", "summary": "a", "owns": ["src/core/**", "README.md"]},
      {"slug": "qb", "track": "t1", "summary": "b", "owns": ["src/core/types.ml", "README.md"]},
      {"slug": "qc", "track": "t1", "summary": "c", "owns": []}
    ]
  }|} in
  let spec = must_parse overlap_json in
  let facts = {
    Quest_map.empty_facts with
    lf_quest_states = [ ("qa", Proposed); ("qb", Proposed); ("qc", Proposed) ];
  } in
  let ck = Quest_map.check spec facts in
  assert_bool "overlap fails check" (not ck.ck_ok);
  assert_equal 1 (List.length ck.ck_errors);
  assert_equal "E_OWNS_OVERLAP" (List.hd ck.ck_errors).d_code;
  assert_bool "W_EMPTY_OWNS emitted for qc"
    (List.exists (fun w -> w.Quest_map.d_code = "W_EMPTY_OWNS") ck.ck_warnings);
  let wp = Quest_map.wave_plan spec facts in
  assert_bool "wave_plan blocks on E_OWNS_OVERLAP" (not wp.wp_ok);

  let cyc_json = {|
  {
    "version": 1,
    "id": "cyc",
    "title": "Cycle test",
    "tldr": "t",
    "context": "c",
    "status": "active",
    "tracks": [{"id": "t1", "title": "T1"}],
    "quests": [
      {"slug": "qa", "track": "t1", "summary": "a", "depends_on": ["qb"]},
      {"slug": "qb", "track": "t1", "summary": "b", "depends_on": ["qa"]}
    ]
  }|} in
  let ck_cyc = Quest_map.check (must_parse cyc_json) Quest_map.empty_facts in
  assert_bool "cycle fails" (not ck_cyc.ck_ok);
  assert_bool "E_CYCLE code" (List.exists (fun e -> e.Quest_map.d_code = "E_CYCLE") ck_cyc.ck_errors);

  let bad_refs = {|
  {
    "version": 1,
    "id": "br",
    "title": "Bad refs",
    "tldr": "t",
    "context": "c",
    "status": "active",
    "tracks": [{"id": "t1", "title": "T1"}],
    "quests": [
      {"slug": "qa", "track": "missing-track", "summary": "a", "depends_on": ["ghost"]},
      {"slug": "qb", "track": "t1", "summary": "b", "icebox": ["docs/icebox/gone.md"]}
    ]
  }|} in
  let ck_ref = Quest_map.check (must_parse bad_refs)
    { Quest_map.empty_facts with
      lf_missing_icebox = [ ("qb", [ "docs/icebox/gone.md" ]) ];
      lf_promoted_icebox = [ ("qb", [ "docs/icebox/gone.md" ]) ] } in
  assert_bool "E_UNKNOWN_TRACK" (List.exists (fun e -> e.Quest_map.d_code = "E_UNKNOWN_TRACK") ck_ref.ck_errors);
  assert_bool "E_UNKNOWN_DEP" (List.exists (fun e -> e.Quest_map.d_code = "E_UNKNOWN_DEP") ck_ref.ck_errors);
  assert_bool "E_MISSING_ICEBOX" (List.exists (fun e -> e.Quest_map.d_code = "E_MISSING_ICEBOX") ck_ref.ck_errors);
  assert_bool "W_ICEBOX_PROMOTED" (List.exists (fun w -> w.Quest_map.d_code = "W_ICEBOX_PROMOTED") ck_ref.ck_warnings)

let case_renderers _ =
  let spec = must_parse predictor_map_json in
  let facts = {
    Quest_map.empty_facts with
    lf_quest_states = [
      ("q-foundation", Quest_map.Active);
      ("q-mini-manual", Quest_map.Proposed);
      ("q-ops-alerts", Quest_map.Proposed);
      ("q-journal", Quest_map.Proposed);
      ("q-data-packs", Quest_map.Proposed);
      ("q-traders", Quest_map.Proposed);
      ("q-kill-switch", Quest_map.Proposed);
      ("q-prompt-strategy", Quest_map.Proposed);
      ("q-backup-ssd", Quest_map.Icebox);
      ("q-tiny-live", Quest_map.Icebox);
    ];
    lf_external_states = [ ("q-courier-ext", Dep_ref.Resolved Quest_map.Landed) ];
    lf_map_branch = Some "map/2026-11-30-post-v050";
  } in
  let ev = Quest_map.evaluate spec facts in
  let ascii = Quest_map.render_ascii ~generated_at:"2026-11-30T18:00:00Z" ev in
  assert_bool "ascii header" (contains_sub ~sub:"map 2026-11-30-post-v050 diagram" ascii);
  assert_bool "ascii track" (contains_sub ~sub:"[foundation] Track 0: Foundation" ascii);
  assert_bool "ascii wave 1" (contains_sub ~sub:"wave 1:" ascii);
  assert_bool "ascii icebox trigger" (contains_sub ~sub:"past/feeds/ > 10GB" ascii);
  let mmd = Quest_map.render_mermaid ~generated_at:"2026-11-30T18:00:00Z" ev in
  assert_bool "mermaid graph LR" (contains_sub ~sub:"graph LR" mmd);
  assert_bool "mermaid subgraph" (contains_sub ~sub:"subgraph track_foundation" mmd);
  assert_bool "mermaid dep edge" (contains_sub ~sub:"q_foundation -->|dep| q_data_packs" mmd);
  let tbl = Quest_map.render_table_rollup ev in
  assert_bool "table header" (contains_sub ~sub:"track" tbl);
  assert_bool "table omits shared_context when absent" (not (contains_sub ~sub:"shared_context:" tbl));
  assert_bool "ascii omits shared_diagrams when absent" (not (contains_sub ~sub:"shared_diagrams:" ascii));
  assert_bool "mermaid omits shared_diagram comments when absent" (not (contains_sub ~sub:"shared_diagram" mmd));
  let rj = Quest_map.rollup_json ~path:"docs/maps/2026-11-30-post-v050/map.json" ev (Quest_map.check spec facts) in
  assert_equal `Null Yojson.Safe.Util.(rj |> member "map" |> member "shared_context");
  assert_equal (`List []) (Quest_map.shared_diagrams_json spec);
  let wp_tbl = Quest_map.render_table_wave (Quest_map.wave_plan spec facts) in
  assert_bool "wave table launchable" (contains_sub ~sub:"launchable" wp_tbl)

let shared_context_map_json = {|
{
  "version": 1,
  "id": "sc-demo",
  "title": "Shared Context Demo",
  "tldr": "Tests first-class shared_context.",
  "context": "Cross-track contracts.",
  "refs": ["CONSTRAINTS.md"],
  "status": "active",
  "shared_context": {
    "prose": "Lifecycle: alpha. Pure OSI pipelines over *_ports.",
    "diagrams": [
      {
        "title": "Unified OSI-Stack Layered Pipeline",
        "format": "ascii",
        "lines": [
          "Layer 3: Pure Domain Core",
          "               ^",
          "",
          "  Layer 2: Typed Port Edge",
          "               v",
          "Layer 1: Thin Edge I/O"
        ]
      },
      {
        "title": "Track Flow",
        "format": "mermaid",
        "lines": [
          "graph TD",
          "  A[Foundation] --> B[Factory]"
        ]
      }
    ],
    "metadata": {
      "lifecycle": "alpha",
      "max_workers": 4,
      "pipelines": [
        {"track": "0.1", "module": "Desk.Fsm_stepper.Pipeline"},
        {"track": "2.1", "module": "Feeds_ingest.Pipeline"}
      ],
      "datasets": [
        {"address": "crypto/coinbase/bars_1h", "owner": "2.1"}
      ],
      "limits": {"max_overlap": 10, "strict": true}
    }
  },
  "tracks": [{"id": "core", "title": "Core"}],
  "quests": [
    {"slug": "q1", "label": "0.1", "track": "core", "summary": "Base", "owns": ["src/**"]}
  ]
}
|}

let case_shared_context_valid_and_renderers _ =
  let spec = must_parse shared_context_map_json in
  (match spec.shared_context with
   | None -> assert_failure "expected Some shared_context"
   | Some sc ->
       assert_equal "Lifecycle: alpha. Pure OSI pipelines over *_ports." sc.sc_prose;
       assert_equal 2 (List.length sc.sc_diagrams);
       let d0 = List.hd sc.sc_diagrams in
       assert_equal "Unified OSI-Stack Layered Pipeline" d0.md_title;
       assert_equal Quest_map.Diagram_ascii d0.md_format;
       (* Leading indentation and blank separator lines MUST survive verbatim. *)
       assert_equal
         [ "Layer 3: Pure Domain Core"; "               ^"; "";
           "  Layer 2: Typed Port Edge"; "               v"; "Layer 1: Thin Edge I/O" ]
         d0.md_lines;
       let d1 = List.nth sc.sc_diagrams 1 in
       assert_equal Quest_map.Diagram_mermaid d1.md_format;
       assert_equal 5 (List.length sc.sc_metadata));

  let facts = {
    Quest_map.empty_facts with
    lf_quest_states = [ ("q1", Quest_map.Proposed) ];
  } in
  let ev = Quest_map.evaluate spec facts in
  let ck = Quest_map.check spec facts in
  assert_bool "shared_context map check ok" ck.ck_ok;

  (* JSON rollup preserves shared_context verbatim *)
  let rj = Quest_map.rollup_json ~path:"docs/maps/sc-demo/map.json" ev ck in
  let orig_sc = Yojson.Safe.Util.(Yojson.Safe.from_string shared_context_map_json |> member "shared_context") in
  let got_sc = Yojson.Safe.Util.(rj |> member "map" |> member "shared_context") in
  assert_bool "rollup shared_context exact JSON match" (Yojson.Safe.equal orig_sc got_sc);
  let sds = Quest_map.shared_diagrams_json spec in
  assert_bool "shared_diagrams_json matches diagrams"
    (Yojson.Safe.equal (Yojson.Safe.Util.member "diagrams" orig_sc) sds);

  (* Table renderer includes prose, verbatim indented diagram lines, and 1-line metadata summaries *)
  let tbl = Quest_map.render_table_rollup ev in
  assert_bool "table has shared_context:" (contains_sub ~sub:"shared_context:\n" tbl);
  assert_bool "table has prose" (contains_sub ~sub:"  prose: Lifecycle: alpha." tbl);
  assert_bool "table has ascii header" (contains_sub ~sub:"    [ascii] Unified OSI-Stack Layered Pipeline\n" tbl);
  assert_bool "table preserves diagram indentation" (contains_sub ~sub:"        Layer 2: Typed Port Edge\n" tbl);
  assert_bool "table preserves blank separator line" (contains_sub ~sub:"               ^\n\n        Layer 2" tbl);
  assert_bool "table summarizes scalar metadata" (contains_sub ~sub:"    lifecycle: \"alpha\"\n" tbl);
  assert_bool "table summarizes int metadata" (contains_sub ~sub:"    max_workers: 4\n" tbl);
  assert_bool "table summarizes array metadata" (contains_sub ~sub:"    pipelines: [2 items]\n" tbl);
  assert_bool "table summarizes 1-item array" (contains_sub ~sub:"    datasets: [1 items]\n" tbl);
  assert_bool "table summarizes object metadata" (contains_sub ~sub:"    limits: {2 keys}\n" tbl);

  (* ASCII diagram appends shared_diagrams section *)
  let ascii = Quest_map.render_ascii ~generated_at:"2026-12-02T12:00:00Z" ev in
  assert_bool "ascii has shared_diagrams:" (contains_sub ~sub:"shared_diagrams:\n" ascii);
  assert_bool "ascii has indented line" (contains_sub ~sub:"      Layer 2: Typed Port Edge\n" ascii);

  (* Mermaid diagram emits safe %% comments only (no raw ASCII / nested graph TD) *)
  let mmd = Quest_map.render_mermaid ~generated_at:"2026-12-02T12:00:00Z" ev in
  assert_bool "mermaid has ascii diagram comment"
    (contains_sub ~sub:"  %% shared_diagram [ascii]: Unified OSI-Stack Layered Pipeline\n" mmd);
  assert_bool "mermaid has mermaid diagram comment"
    (contains_sub ~sub:"  %% shared_diagram [mermaid]: Track Flow\n" mmd);
  assert_bool "mermaid does not embed raw ASCII box" (not (contains_sub ~sub:"Layer 3: Pure Domain Core" mmd));
  assert_bool "mermaid does not embed nested graph TD" (not (contains_sub ~sub:"graph TD" mmd));

  (* Empty shared_context: {} is valid and renders cleanly without empty chrome *)
  let empty_sc_json = {|{"version":1,"id":"e","title":"E","tldr":"t","context":"c","status":"active","shared_context":{},"tracks":[{"id":"t","title":"T"}],"quests":[]}|} in
  let espec = must_parse empty_sc_json in
  assert_equal
    (Some { Quest_map.sc_prose = ""; sc_diagrams = []; sc_metadata = [] })
    espec.shared_context;
  let eev = Quest_map.evaluate espec Quest_map.empty_facts in
  assert_bool "empty shared_context omits table section"
    (not (contains_sub ~sub:"shared_context:" (Quest_map.render_table_rollup eev)));
  assert_bool "empty shared_context omits ascii shared_diagrams"
    (not (contains_sub ~sub:"shared_diagrams:" (Quest_map.render_ascii ~generated_at:"2026-12-02T00:00:00Z" eev)));

  (* rewrite_map_status_json preserves shared_context verbatim *)
  match Quest_map.rewrite_map_status_json ~new_status:Quest_map.Map_landed shared_context_map_json with
  | Error msg -> assert_failure ("rewrite failed: " ^ msg)
  | Ok updated ->
      let uspec = must_parse updated in
      assert_equal Quest_map.Map_landed uspec.status;
      let re_sc = Quest_map.shared_context_json uspec.shared_context in
      assert_bool "rewrite_map_status_json preserves shared_context"
        (Yojson.Safe.equal orig_sc re_sc)

let case_shared_context_invalid _ =
  let wrap sc_frag =
    Printf.sprintf
      {|{"version":1,"id":"m","title":"T","tldr":"t","context":"c","status":"active","shared_context":%s,"tracks":[{"id":"a","title":"A"}],"quests":[]}|}
      sc_frag in
  let cases = [
    ("non-object shared_context", {|"str"|}, "must be an object or null");
    ("unknown key in shared_context", {|{"diagram":[]}|}, "unknown field: diagram");
    ("non-string prose", {|{"prose":123}|}, "prose must be a string");
    ("non-array diagrams", {|{"diagrams":{}}|}, "diagrams must be an array");
    ("non-object diagram item", {|{"diagrams":["bad"]}|}, "diagrams[0] must be an object");
    ("unknown key in diagram", {|{"diagrams":[{"title":"T","format":"ascii","lines":["a"],"body":"x"}]}|}, "unknown field: body");
    ("empty diagram title", {|{"diagrams":[{"title":"  ","format":"ascii","lines":["a"]}]}|}, "title must be a non-empty string");
    ("bad diagram format", {|{"diagrams":[{"title":"T","format":"svg","lines":["a"]}]}|}, "format must be ascii or mermaid");
    ("empty diagram lines", {|{"diagrams":[{"title":"T","format":"ascii","lines":[]}]}|}, "lines must be a non-empty array");
    ("non-string line item", {|{"diagrams":[{"title":"T","format":"ascii","lines":["ok",42]}]}|}, "lines[1] must be a string");
    ("whitespace-only diagram lines", {|{"diagrams":[{"title":"T","format":"ascii","lines":["","   ","\t"]}]}|}, "at least one non-whitespace line");
    ("non-object metadata", {|{"metadata":[1,2]}|}, "metadata must be an object or null");
  ] in
  List.iter (fun (label, frag, expected_sub) ->
    match Quest_map.parse_string (wrap frag) with
    | Ok _ -> assert_failure ("expected error for: " ^ label)
    | Error errs ->
        assert_bool
          (Printf.sprintf "%s: expected %S in [%s]" label expected_sub (String.concat "; " errs))
          (List.exists (contains_sub ~sub:expected_sub) errs))
    cases

(* ---------- QCheck2 property laws ---------- *)

let gen_seg =
  QCheck2.Gen.(oneof [
    pure "**"; pure "*"; pure "a"; pure "b";
    pure "a*"; pure "*b"; pure "?.ml"; pure "foo.ml";
  ])

let gen_glob =
  QCheck2.Gen.(map (String.concat "/") (list_size (int_range 1 4) gen_seg))

let law_globs_overlap_symmetric =
  QCheck2.Test.make ~count:200 ~name:"law_globs_overlap_symmetric"
    (QCheck2.Gen.pair gen_glob gen_glob)
    (fun (a, b) -> Quest_map.globs_overlap a b = Quest_map.globs_overlap b a)

let law_globs_overlap_reflexive =
  QCheck2.Test.make ~count:200 ~name:"law_globs_overlap_reflexive"
    gen_glob
    (fun g -> Quest_map.globs_overlap g g)

let gen_acyclic_quests =
  QCheck2.Gen.(
    int_range 1 8 >>= fun n ->
    let rec build i acc =
      if i = n then pure (List.rev acc)
      else
        let prior = List.init i (fun k -> Printf.sprintf "q%d" k) in
        list_size (pure (List.length prior)) bool >>= fun picks ->
        let deps = List.filter_map (fun (p, take) -> if take then Some p else None)
          (List.combine prior picks) in
        let q = {
          Quest_map.q_slug = Printf.sprintf "q%d" i;
          q_label = None; q_track = "t"; q_summary = "s";
          q_depends_on = deps; q_owns = [ Printf.sprintf "dir%d/**" i ];
          q_manual = false; q_icebox = []; q_trigger = None;
        } in
        build (i + 1) (q :: acc) in
    build 0 [])

let mk_spec quests = {
  Quest_map.version = 1; id = "prop"; title = "Prop"; tldr = "t"; context = "c";
  refs = []; shared_context = None; chapters = None; status = Map_active; lifecycle = None; overlap_files = [];
  tracks = [ { tr_id = "t"; tr_title = "T"; tr_context = "" } ];
  quests;
}

let case_map_lifecycle_override_and_blast_radius_check _ =
  let m_alpha_json = {|{"version":1,"id":"m-alpha","title":"Alpha Map","tldr":"t","context":"c","status":"active","lifecycle":"alpha","tracks":[{"id":"a","title":"A"}],"quests":[{"slug":"q1","track":"a","summary":"s"}]}|} in
  let m_alpha = must_parse m_alpha_json in
  assert_equal (Some Backpack.Alpha) m_alpha.lifecycle;
  let q_no_br = Result.get_ok (Quest_spec.parse_string {|{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","chapters":{"nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}}|} ) in
  let facts_prod_repo = {
    Quest_map.empty_facts with
    lf_quest_states = [ ("q1", Quest_map.Proposed) ];
    lf_has_quest_json = [ ("q1", true) ];
    lf_quest_specs = [ ("q1", q_no_br) ];
    lf_repo_lifecycle = Some Backpack.Prod;
  } in
  (* Alpha map overrides prod repo -> check passes with no blast_radius *)
  let ev_a = Quest_map.evaluate m_alpha facts_prod_repo in
  assert_equal (Some (Backpack.Alpha, Quest_spec.Map_src)) ev_a.ev_effective_lifecycle;
  let ck_a = Quest_map.check m_alpha facts_prod_repo in
  assert_bool "alpha map check ok" ck_a.ck_ok;
  (* Map without lifecycle inherits prod repo -> check fails E_INVALID_SPEC on missing blast_radius *)
  let m_inherit = { m_alpha with lifecycle = None } in
  let ev_p = Quest_map.evaluate m_inherit facts_prod_repo in
  assert_equal (Some (Backpack.Prod, Quest_spec.Repo_src)) ev_p.ev_effective_lifecycle;
  let ck_p = Quest_map.check m_inherit facts_prod_repo in
  assert_bool "prod check fails missing blast_radius"
    ((not ck_p.ck_ok) && List.exists (fun e -> e.Quest_map.d_code = Names.e_invalid_spec) ck_p.ck_errors);
  (* Unresolved lifecycle fails E_LIFECYCLE_MISSING *)
  let ck_none = Quest_map.check m_inherit { facts_prod_repo with lf_repo_lifecycle = None } in
  assert_bool "missing lifecycle check fails E_LIFECYCLE_MISSING"
    ((not ck_none.ck_ok) && List.exists (fun e -> e.Quest_map.d_code = Names.e_lifecycle_missing) ck_none.ck_errors)

let law_waves_cover_acyclic_runnable =
  QCheck2.Test.make ~count:150 ~name:"law_waves_cover_acyclic_runnable"
    gen_acyclic_quests
    (fun qs ->
      let spec = mk_spec qs in
      let facts = {
        Quest_map.empty_facts with
        lf_quest_states = List.map (fun q -> (q.Quest_map.q_slug, Quest_map.Proposed)) qs;
      } in
      let ev = Quest_map.evaluate spec facts in
      let flat = List.concat ev.ev_waves in
      let expected = List.sort String.compare (List.map (fun q -> q.Quest_map.q_slug) qs) in
      let wave_idx =
        List.concat (List.mapi (fun i w -> List.map (fun s -> (s, i)) w) ev.ev_waves) in
      List.sort String.compare flat = expected
      && List.for_all (fun q ->
           let qi = List.assoc q.Quest_map.q_slug wave_idx in
           List.for_all (fun d -> List.assoc d wave_idx < qi) q.q_depends_on)
         qs)

let law_cycle_detected =
  QCheck2.Test.make ~count:100 ~name:"law_cycle_detected"
    QCheck2.Gen.(int_range 2 7)
    (fun n ->
      let qs = List.init n (fun i ->
        let dep = Printf.sprintf "q%d" ((i + 1) mod n) in
        { Quest_map.q_slug = Printf.sprintf "q%d" i;
          q_label = None; q_track = "t"; q_summary = "s";
          q_depends_on = [ dep ]; q_owns = []; q_manual = false;
          q_icebox = []; q_trigger = None }) in
      let ck = Quest_map.check (mk_spec qs) Quest_map.empty_facts in
      (not ck.ck_ok) && List.exists (fun e -> e.Quest_map.d_code = "E_CYCLE") ck.ck_errors)

let gen_diagram_format =
  QCheck2.Gen.(oneof [ pure Quest_map.Diagram_ascii; pure Quest_map.Diagram_mermaid ])

let gen_diagram_line =
  QCheck2.Gen.(oneof [
    pure "Layer 3: Core";
    pure "  indented -> node";
    pure "    ^";
    pure "";
    pure "A --> B";
  ])

let gen_map_diagram =
  QCheck2.Gen.(
    oneof [ pure "Architecture"; pure "Pipeline"; pure "Data Flow" ] >>= fun md_title ->
    gen_diagram_format >>= fun md_format ->
    list_size (int_range 0 3) gen_diagram_line >>= fun extra ->
    let md_lines = "  root -> leaf" :: extra in
    pure { Quest_map.md_title; md_format; md_lines })

let gen_shared_context =
  QCheck2.Gen.(
    oneof [ pure ""; pure "Shared alpha invariants"; pure "OSI layered core" ] >>= fun sc_prose ->
    list_size (int_range 0 3) gen_map_diagram >>= fun sc_diagrams ->
    bool >>= fun has_meta ->
    let sc_metadata =
      if has_meta then
        [ ("lifecycle", `String "alpha");
          ("count", `Int (List.length sc_diagrams));
          ("items", `List [ `String "a"; `String "b" ]) ]
      else [] in
    pure { Quest_map.sc_prose; sc_diagrams; sc_metadata })

let law_shared_context_roundtrip =
  QCheck2.Test.make ~count:150 ~name:"law_shared_context_roundtrip"
    gen_shared_context
    (fun sc ->
      let sc_json = Quest_map.shared_context_json (Some sc) in
      let root = `Assoc [
        ("version", `Int 1);
        ("id", `String "rt");
        ("title", `String "RT");
        ("tldr", `String "t");
        ("context", `String "c");
        ("status", `String "active");
        ("shared_context", sc_json);
        ("tracks", `List [ `Assoc [ ("id", `String "t"); ("title", `String "T") ] ]);
        ("quests", `List []);
      ] in
      match Quest_map.parse_json root with
      | Error _ -> false
      | Ok spec ->
          Yojson.Safe.equal sc_json (Quest_map.shared_context_json spec.shared_context))

let case_applicative_multi_error_accumulation _ =
  let bad_multi = {|{
    "version": 5,
    "id": "bad id",
    "title": "",
    "tldr": "t",
    "context": "c",
    "status": "paused",
    "shared_context": {
      "prose": 123,
      "diagrams": [{ "title": "", "format": "svg", "lines": [] }]
    },
    "tracks": [{ "id": "", "title": "" }],
    "quests": [{ "slug": "bad slug", "track": "", "summary": "" }]
  }|} in
  match Quest_map.parse_string bad_multi with
  | Ok _ -> assert_failure "expected multi-error Error, got Ok"
  | Error errs ->
      let check sub =
        assert_bool
          (Printf.sprintf "expected %S in [%s]" sub (String.concat "; " errs))
          (List.exists (contains_sub ~sub) errs) in
      check "unsupported map version 5";
      check "status must be proposed, active, landed, or canceled";
      check "prose must be a string";
      check "format must be ascii or mermaid";
      check "tracks[0]";
      check "quests[0]"

let mk_ev ~id ~edge ?wave ?quest ?sha () : Quest_map.map_event =
  {
    me_id = id;
    me_ts = "2026-12-06T00:00:00Z";
    me_edge = edge;
    me_wave = wave;
    me_quest = quest;
    me_commit_sha = sha;
    me_decider = Some "human";
    me_reason = "test";
  }

let case_map_events_fold_unlock_and_merge_drift _ =
  (* Reserved new map write verbs cannot be used as map/quest slugs. *)
  List.iter
    (fun v -> assert_bool ("reserved map verb: " ^ v) (Quest_map.is_reserved_slug v))
    [ "start"; "unlock"; "merged"; "wave-pass"; "cancel" ];
  let spec = must_parse predictor_map_json in
  let base_facts = {
    Quest_map.empty_facts with
    lf_quest_states = [
      ("q-foundation", Quest_map.Proposed);
      ("q-mini-manual", Quest_map.Proposed);
      ("q-ops-alerts", Quest_map.Proposed);
      ("q-journal", Quest_map.Proposed);
    ];
    lf_external_states = [ ("q-courier-ext", Dep_ref.Resolved Quest_map.Landed) ];
    lf_map_branch = Some "map/2026-11-30-post-v050";
  } in
  let wp0 = Quest_map.wave_plan spec base_facts in
  assert_bool "manual quest starts in manual_ready"
    (List.exists (fun it -> it.Quest_map.wl_slug = "q-mini-manual") wp0.wp_manual_ready);
  let events = [
    mk_ev ~id:1 ~edge:"start" ~wave:1 ();
    mk_ev ~id:2 ~edge:"quest_unlocked" ~wave:1 ~quest:"q-mini-manual" ();
    mk_ev ~id:3 ~edge:"quest_merged" ~wave:1 ~quest:"q-foundation" ~sha:"aaa111" ();
    mk_ev ~id:4 ~edge:"quest_merged" ~wave:1 ~quest:"q-ops-alerts" ~sha:"bbb222" ();
    mk_ev ~id:5 ~edge:"wave_pass" ~wave:1 ~sha:"ccc333" ();
  ] in
  let facts = {
    base_facts with
    lf_runtime_status = Some Quest_map.Map_active;
    lf_map_events = events;
    lf_merge_verified = [ ("aaa111", true); ("bbb222", false) ];
  } in
  let ev = Quest_map.apply_map_events spec events facts in
  assert_equal ~printer:string_of_int 2 ev.ev_current_wave;
  assert_bool "verified merge is landed_in_map" (List.mem "q-foundation" ev.ev_landed_in_map);
  assert_bool "drifted merge downgraded to ready_to_promote"
    (List.mem "q-ops-alerts" ev.ev_ready_to_promote
     && not (List.mem "q-ops-alerts" ev.ev_landed_in_map));
  let wp1 = Quest_map.wave_plan spec facts in
  assert_equal ~printer:string_of_int 2 wp1.wp_wave;
  assert_bool "unlocked manual quest moves to launchable"
    (List.exists (fun it -> it.Quest_map.wl_slug = "q-mini-manual") wp1.wp_launchable
     && not (List.exists (fun it -> it.Quest_map.wl_slug = "q-mini-manual") wp1.wp_manual_ready));
  assert_bool "W_MAP_MERGE_DRIFT emitted for unverified merge sha"
    (List.exists (fun (d : Quest_map.diag) -> d.d_code = "W_MAP_MERGE_DRIFT") wp1.wp_warnings)

let law_unlock_iff_launchable_manual =
  QCheck2.Test.make ~count:150 ~name:"law_unlock_iff_launchable_manual"
    QCheck2.Gen.(pair bool bool)
    (fun (unlocked, verified_merge) ->
      let spec = must_parse predictor_map_json in
      let events =
        [ mk_ev ~id:1 ~edge:"start" ~wave:1 () ]
        @ (if unlocked then [ mk_ev ~id:2 ~edge:"quest_unlocked" ~wave:1 ~quest:"q-mini-manual" () ] else [])
        @ [ mk_ev ~id:3 ~edge:"quest_merged" ~wave:1 ~quest:"q-foundation" ~sha:"sha1" () ] in
      let facts = {
        Quest_map.empty_facts with
        lf_quest_states = [
          ("q-foundation", Quest_map.Proposed);
          ("q-mini-manual", Quest_map.Proposed);
          ("q-ops-alerts", Quest_map.Proposed);
          ("q-journal", Quest_map.Proposed);
        ];
        lf_external_states = [ ("q-courier-ext", Dep_ref.Resolved Quest_map.Landed) ];
        lf_map_branch = Some "map/demo";
        lf_map_events = events;
        lf_merge_verified = [ ("sha1", verified_merge) ];
      } in
      let wp = Quest_map.wave_plan spec facts in
      let in_launch = List.exists (fun it -> it.Quest_map.wl_slug = "q-mini-manual") wp.wp_launchable in
      let in_manual = List.exists (fun it -> it.Quest_map.wl_slug = "q-mini-manual") wp.wp_manual_ready in
      let has_drift = List.exists (fun (d : Quest_map.diag) -> d.d_code = "W_MAP_MERGE_DRIFT") wp.wp_warnings in
      in_launch = unlocked
      && in_manual = (not unlocked)
      && has_drift = (not verified_merge)
      && List.mem "q-foundation" wp.wp_landed_in_map = verified_merge)

let case_map_chapters_decode_check_and_sqlite_engine_migration _ =
  let raw_with_chapters = {|{
    "version": 1, "id": "m-ch", "title": "Map Chapters", "tldr": "t", "context": "c", "status": "proposed",
    "shared_context": {"prose": "p", "metadata": {"contract": {"legacy": true}}},
    "chapters": {
      "shape": {"problem": "p", "goal": "g", "demo": ["$ bp3 map check m-ch"], "preflight_research": {"mode": "full", "summary": "s", "files_read": ["src/map/quest_map.ml"], "sota_refs": [{"source": "https://example.com", "takeaway": "t"}]}},
      "contract": {"inputs": ["map.json"], "outputs": ["ok"], "error_codes": ["E_INVALID_SPEC"]},
      "design": {"summary": "typed", "layout": ["src/map/"], "names": ["chapters"], "concepts": ["book"]},
      "decisions": [{"topic": "schema", "before": "metadata", "after": "chapters", "owner_words": "typed", "date": "2026-12-06"}],
      "red_chair": {
        "findings": [{"id": "RC-1", "rule_id": "simplifier.cut", "layer": "llm", "severity": "major", "claim": "open issue", "evidence": "map.json", "disposition": "open"}],
        "open_questions": [{"question": "ship?", "owner": "owner"}],
        "context_citations": []
      }
    },
    "tracks": [{"id": "t1", "title": "T1"}],
    "quests": [{"slug": "q1", "track": "t1", "summary": "s", "owns": ["src/**"]}]
  }|} in
  let spec = must_parse raw_with_chapters in
  assert_bool "chapters decoded" (spec.chapters <> None);
  let ck = Quest_map.check spec { Quest_map.empty_facts with lf_quest_states = [ ("q1", Proposed) ] } in
  assert_bool "open red_chair fails map check" (not ck.ck_ok);
  assert_bool "E_MAP_RED_CHAIR_OPEN emitted"
    (List.exists (fun d -> d.Quest_map.d_code = "E_MAP_RED_CHAIR_OPEN") ck.ck_errors);
  assert_bool "E_MAP_OPEN_QUESTION emitted"
    (List.exists (fun d -> d.Quest_map.d_code = "E_MAP_OPEN_QUESTION") ck.ck_errors);
  assert_bool "W_MAP_METADATA_DUPLICATE emitted"
    (List.exists (fun d -> d.Quest_map.d_code = "W_MAP_METADATA_DUPLICATE") ck.ck_warnings);
  (* Reject unknown chapter key *)
  let bad_ch = {|{"version":1,"id":"m-bad","title":"T","tldr":"t","context":"c","status":"proposed","chapters":{"nodes":[]},"tracks":[{"id":"t1","title":"T1"}],"quests":[]}|} in
  (match Quest_map.parse_string bad_ch with
   | Ok _ -> assert_failure "expected unknown chapter key error for chapters.nodes in map.json"
   | Error es -> assert_bool "mentions unknown key" (List.exists (contains_sub ~sub:"unknown key chapters.nodes") es));
  (* Real migrated docs/maps/sqlite-engine/map.json parses cleanly with typed chapters and zero duplicate metadata *)
  let fixture = "docs/maps/sqlite-engine/map.json" in
  let ic = open_in_bin (if Sys.file_exists fixture then fixture else "../../" ^ fixture) in
  let real_raw = Fun.protect ~finally:(fun () -> close_in ic) (fun () -> really_input_string ic (in_channel_length ic)) in
  let real_spec = must_parse real_raw in
  let ch = Option.get real_spec.chapters in
  assert_bool "sqlite-engine has typed contract" (ch.mc_contract <> None);
  assert_bool "sqlite-engine has typed design" (ch.mc_design <> None);
  assert_bool "sqlite-engine has 12 decisions" (List.length ch.mc_decisions = 12);
  let sc = Option.get real_spec.shared_context in
  assert_bool "no duplicate contract in metadata" (not (List.mem_assoc "contract" sc.sc_metadata));
  assert_bool "no duplicate design in metadata" (not (List.mem_assoc "design" sc.sc_metadata));
  assert_bool "no duplicate decisions in metadata" (not (List.mem_assoc "decisions" sc.sc_metadata))

let case_valid_parallel_wave_group_all_cases _ =
  let base_json ~status ~overlap_files ~q2_owns ~q2_deps =
    Printf.sprintf {|{
      "version": 1, "id": "m-wave", "title": "M", "tldr": "t", "context": "c",
      "status": %S,
      "overlap_files": [%s],
      "tracks": [{"id": "t1", "title": "T1"}, {"id": "t2", "title": "T2"}],
      "quests": [
        {"slug": "q1", "track": "t1", "summary": "s1", "owns": ["src/a/**", "dune"]},
        {"slug": "q2", "track": "t2", "summary": "s2", "owns": [%s], "depends_on": [%s]},
        {"slug": "q3", "track": "t1", "summary": "s3", "owns": ["src/c/**"], "depends_on": ["q1"]},
        {"slug": "q4", "track": "t2", "summary": "s4", "owns": ["src/d/**"], "depends_on": ["q1"]}
      ]
    }|}
      status
      (String.concat "," (List.map (Printf.sprintf "%S") overlap_files))
      (String.concat "," (List.map (Printf.sprintf "%S") q2_owns))
      (String.concat "," (List.map (Printf.sprintf "%S") q2_deps)) in
  let eval_group ~spec ~facts ~active =
    let ev = Quest_map.evaluate spec facts in
    Quest_map.valid_parallel_wave_group ~active_quests:active spec facts ev in
  let active_facts states =
    { Quest_map.empty_facts with
      lf_runtime_status = Some Map_active;
      lf_quest_states = states } in
  (* 1. Active map + disjoint Wave 1 + overlap_files allowlist ("dune") -> Some [q1; q2] *)
  let s_ok = must_parse (base_json ~status:"proposed" ~overlap_files:[ "dune" ] ~q2_owns:[ "src/b/**"; "dune" ] ~q2_deps:[]) in
  assert_equal (Some [ "q1"; "q2" ])
    (eval_group ~spec:s_ok ~facts:(active_facts [ ("q1", Active); ("q2", Active) ]) ~active:[ "q1"; "q2" ]);
  (* 2. Non-active map (proposed / landed / canceled) -> None *)
  List.iter (fun st ->
    let f = { Quest_map.empty_facts with lf_runtime_status = Some st; lf_quest_states = [ ("q1", Active); ("q2", Active) ] } in
    assert_equal None (eval_group ~spec:s_ok ~facts:f ~active:[ "q1"; "q2" ]))
    [ Quest_map.Map_proposed; Map_landed; Map_canceled ];
  (* 3. Overlapping owns[] outside overlap_files -> None *)
  let s_ov = must_parse (base_json ~status:"proposed" ~overlap_files:[] ~q2_owns:[ "src/b/**"; "dune" ] ~q2_deps:[]) in
  assert_equal None
    (eval_group ~spec:s_ov ~facts:(active_facts [ ("q1", Active); ("q2", Active) ]) ~active:[ "q1"; "q2" ]);
  (* 4. Empty owns[] on an in-flight quest -> None *)
  let s_empty = must_parse (base_json ~status:"proposed" ~overlap_files:[ "dune" ] ~q2_owns:[] ~q2_deps:[]) in
  assert_equal None
    (eval_group ~spec:s_empty ~facts:(active_facts [ ("q1", Active); ("q2", Active) ]) ~active:[ "q1"; "q2" ]);
  (* 5. Cross-wave active (q1 Wave 1 Active + q3 Wave 2 Active depending on q1) -> None *)
  assert_equal None
    (eval_group ~spec:s_ok ~facts:(active_facts [ ("q1", Active); ("q3", Active) ]) ~active:[ "q1"; "q3" ]);
  (* 6. Wave 2 with Wave 1 Landed_in_map + 1 in-flight Wave 2 quest -> Some [q1; q3] *)
  assert_equal (Some [ "q1"; "q3" ])
    (eval_group ~spec:s_ok ~facts:(active_facts [ ("q1", Landed_in_map); ("q3", Active) ]) ~active:[ "q1"; "q3" ]);
  (* 7. Wave 2 parallel: Wave 1 Landed_in_map + 2 disjoint Active Wave 2 quests -> Some [q1; q3; q4] *)
  assert_equal (Some [ "q1"; "q3"; "q4" ])
    (eval_group ~spec:s_ok
       ~facts:(active_facts [ ("q1", Landed_in_map); ("q3", Active); ("q4", Active) ])
       ~active:[ "q1"; "q3"; "q4" ]);
  (* 8. Blocked Wave-1 sibling with satisfied external dep in lf_external_states -> Some [q1; q2] *)
  let s_ext = must_parse (base_json ~status:"proposed" ~overlap_files:[ "dune" ] ~q2_owns:[ "src/b/**" ] ~q2_deps:[ "ext-dep" ]) in
  let f_ext_sat =
    { (active_facts [ ("q1", Active); ("q2", Blocked) ]) with
      lf_external_states = [ ("ext-dep", Dep_ref.Resolved Landed) ] } in
  assert_equal (Some [ "q1"; "q2" ])
    (eval_group ~spec:s_ext ~facts:f_ext_sat ~active:[ "q1"; "q2" ]);
  (* 9. Blocked sibling with UNSATISFIED external dep -> None *)
  let f_ext_unsat =
    { (active_facts [ ("q1", Active); ("q2", Blocked) ]) with
      lf_external_states = [ ("ext-dep", Dep_ref.Resolved Active) ] } in
  assert_equal None
    (eval_group ~spec:s_ext ~facts:f_ext_unsat ~active:[ "q1"; "q2" ]);
  (* 10. Fewer than 2 active quests in map -> None *)
  assert_equal None
    (eval_group ~spec:s_ok ~facts:(active_facts [ ("q1", Active) ]) ~active:[ "q1"; "unrelated-rogue" ])

let case_downstream_dependents _ =
  let json = {|
{
  "version": 1,
  "id": "dep-demo",
  "title": "Dependents Demo",
  "tldr": "Verify downstream_dependents extraction.",
  "context": "ctx",
  "status": "active",
  "tracks": [{"id": "t", "title": "T"}],
  "quests": [
    {"slug": "q-base", "track": "t", "summary": "base", "owns": ["src/a/**"]},
    {"slug": "q-zebra", "track": "t", "summary": "z", "depends_on": ["q-base"], "owns": ["src/z/**"]},
    {"slug": "q-alpha", "track": "t", "summary": "a", "depends_on": ["q-base"], "owns": ["src/b/**"]},
    {"slug": "q-leaf", "track": "t", "summary": "leaf", "depends_on": ["q-alpha"], "owns": ["src/c/**"]}
  ]
}
|} in
  let spec = must_parse json in
  assert_equal [ "q-alpha"; "q-zebra" ] (Quest_map.downstream_dependents ~quest:"q-base" spec);
  assert_equal [ "q-leaf" ] (Quest_map.downstream_dependents ~quest:"q-alpha" spec);
  assert_equal [] (Quest_map.downstream_dependents ~quest:"q-leaf" spec);
  assert_equal [] (Quest_map.downstream_dependents ~quest:"q-missing" spec)

let case_cross_repo_dep_parse_and_mermaid _ =
  let json = {|{
    "version": 1, "id": "xrepo-m", "title": "XRepo", "tldr": "Cross-repo dep parse",
    "context": "ctx", "status": "proposed",
    "tracks": [{"id": "t", "title": "T"}],
    "quests": [
      {"slug": "q-main", "track": "t", "summary": "main",
       "depends_on": ["margin:2026-12-11-margin-canvas"], "owns": ["src/**"]}
    ]
  }|} in
  let spec = must_parse json in
  assert_equal [ "margin:2026-12-11-margin-canvas" ] (List.hd spec.quests).q_depends_on;
  let ev = Quest_map.evaluate spec Quest_map.empty_facts in
  let mmd = Quest_map.render_mermaid ~generated_at:"2026-12-11T00:00:00Z" ev in
  assert_bool "mermaid sanitizes colon in cross-repo dep edge"
    (let needle = "margin_2026_12_11_margin_canvas -->|dep| q_main" in
     let nl = String.length needle and ml = String.length mmd in
     let rec find i = i + nl <= ml && (String.sub mmd i nl = needle || find (i + 1)) in
     find 0);
  List.iter (fun bad ->
    let j = Printf.sprintf {|{
      "version": 1, "id": "bad-m", "title": "Bad", "tldr": "Bad",
      "context": "ctx", "status": "proposed",
      "tracks": [{"id": "t", "title": "T"}],
      "quests": [{"slug": "q1", "track": "t", "summary": "s", "depends_on": [%S], "owns": ["a"]}]
    }|} bad in
    match Quest_map.parse_string j with
    | Ok _ -> assert_failure ("expected map parse error for bad dep: " ^ bad)
    | Error _ -> ())
    [ ":foo"; "margin:"; "a:b:c"; "UPPER:slug" ]

let case_cross_repo_check_and_wave_diagnostics _ =
  let json = {|{
    "version": 1, "id": "xrepo-diag", "title": "XRepo Diag", "tldr": "Cross-repo check and wave",
    "context": "ctx", "status": "active",
    "tracks": [{"id": "t", "title": "T"}],
    "quests": [
      {"slug": "q-landed", "track": "t", "summary": "landed dep", "depends_on": ["margin:q-done"], "owns": ["src/a/**"]},
      {"slug": "q-unlanded", "track": "t", "summary": "unlanded dep", "depends_on": ["margin:q-wip"], "owns": ["src/b/**"]},
      {"slug": "q-missing-repo", "track": "t", "summary": "missing repo", "depends_on": ["ghost:q1"], "owns": ["src/c/**"]},
      {"slug": "q-missing-path", "track": "t", "summary": "missing path", "depends_on": ["moved:q1"], "owns": ["src/d/**"]},
      {"slug": "q-ambig", "track": "t", "summary": "ambig dep", "depends_on": ["margin:both"], "owns": ["src/e/**"]},
      {"slug": "q-unknown", "track": "t", "summary": "unknown dep", "depends_on": ["margin:nope"], "owns": ["src/f/**"]},
      {"slug": "q-canceled", "track": "t", "summary": "canceled dep", "depends_on": ["margin:dead"], "owns": ["src/g/**"]}
    ]
  }|} in
  let spec = must_parse json in
  let facts = { Quest_map.empty_facts with
    lf_quest_states = [
      ("q-landed", Proposed); ("q-unlanded", Proposed); ("q-missing-repo", Proposed);
      ("q-missing-path", Proposed); ("q-ambig", Proposed); ("q-unknown", Proposed);
      ("q-canceled", Proposed);
    ];
    lf_external_states = [
      ("margin:q-done", Dep_ref.Resolved Landed);
      ("margin:q-wip", Dep_ref.Resolved Proposed);
      ("ghost:q1", Dep_ref.Missing_repo "ghost");
      ("moved:q1", Dep_ref.Missing_repo_path { repo = "moved"; root_path = "/no/such/dir" });
      ("margin:both", Dep_ref.Ambiguous_target);
      ("margin:nope", Dep_ref.Unknown_target);
      ("margin:dead", Dep_ref.Resolved Canceled);
    ];
  } in
  let ck = Quest_map.check spec facts in
  assert_equal false ck.ck_ok;
  let has_err code = List.exists (fun d -> d.Quest_map.d_code = code) ck.ck_errors in
  let has_warn code = List.exists (fun d -> d.Quest_map.d_code = code) ck.ck_warnings in
  assert_bool "E_MISSING_REPO" (has_err "E_MISSING_REPO");
  assert_bool "E_MISSING_REPO_PATH" (has_err "E_MISSING_REPO_PATH");
  assert_bool "E_AMBIGUOUS_DEP" (has_err "E_AMBIGUOUS_DEP");
  assert_bool "E_UNKNOWN_DEP" (has_err "E_UNKNOWN_DEP");
  assert_bool "W_EXTERNAL_UNLANDED" (has_warn "W_EXTERNAL_UNLANDED");
  assert_bool "W_DEPENDENCY_CANCELED" (has_warn "W_DEPENDENCY_CANCELED");
  let clean_spec = must_parse {|{
    "version": 1, "id": "xrepo-wave", "title": "Wave", "tldr": "Wave gating",
    "context": "ctx", "status": "active",
    "tracks": [{"id": "t", "title": "T"}],
    "quests": [
      {"slug": "q-ready", "track": "t", "summary": "ready", "depends_on": ["margin:q-done"], "owns": ["src/a/**"]},
      {"slug": "q-wait", "track": "t", "summary": "wait", "depends_on": ["margin:q-wip"], "owns": ["src/b/**"]}
    ]
  }|} in
  let wfacts = { Quest_map.empty_facts with
    lf_quest_states = [ ("q-ready", Proposed); ("q-wait", Proposed) ];
    lf_external_states = [
      ("margin:q-done", Dep_ref.Resolved Landed);
      ("margin:q-wip", Dep_ref.Resolved Proposed);
    ];
  } in
  let wp = Quest_map.wave_plan clean_spec wfacts in
  assert_equal true wp.wp_ok;
  assert_equal [ "q-ready" ] (List.map (fun x -> x.Quest_map.wl_slug) wp.wp_launchable);
  assert_bool "wave_plan surfaces W_EXTERNAL_UNLANDED warning"
    (List.exists (fun d -> d.Quest_map.d_code = "W_EXTERNAL_UNLANDED") wp.wp_warnings)

let case_graph_digest_canonical_and_renderers _ =
  let a = must_parse {|{
    "version": 1, "id": "dg", "title": "Title A", "tldr": "First prose",
    "context": "ctx A", "status": "proposed",
    "overlap_files": ["b.ml", "a.ml"],
    "tracks": [{"id": "t2", "title": "Two"}, {"id": "t1", "title": "One"}],
    "quests": [
      {"slug": "q2", "track": "t2", "summary": "second", "depends_on": ["q1", "ext-a"], "owns": ["src/b/**", "src/a/**"], "icebox": ["docs/icebox/2.json", "docs/icebox/1.json"]},
      {"slug": "q1", "track": "t1", "summary": "first", "manual": true, "depends_on": [], "owns": ["src/core/**"]}
    ]
  }|} in
  let b = must_parse {|{
    "quests": [
      {"owns": ["src/core/**"], "depends_on": [], "manual": true, "summary": "rewritten prose", "track": "t1", "slug": "q1"},
      {"icebox": ["docs/icebox/1.json", "docs/icebox/2.json"], "owns": ["src/a/**", "src/b/**"], "depends_on": ["ext-a", "q1"], "summary": "other prose", "track": "t2", "slug": "q2"}
    ],
    "tracks": [{"title": "One renamed", "id": "t1"}, {"title": "Two renamed", "id": "t2"}],
    "overlap_files": ["a.ml", "b.ml"],
    "status": "active", "context": "ctx B", "tldr": "Different prose", "title": "Title B", "id": "dg", "version": 1
  }|} in
  let c = must_parse {|{
    "version": 1, "id": "dg", "title": "Title A", "tldr": "First prose",
    "context": "ctx A", "status": "proposed",
    "overlap_files": ["a.ml", "b.ml"],
    "tracks": [{"id": "t1", "title": "One"}, {"id": "t2", "title": "Two"}],
    "quests": [
      {"slug": "q1", "track": "t1", "summary": "first", "manual": false, "depends_on": [], "owns": ["src/core/**"]},
      {"slug": "q2", "track": "t2", "summary": "second", "depends_on": ["q1", "ext-a"], "owns": ["src/a/**", "src/b/**"], "icebox": ["docs/icebox/1.json", "docs/icebox/2.json"]}
    ]
  }|} in
  let da = Quest_map.graph_digest a in
  let db = Quest_map.graph_digest b in
  let dc = Quest_map.graph_digest c in
  assert_equal ~printer:string_of_int 32 (String.length da);
  assert_equal ~printer:Fun.id da db;
  assert_bool "structural change alters graph_digest" (da <> dc);
  let facts = { Quest_map.empty_facts with lf_quest_states = [ ("q1", Proposed); ("q2", Proposed) ] } in
  let ev = Quest_map.evaluate a facts in
  let ck = Quest_map.check a facts in
  let src = "branch:draft/x:docs/maps/dg/map.json" in
  let rj = Quest_map.rollup_json ~source:src ~path:"docs/maps/dg/map.json" ev ck in
  assert_equal (`String src) Yojson.Safe.Util.(rj |> member "map" |> member "source");
  assert_equal (`String da) Yojson.Safe.Util.(rj |> member "map" |> member "graph_digest");
  let cj = Quest_map.check_json ~source:src ~graph_digest:da ~map_id:"dg" ck in
  assert_equal (`String src) Yojson.Safe.Util.(cj |> member "source");
  assert_equal (`String da) Yojson.Safe.Util.(cj |> member "graph_digest");
  let wj = Quest_map.wave_plan_json ~source:src ~graph_digest:da (Quest_map.wave_plan a facts) in
  assert_equal (`String src) Yojson.Safe.Util.(wj |> member "source");
  assert_equal (`String da) Yojson.Safe.Util.(wj |> member "graph_digest");
  let tbl = Quest_map.render_table_check ~source:src ~graph_digest:da ~map_id:"dg" ck in
  assert_bool "table check prints source" (contains_sub ~sub:("source:" ^ src) tbl);
  assert_bool "table check prints 12-char digest" (contains_sub ~sub:("digest:" ^ String.sub da 0 12) tbl)

let case_reconcile_stacked_status_and_commitless_human_quests _ =
  let anc_of pairs sha br = List.mem (sha, br) pairs in
  (* 1. Finished quest with non-empty commits merged into target_branch -> Landed even if fm_status=proposed and map_branch=None *)
  assert_equal Quest_map.Landed
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun cs br -> List.for_all (fun c -> anc_of [ ("c31", "master") ] c br) cs)
       ~map_branch:None ~target_branch:(Some "master")
       ~rollup:"landed" ~landed_commits:[ "c31" ] ~promoted:false ~fm_status:(Some "proposed"));
  (* Same result when map_branch is Some "map/demo" -> checkout and --branch agree *)
  assert_equal Quest_map.Landed
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun cs br -> List.for_all (fun c -> anc_of [ ("c31", "master") ] c br) cs)
       ~map_branch:(Some "map/demo") ~target_branch:(Some "master")
       ~rollup:"landed" ~landed_commits:[ "c31" ] ~promoted:false ~fm_status:(Some "proposed"));
  (* 2. Commit-less human quest (landed_commits = []) MUST NOT jump to Landed via target_branch; stays Landed_in_map on map_branch *)
  assert_equal Quest_map.Landed_in_map
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun cs br -> List.for_all (fun c -> anc_of [] c br) cs)
       ~map_branch:(Some "map/demo") ~target_branch:(Some "master")
       ~rollup:"landed" ~landed_commits:[] ~promoted:false ~fm_status:(Some "proposed"));
  assert_equal Quest_map.Ready_to_promote
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun cs br -> List.for_all (fun c -> anc_of [] c br) cs)
       ~map_branch:None ~target_branch:(Some "master")
       ~rollup:"landed" ~landed_commits:[] ~promoted:false ~fm_status:(Some "proposed"));
  (* 3. Finished quest merged into map_branch only -> Landed_in_map; neither -> Ready_to_promote *)
  assert_equal Quest_map.Landed_in_map
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun cs br -> List.for_all (fun c -> anc_of [ ("c1", "map/demo") ] c br) cs)
       ~map_branch:(Some "map/demo") ~target_branch:(Some "master")
       ~rollup:"landed" ~landed_commits:[ "c1" ] ~promoted:false ~fm_status:(Some "proposed"));
  assert_equal Quest_map.Ready_to_promote
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun _ _ -> false)
       ~map_branch:(Some "map/demo") ~target_branch:(Some "master")
       ~rollup:"landed" ~landed_commits:[ "c1" ] ~promoted:false ~fm_status:(Some "proposed"));
  (* 4. Active unfinished quest stays Active even if target_branch is set *)
  assert_equal Quest_map.Active
    (Quest_map.reconcile_stacked_status
       ~all_ancestors_of:(fun _ _ -> true)
       ~map_branch:None ~target_branch:(Some "master")
       ~rollup:"active" ~landed_commits:[ "c1" ] ~promoted:false ~fm_status:(Some "proposed"))

let reviewed_spec () =
  let first = List.hd (must_parse predictor_map_json).quests in
  let a = {first with q_slug="a"; q_track="t"; q_depends_on=[]} in
  let b = {a with q_slug="b"; q_depends_on=["a"]} in
  let c = {a with q_slug="c"; q_track="integration"; q_depends_on=["b"]} in
  let spec = mk_spec [a;b;c] in
  {spec with tracks={tr_id="integration"; tr_title="last"; tr_context=""} :: spec.tracks}

let case_policy _ =
  let open Quest_map in
  let spec = reviewed_spec () in
  assert_equal (Ok (Some "c")) (integration_terminal spec);
  let changed = {spec with quests=List.map (fun q ->
    if q.q_slug="b" then {q with q_depends_on=[]} else q) spec.quests} in
  assert_bool "two sinks" (Result.is_error (integration_terminal changed));
  let ordinary = mk_spec [] in
  assert_equal (Ok None) (integration_terminal ordinary);
  let open Map_store in
  let approved = Some (spec,Some "c") in
  let choose ?(candidate=approved) ?(allow_pin=false) pin =
    select_policy ~slug:"prop" ~target:"master" ~tip:(Some "approved")
      ~approved ~candidate ~checkout:approved ~pin ~allow_pin in
  assert_bool "missing pin" (Result.is_error (choose None));
  let pin = Result.get_ok (choose ~allow_pin:true None) in
  assert_equal (Ok pin) (choose pin);
  assert_bool "erased track" (Result.is_error (choose ~candidate:(Some (ordinary,None)) pin));
  assert_bool "edited graph" (Result.is_error (choose ~candidate:(Some (changed,Some "c")) pin));
  let p = Option.get pin in
  let event = mk_ev ~id:2 ~edge:"wave_start" ~sha:p.revision () in
  let real = {event with me_reason=policy_reason p; me_decider=Some "bp3.policy"} in
  let forged = {real with me_edge="start"; me_id=1} in
  assert_equal (Ok None) (policy_of_events "prop" [forged]);
  assert_equal (Ok pin) (policy_of_events "prop" [forged;real]);
  assert_bool "duplicate bootstrap" (Result.is_error (policy_of_events "prop" [real;real]))

let case_combined _ =
  let open Quest_map in
  let source = String.make 40 'a' and reference = String.make 40 'b' in
  let fixture = String.make 64 'c' and environment = String.make 64 'd' in
  let snapshot quest phase revision =
    let path = "blueprints/blueprint.v1.json" in
    let bytes = Printf.sprintf {|{"version":1,"components":[{"id":"db","facets":[],"checks":[{
      "id":"budget","metric":{"name":"logical_scans","comparison":"absolute"},
      "direction":"at_most","limit":100,"repeats":3,"max_spread":10,
      "workload":{"operation":"read","fixture":"%s","environment":"%s","phase":"%s",
        "load":{"volume":100,"concurrency":2,"mix":[{"operation":"read","weight":80},
        {"operation":"write","weight":20}]}},"contributors":[{"quest":"left","node":"scan"},
        {"quest":"right","node":"scan"}]}]}]}|} fixture environment phase in
    let blueprint = Blueprint.{revision; repo_path=Layout.quest_dir quest ^ "/" ^ path;
                               mode="100644";bytes} in
    let bytes = Printf.sprintf {|{"version":1,"quest":"%s","status":"proposed","date":"2026-12-18",
      "title":"Fixture","tldr":"t","bump":"none","chapters":{"design":{
        "correctness_radius":"low","perf_radius":"high","blueprint":{
        "pin":{"path":"%s","sha256":"%s"},"components":["db"],"checks":[{"component":"db","check":"budget"}]}},
        "nodes":[{"id":"scan","title":"scan","kind":"code","intent":"i","output":"o",
        "acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}|}
      quest path (Blueprint.sha256 bytes) in
    {book=Blueprint.{revision;repo_path=Store.quest_json_path quest;mode="100644";bytes};
     blueprint=Some blueprint} in
  let row q phase = q,snapshot q phase reference,snapshot q phase source in
  let left = row "left" "mixed" and right = row "right" "recovery" in
  let members = ["left";"right"] and landed = ["left","scan";"right","scan"] in
  let contract = combined_contract ~source ~reference ~members in
  let ok = function Ok x -> x | Error e -> assert_failure (String.concat "; " e) in
  let both = ok (contract ~landed [left;right]) in
  assert_equal 2 (List.length both.definitions);
  let q,b,a = left in
  let missing = q,b,{a with blueprint=None} in
  let reject rows = assert_bool "invalid contract" (Result.is_error (contract ~landed rows)) in
  reject [missing;right]; reject [left]; reject [left;left];
  reject [(q,b,snapshot q "recovery" source);right];
  assert_bool "missing contributor" (Result.is_error (contract ~landed:["left","scan"] [left;right]));
  let series q phase value =
    let digest = List.assoc (q,"db","budget") both.definitions in
    let side n = Printf.sprintf {|{"fixture":"%s","environment":"%s","operation":"read",
      "phase":"%s","concurrency":2,"offered":[{"operation":"read","count":80},
      {"operation":"write","count":20}],"value":%d}|} fixture environment phase n in
    let pairs = List.init 3 (fun i -> Printf.sprintf {|{"index":%d,"baseline":%s,"candidate":%s}|}
      (i+1) (side 10) (side value)) in
    Printf.sprintf {|{"quest":"%s","component":"db","check":"budget","definition_digest":"%s",
      "unit":"count","pairs":[%s]}|} q digest (String.concat "," pairs) in
  let pass ?(token="attempt") c rows =
    ok (combined_checks c ~binding:"attempt" (Printf.sprintf
      {|{"binding":"%s","revision":"%s","baseline":"%s","series":[%s]}|}
      token source reference (String.concat "," rows))) in
  let mixed = series "left" "mixed" and recovery = series "right" "recovery" 90 in
  let independent key item =
    let bindings = List.filter (fun (owner,_) -> owner = key) both.bindings in
    let expected = Workload_evidence.{binding="isolated";revision=source;baseline=Some reference} in
    let raw = Printf.sprintf {|{"binding":"isolated","revision":"%s","baseline":"%s","series":[%s]}|}
      source reference item in
    Workload_evidence.satisfied (ok (Workload_evidence.evaluate ~approved:bindings ~expected (Some raw))) in
  assert_bool "isolated passes" (independent "left" (mixed 90) && independent "right" recovery);
  assert_bool "all observations" (pass both [mixed 90;recovery]);
  assert_bool "mixed breach" (not (pass both [mixed 101;recovery]));
  assert_bool "missing recovery" (not (pass both [mixed 90]));
  assert_bool "stale" (not (pass ~token:"old" both [mixed 90;recovery]));
  let digest = List.assoc ("right","db","budget") both.definitions in
  let changed = String.split_on_char '"' recovery |> List.map (fun s -> if s=digest then "old" else s)
                |> String.concat "\"" in
  assert_bool "changed definition" (not (pass both [mixed 90;changed]));
  let empty s =
    let json = Yojson.Safe.from_string s.book.bytes in
    let change = function
      | "chapters", `Assoc fs -> "chapters", `Assoc (List.remove_assoc "design" fs)
      | other -> other in
    let bytes = Yojson.Safe.to_string (`Assoc (List.map change (Yojson.Safe.Util.to_assoc json))) in
    {book={s.book with bytes};blueprint=None} in
  let none = ok (combined_contract ~members:[q] ~landed ~reference ~source [q,empty b,empty a]) in
  assert_bool "verified empty" (pass none [] && not (pass none [mixed 90]))

let case_landing _ =
  let open Store_db in
  let sha = String.make 40 'a' in
  let event ev_seq ev_edge ev_to_st ev_commit_sha =
    { ev_id=ev_seq;ev_repo_id=1;ev_quest="q";ev_node="n";ev_seq;ev_ts="";ev_edge;
      ev_from_st="";ev_to_st;ev_cycle=1;ev_commit_sha;ev_verdict=None;ev_reason="";
      ev_harness="";ev_model="";ev_decider="human";ev_bp3_version="";ev_run_id="";
      ev_checkpoint=None;ev_extra_json="{}" } in
  let check kind n_last_commit events =
    let row = { n_repo_id=1;n_quest="q";n_node="n";n_kind=Store.node_kind_to_string kind;
      n_lane="standard";n_depends_on=[];n_state="landed";n_cycle=1;
      n_seq=List.length events;n_last_commit;n_created_at="" } in
    Quest_map_io.landing ~kind row events in
  let approval = event 1 "approve" "landed" None in
  let bound = {approval with ev_extra_json=Printf.sprintf {|{"approved_commit":"%s"}|} sha} in
  let settle n = event n "run_settled" "" None in
  let handoff = event 1 "handoff" "handed_off" (Some sha) in
  let grade = {(event 2 "grade" "landed" (Some sha)) with ev_verdict=Some "ship"} in
  assert_equal (Some (Quest_map.Approval None)) (check Human_gate None [approval;settle 2]);
  assert_equal (Some (Quest_map.Approval (Some sha))) (check Human_actor None [bound;settle 2]);
  assert_equal None (check Human_actor (Some (String.make 40 'b')) [bound]);
  assert_equal (Some (Quest_map.Revision sha)) (check Code (Some sha) [handoff;grade;settle 3]);
  assert_equal None (check Code (Some sha) [handoff;settle 2])

let case_graded_tip ctx =
  let root = bracket_tmpdir ctx in
  let git args = match Map_store.git_read root "fixture" args with
    | Ok s -> String.trim s | Error _ -> assert_failure "git fixture" in
  ignore (git ["init";"-q"]);
  let commit path bytes =
    let file = Filename.concat root path in
    Out_channel.with_open_bin file (fun oc -> output_string oc bytes);
    ignore (git ["add";path]);
    ignore (git ["-c";"user.email=test@example.org";"-c";"user.name=test";
                 "commit";"-qm";"fixture"]);
    git ["rev-parse";"HEAD"] in
  let a = commit "code" "first" in
  let b = commit "code" "second" in
  let check tip = Quest_map_io.check_tip ~root ~owner:"a" ~tip [a;b] |> Result.is_ok in
  assert_bool "landed" (check b);
  List.iter (fun dir -> Unix.mkdir (Filename.concat root dir) 0o700)
    ["docs";"docs/quests";"docs/quests/a"];
  let feedback = commit "docs/quests/a/feedback.json" "{}" in
  assert_bool "feedback" (check feedback);
  let rollback = commit "code" "first" in
  assert_bool "ungraded rollback to earlier landed tree" (not (check rollback));
  let approval base tip merge =
    Quest_map_io.approval_tip ~root ~owner:"a" ~wave:1 ~merge ~before:3 ~branch:(Some tip)
      [mk_ev ~id:1 ~edge:"quest_started" ~quest:"a" ~wave:1 ~sha:base ()] in
  assert_equal (Ok (None,[])) (approval a a b);
  let merge ?tree tip = git ["-c";"user.email=test@example.org";"-c";"user.name=test";
    "commit-tree";(Option.value tree ~default:tip)^"^{tree}";"-p";b;"-p";tip;"-m";"merge"] in
  assert_equal (Ok (Some feedback,[b;feedback])) (approval b feedback (merge feedback));
  assert_bool "valid feedback parents cannot authorize a rollback tree"
    (Result.is_error (approval b feedback (merge ~tree:rollback feedback)));
  assert_bool "ungraded approval work" (Result.is_error (approval b rollback (merge rollback)));
  assert_bool "missing approval despite reachable grade" (Result.is_error
    (Quest_map_io.check_approvals ~root ~owner:"a" ~tip:b
      ["code",Quest_map.Revision b;"gate",Quest_map.Approval (Some feedback)]));
  assert_equal (Ok false) (Quest_map_io.ancestry ~root b a);
  assert_bool "missing object is not a negative ancestry result"
    (Result.is_error (Quest_map_io.ancestry ~root (String.make 40 '0') b))

let case_assembled _ =
  let open Quest_map in
  let spec = reviewed_spec () in
  let spec = {spec with quests=List.map (fun q -> match q.q_slug with
    | "b" -> {q with q_depends_on=[]}
    | "c" -> {q with q_depends_on=["a";"b"]}
    | _ -> q) spec.quests} in
  let a = {owner="a";wave=1;event_id=2;merge="ma";parents=["base";"ta"];
           tip=Some "ta";nodes=["build",Revision "ra"]} in
  let b = {a with owner="b";event_id=3;merge="mb";parents=["ma";"tb"];
           tip=Some "tb";nodes=["run",Revision "rb"]} in
  let proof = {opened=4;completed=5;number=1;checked="mb";topology=graph_digest spec} in
  let eligible ?(receipt=Some proof) ?(head="mb") ?(wave=2) rows =
    terminal_eligibility ~external_states:[] ~spec ~terminal:"c" ~wave ~base:"base" ~head ~active:true
      ~unlocked:false ~proof:receipt rows |> Result.is_ok in
  assert_bool "assembled" (eligible [a;b]);
  let extra = {(List.hd spec.quests) with q_slug="middle";q_depends_on=[]} in
  let extended = {spec with quests=extra::spec.quests} in
  assert_bool "missing middle despite connected parents"
    (Result.is_error (assembled ~external_states:[] ~spec:extended ~through:1
       ~base:"base" ~head:"mb" [a;b]));
  let ext = {spec with quests={extra with q_depends_on=["outside"]}::spec.quests} in
  let valid external_states = Result.is_ok (schedule ~external_states ext) in
  assert_bool "resolved external" (valid ["outside",Dep_ref.Resolved Landed]);
  List.iter (fun facts -> assert_bool "external required" (not (valid facts)))
    [[];["outside",Dep_ref.Unknown_target];["outside",Dep_ref.Resolved Canceled]];
  List.iter (fun rows -> assert_bool "invalid chain" (not (eligible rows)))
    [[b];[a;a;b];[a;{b with parents=["base";"tb"]}];[a;{b with parents=["ma";"ta"]}];
     [a;{b with wave=2}];[a;{b with event_id=6}];[a;{b with nodes=[]}]];
  assert_bool "wrong wave" (not (eligible ~wave:3 [a;b]));
  assert_bool "stale HEAD" (not (eligible ~head:"other" [a;b]));
  assert_bool "missing receipt" (not (eligible ~receipt:None [a;b]));
  List.iter (fun receipt -> assert_bool "bad proof" (not (eligible ~receipt:(Some receipt) [a;b])))
    [{proof with checked="old"};{proof with number=2};{proof with topology="old"};
     {proof with completed=3}];
  let feedback = {b with nodes=["approve",Approval None]} in
  assert_bool "feedback merge" (eligible [a;feedback]);
  let approval = {feedback with merge="ma";tip=None;parents=[]} in
  assert_bool "commitless approval" (eligible ~head:"ma"
    ~receipt:(Some {proof with checked="ma"}) [a;approval])

let suite =
  "quest_map" >::: [
    "case_landing" >:: case_landing;
    "case_graded_tip" >:: case_graded_tip;
    "case_assembled" >:: case_assembled;
    "case_combined" >:: case_combined;
    "case_policy" >:: case_policy;
    "case_reconcile_stacked_status_and_commitless_human_quests" >:: case_reconcile_stacked_status_and_commitless_human_quests;
    "case_graph_digest_canonical_and_renderers" >:: case_graph_digest_canonical_and_renderers;
    "case_cross_repo_check_and_wave_diagnostics" >:: case_cross_repo_check_and_wave_diagnostics;
    "case_cross_repo_dep_parse_and_mermaid" >:: case_cross_repo_dep_parse_and_mermaid;
    "case_parse_valid_and_statuses" >:: case_parse_valid_and_statuses;
    "case_valid_parallel_wave_group_all_cases" >:: case_valid_parallel_wave_group_all_cases;
    "case_downstream_dependents" >:: case_downstream_dependents;
    "case_parse_invalid_and_reserved" >:: case_parse_invalid_and_reserved;
    "case_rewrite_map_status_json" >:: case_rewrite_map_status_json;
    "case_predictor_waves_and_lifecycle" >:: case_predictor_waves_and_lifecycle;
    "case_globs_and_overlap_files" >:: case_globs_and_overlap_files;
    "case_check_overlap_and_cycle_and_warnings" >:: case_check_overlap_and_cycle_and_warnings;
    "case_renderers" >:: case_renderers;
    "case_map_lifecycle_override_and_blast_radius_check" >:: case_map_lifecycle_override_and_blast_radius_check;
    "case_shared_context_valid_and_renderers" >:: case_shared_context_valid_and_renderers;
    "case_shared_context_invalid" >:: case_shared_context_invalid;
    "case_applicative_multi_error_accumulation" >:: case_applicative_multi_error_accumulation;
    "case_map_events_fold_unlock_and_merge_drift" >:: case_map_events_fold_unlock_and_merge_drift;
    "case_map_chapters_decode_check_and_sqlite_engine_migration" >:: case_map_chapters_decode_check_and_sqlite_engine_migration;
    QCheck_ounit.to_ounit2_test law_globs_overlap_symmetric;
    QCheck_ounit.to_ounit2_test law_globs_overlap_reflexive;
    QCheck_ounit.to_ounit2_test law_waves_cover_acyclic_runnable;
    QCheck_ounit.to_ounit2_test law_cycle_detected;
    QCheck_ounit.to_ounit2_test law_shared_context_roundtrip;
    QCheck_ounit.to_ounit2_test law_unlock_iff_launchable_manual;
  ]

let () = run_test_tt_main suite
