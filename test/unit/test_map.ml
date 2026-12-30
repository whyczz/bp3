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

let case_desk_merge_in_progress_blocks_ready_for_gate _ =
  let spec = must_parse {|{
    "version": 1, "id": "m-mip", "title": "MIP", "tldr": "t", "context": "c", "status": "proposed",
    "tracks": [{"id": "t1", "title": "T1"}],
    "quests": [{"slug": "q1", "track": "t1", "summary": "s", "owns": ["src/**"]}]
  }|} in
  let events = [
    mk_ev ~id:1 ~edge:"start" ~wave:1 ();
    mk_ev ~id:2 ~edge:"quest_merged" ~wave:1 ~quest:"q1" ~sha:"sha1" ();
  ] in
  let base_facts = {
    Quest_map.empty_facts with
    lf_quest_states = [ ("q1", Quest_map.Landed_in_map) ];
    lf_map_branch = Some "map/m-mip";
    lf_runtime_status = Some Quest_map.Map_active;
    lf_current_wave = Some 1;
    lf_map_events = events;
    lf_merge_verified = [ ("sha1", true) ];
  } in
  let dm = {
    Quest_map.dm_desk = "/tmp/desk-m-mip";
    dm_head = Some "aaaa11112222";
    dm_merge_head = "bbbb333344445555";
    dm_unmerged_files = [ "src/learning/dune"; "src/cli/dispatch.ml" ];
  } in
  let wp_blocked = Quest_map.wave_plan spec { base_facts with lf_desk_merge = Some dm } in
  assert_bool "merge_in_progress blocks ready_for_gate" (not wp_blocked.wp_ready_for_gate);
  let j_blocked = Quest_map.wave_plan_json wp_blocked in
  let mip = Yojson.Safe.Util.(j_blocked |> member "merge_in_progress") in
  assert_equal ~printer:Fun.id "/tmp/desk-m-mip" Yojson.Safe.Util.(mip |> member "desk" |> to_string);
  assert_equal ~printer:Fun.id "bbbb333344445555" Yojson.Safe.Util.(mip |> member "merge_head" |> to_string);
  assert_equal [ "src/learning/dune"; "src/cli/dispatch.ml" ]
    Yojson.Safe.Util.(mip |> member "unmerged_files" |> to_list |> List.map to_string);
  let tbl = Quest_map.render_table_wave wp_blocked in
  assert_bool "table renders merge_in_progress" (contains_sub ~sub:"merge_in_progress:" tbl);
  assert_bool "table lists unmerged file" (contains_sub ~sub:"src/learning/dune" tbl);
  let wp_clean = Quest_map.wave_plan spec base_facts in
  assert_bool "clean desk restores ready_for_gate" wp_clean.wp_ready_for_gate;
  assert_equal `Null Yojson.Safe.Util.(Quest_map.wave_plan_json wp_clean |> member "merge_in_progress")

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
(* ---------- Migrated test/map.sh CLI/SQLite matrices via Bp3_cli (0 forks) ---------- *)

let rec mkdir_p p =
  if p = "" || p = "/" || p = "." || (try Sys.is_directory p with Sys_error _ -> false) then ()
  else begin
    mkdir_p (Filename.dirname p);
    try Unix.mkdir p 0o755 with Unix.Unix_error (Unix.EEXIST, _, _) -> ()
  end

let rec rm_rf p =
  if not (Sys.file_exists p) then ()
  else
    let is_d = try (Unix.lstat p).Unix.st_kind = Unix.S_DIR with Unix.Unix_error _ -> false in
    if is_d then begin
      (try Array.iter (fun n -> rm_rf (Filename.concat p n)) (Sys.readdir p) with Sys_error _ -> ());
      (try Unix.rmdir p with Unix.Unix_error _ -> ())
    end else
      (try Unix.unlink p with Unix.Unix_error _ -> ())

let write_file p s =
  mkdir_p (Filename.dirname p);
  let oc = open_out_bin p in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> output_string oc s)

let with_tmp_dir prefix f =
  let d = Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "%s-%d-%d" prefix (Unix.getpid ()) (Random.int 1_000_000)) in
  mkdir_p d;
  Fun.protect ~finally:(fun () -> rm_rf d) (fun () -> f d)

let mk_stub_repo dir =
  mkdir_p (Filename.concat dir ".git/objects");
  write_file (Filename.concat dir ".git/HEAD") "ref: refs/heads/master\n";
  write_file (Filename.concat dir "plans/default.yaml")
    "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\nland: auto\n"

let mk_quest_json ?(status = "proposed") ?(bump = "minor") slug =
  Printf.sprintf
    {|{"version":1,"quest":"%s","status":"%s","date":"2026-11-30","title":"%s","tldr":"t","bump":"%s","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"direct","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}|}
    slug status slug bump

let err_code s =
  Yojson.Safe.Util.(Yojson.Safe.from_string s |> member "error" |> member "code" |> to_string)

let case_bp3_cli_map_fsm_and_check_matrix _ =
  with_tmp_dir "bp3-map-unit" (fun work ->
      let repo = Filename.concat work "repo" in
      let db = Filename.concat work "bp3.sqlite" in
      ignore (Grade_fixture.init_git_repo ~repo_name:"map-fx" repo);
      write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"map-fx","lifecycle":"alpha"}|};
      write_file (Filename.concat repo "docs/quests/q-ext/quest.json") (mk_quest_json ~status:"landed" "q-ext");
      List.iter (fun q -> write_file (Filename.concat repo (Printf.sprintf "docs/quests/%s/quest.json" q)) (mk_quest_json q))
        [ "q1"; "q2"; "q-manual"; "q-human"; "q3" ];
      write_file (Filename.concat repo "docs/icebox/2026-11-30-ice.json")
        {|{"version":1,"slug":"2026-11-30-ice","status":"frozen","date":"2026-11-30","promoted":null,"title":"ice"}|};
      let demo_map = {|{
        "version": 1, "id": "demo", "title": "Demo Map",
        "tldr": "Two waves plus manual, human-actor, planned, and icebox.",
        "context": "CLI FSM matrix.", "status": "proposed", "overlap_files": ["README.md"],
        "tracks": [{"id": "core", "title": "Track 0"}, {"id": "ops", "title": "Track 1"}],
        "quests": [
          {"slug": "q1", "label": "0.1", "track": "core", "summary": "Core", "depends_on": ["q-ext"], "owns": ["src/core/**", "README.md"]},
          {"slug": "q2", "label": "1.1", "track": "ops", "summary": "Ops", "depends_on": [], "owns": ["src/ops/**", "README.md"]},
          {"slug": "q-manual", "label": "1.0", "track": "ops", "manual": true, "summary": "HW", "depends_on": [], "owns": ["MINI.md"]},
          {"slug": "q-human", "label": "1.2", "track": "ops", "summary": "AV", "depends_on": [], "owns": ["AV.md"]},
          {"slug": "q-planned", "label": "1.3", "track": "ops", "summary": "Future", "depends_on": [], "owns": ["src/future/**"]},
          {"slug": "q3", "label": "0.2", "track": "core", "summary": "Follow", "depends_on": ["q1", "q-human"], "owns": ["src/app/**"]},
          {"slug": "q-ice", "label": "2.0", "track": "ops", "summary": "Ice", "depends_on": ["q3"], "owns": [], "icebox": ["docs/icebox/2026-11-30-ice.json"], "trigger": "disk > 10GB"}
        ]
      }|} in
      write_file (Filename.concat repo "docs/maps/demo/map.json") demo_map;
      ignore (Grade_fixture.git_commit_all repo "add demo map");
      let run ?(extra = []) argv =
        Bp3_cli.run_captured ~cwd:repo ~env:(extra @ [ ("BP3_ROOT", repo); ("BP3_DB", db) ]) argv in
      (* Before start: zero-arg map r refuses E_NOT_FOUND *)
      let r0 = run [ "map"; "r" ] in
      assert_equal 2 r0.exit_code;
      assert_equal ~printer:Fun.id "E_NOT_FOUND" (err_code r0.stdout);
      (* map start activates in SQLite, idempotent, leaves map.json proposed *)
      let rs1 = run [ "map"; "start"; "demo" ] in
      assert_equal 0 rs1.exit_code;
      let j1 = Yojson.Safe.from_string rs1.stdout in
      assert_equal "active" Yojson.Safe.Util.(j1 |> member "status" |> to_string);
      assert_equal false Yojson.Safe.Util.(j1 |> member "idempotent" |> to_bool);
      let rs2 = run [ "map"; "start"; "demo" ] in
      assert_equal 0 rs2.exit_code;
      assert_equal true Yojson.Safe.Util.(Yojson.Safe.from_string rs2.stdout |> member "idempotent" |> to_bool);
      (* list / ls / r / read / table / diagram *)
      assert_equal 0 (run [ "map"; "list" ]).exit_code;
      assert_equal 0 (run [ "map"; "ls" ]).exit_code;
      assert_equal ~printer:Fun.id "demo" (String.trim (run [ "map"; "list"; "--format=list" ]).stdout);
      assert_bool "list table" (contains_sub ~sub:"demo" (run [ "map"; "list"; "--format"; "table" ]).stdout);
      List.iter (fun args ->
          let r = run args in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (err_code r.stdout))
        [ [ "map"; "list"; "--format=json"; "--format"; "table" ];
          [ "map"; "r"; "demo"; "--format=list" ];
          [ "map"; "r"; "demo"; "--format"; "json"; "--format=table" ];
          [ "map"; "check"; "demo"; "--format"; "list" ];
          [ "map"; "wave"; "demo"; "--format=list" ];
          [ "map"; "diagram"; "demo"; "--format"; "list" ];
          [ "release"; "--map"; "demo"; "--dry-run"; "--format=list" ];
          [ "release"; "--map"; "demo"; "--dry-run"; "--format"; "json"; "--format=table" ] ];
      let rr = run [ "map"; "r" ] in
      assert_equal 0 rr.exit_code;
      let jrr = Yojson.Safe.from_string rr.stdout in
      assert_equal `Null Yojson.Safe.Util.(jrr |> member "map" |> member "shared_context");
      assert_equal 0 (run [ "map"; "read" ]).exit_code;
      assert_bool "r table" (contains_sub ~sub:"q1" (run [ "map"; "r"; "--format"; "table" ]).stdout);
      assert_bool "diagram ascii" (contains_sub ~sub:"map demo diagram" (run [ "map"; "diagram"; "demo"; "--format"; "ascii" ]).stdout);
      assert_bool "diagram mermaid" (contains_sub ~sub:"graph LR" (run [ "map"; "diagram"; "demo"; "--format"; "mermaid" ]).stdout);
      let rdj = run [ "map"; "diagram"; "demo"; "--format"; "json" ] in
      assert_equal 0 rdj.exit_code;
      assert_equal [] Yojson.Safe.Util.(Yojson.Safe.from_string rdj.stdout |> member "shared_diagrams" |> to_list);
      (* check & wave + unlock human guard *)
      assert_equal 0 (run [ "map"; "check" ]).exit_code;
      let rw = run [ "map"; "wave" ] in
      assert_equal 0 rw.exit_code;
      let jw = Yojson.Safe.from_string rw.stdout in
      let slugs k = Yojson.Safe.Util.(jw |> member k |> to_list |> List.map (fun x -> x |> member "slug" |> to_string)) in
      assert_equal [ "q-human"; "q1"; "q2" ] (slugs "launchable");
      assert_equal [ "q-manual" ] (slugs "manual_ready");
      let ru_bad = run [ "map"; "unlock"; "demo"; "--quest"; "q-manual"; "--reason"; "ready" ] in
      assert_equal 1 ru_bad.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code ru_bad.stdout);
      let ru_ok = run ~extra:[ ("BP3_DECIDER", "human") ] [ "map"; "unlock"; "demo"; "--quest"; "q-manual"; "--reason"; "hw up" ] in
      assert_equal 0 ru_ok.exit_code;
      let jw2 = Yojson.Safe.from_string (run [ "map"; "wave"; "demo" ]).stdout in
      assert_equal [] Yojson.Safe.Util.(jw2 |> member "manual_ready" |> to_list);
      (* Ambiguous active maps -> E_AMBIGUOUS_MAP; cancel is terminal *)
      write_file (Filename.concat repo "docs/maps/demo2/map.json")
        (Str.global_replace (Str.regexp_string "\"id\": \"demo\"") "\"id\": \"demo2\"" demo_map);
      ignore (Grade_fixture.git_commit_all repo "add demo2 map");
      assert_equal 0 (run [ "map"; "start"; "demo2" ]).exit_code;
      let ramb = run [ "map"; "r" ] in
      assert_equal 2 ramb.exit_code;
      assert_equal ~printer:Fun.id "E_AMBIGUOUS_MAP" (err_code ramb.stdout);
      assert_equal 0 (run [ "map"; "r"; "demo" ]).exit_code;
      assert_equal 0 (run [ "map"; "cancel"; "demo2"; "--reason"; "drop" ]).exit_code;
      let rres = run [ "map"; "start"; "demo2" ] in
      assert_equal 1 rres.exit_code;
      assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (err_code rres.stdout);
      rm_rf (Filename.concat repo "docs/maps/demo2");
      (* --partial removed (E_USAGE exit 2); release --map without human -> E_HUMAN_REQUIRED *)
      let rpart = run ~extra:[ ("BP3_DECIDER", "human") ] [ "release"; "--map"; "demo"; "--partial"; "--no-gh" ] in
      assert_equal 2 rpart.exit_code;
      assert_equal ~printer:Fun.id "E_USAGE" (err_code rpart.stdout);
      let rnoh = run [ "release"; "--map"; "demo"; "--no-gh" ] in
      assert_equal 1 rnoh.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code rnoh.stdout);
      (* Same-wave owns overlap outside overlap_files -> E_OWNS_OVERLAP on check & wave *)
      write_file (Filename.concat repo "docs/maps/demo/map.json")
        (Str.global_replace (Str.regexp_string "\"src/ops/**\"") "\"src/ops/**\", \"src/core/types.ml\"" demo_map);
      let rov_c = run [ "map"; "check"; "demo" ] in
      assert_equal 1 rov_c.exit_code;
      assert_bool "check overlap" (contains_sub ~sub:"E_OWNS_OVERLAP" rov_c.stdout);
      let rov_w = run [ "map"; "wave"; "demo" ] in
      assert_equal 1 rov_w.exit_code;
      assert_bool "wave overlap" (contains_sub ~sub:"E_OWNS_OVERLAP" rov_w.stdout);
      write_file (Filename.concat repo "docs/maps/demo/map.json") demo_map;
      (* Blocked quest starves downstream & guards map cancel with E_HUMAN_REQUIRED *)
      assert_equal 0 (run [ "q"; "c"; "--file"; "docs/quests/q1/quest.json" ]).exit_code;
      assert_equal 0 (run [ "q"; "q1"; "n"; "n1"; "e"; "block"; "--reason"; "wait" ]).exit_code;
      let rcan_blk = run [ "map"; "cancel"; "demo"; "--reason"; "abort" ] in
      assert_equal 1 rcan_blk.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code rcan_blk.stdout);
      assert_equal 0 (run ~extra:[ ("BP3_DECIDER", "human") ] [ "q"; "q1"; "n"; "n1"; "e"; "resume"; "--reason"; "go" ]).exit_code;
      (* W_ICEBOX_PROMOTED + --fast parity + --fast refusal on non-reads *)
      write_file (Filename.concat repo "docs/icebox/2026-11-30-ice.json")
        {|{"version":1,"slug":"2026-11-30-ice","status":"promoted","date":"2026-11-30","promoted":"docs/quests/q-ice/quest.json","title":"ice"}|};
      assert_bool "W_ICEBOX_PROMOTED" (contains_sub ~sub:"W_ICEBOX_PROMOTED" (run [ "map"; "check"; "demo" ]).stdout);
      let rfast = run [ "map"; "r"; "demo"; "--fast" ] in
      assert_equal 0 rfast.exit_code;
      assert_equal [] Yojson.Safe.Util.(Yojson.Safe.from_string rfast.stdout |> member "warnings" |> to_list);
      assert_equal (run [ "map"; "r"; "demo"; "--format"; "table" ]).stdout
        (run [ "map"; "r"; "demo"; "--format"; "table"; "--fast" ]).stdout;
      List.iter (fun args ->
          let r = run ("map" :: args) in
          assert_equal 2 r.exit_code;
          assert_equal ~printer:Fun.id "E_USAGE" (err_code r.stdout))
        [ [ "r"; "demo"; "--fast"; "--fast" ]; [ "check"; "demo"; "--fast" ];
          [ "wave"; "demo"; "--fast" ]; [ "diagram"; "demo"; "--fast" ]; [ "list"; "--fast" ] ];
      (* --file check with reordered keys matches canonical graph_digest + refusals *)
      let copy_path = "docs/maps/demo/map.red-ink.json" in
      write_file (Filename.concat repo copy_path) demo_map;
      let ck_co = Yojson.Safe.from_string (run [ "map"; "check"; "demo" ]).stdout in
      let ck_fi = Yojson.Safe.from_string (run [ "map"; "check"; "demo"; "--file"; copy_path ]).stdout in
      let dig j = Yojson.Safe.Util.(j |> member "graph_digest" |> to_string) in
      assert_equal ~printer:Fun.id (dig ck_co) (dig ck_fi);
      assert_equal 0 (run [ "map"; "check"; "--file"; copy_path ]).exit_code;
      assert_equal 2 (run [ "map"; "check"; "demo"; "--branch"; "master"; "--file"; copy_path ]).exit_code;
      assert_equal 1 (run [ "map"; "check"; "wrong-slug"; "--file"; copy_path ]).exit_code;
      assert_equal 2 (run [ "map"; "check"; "demo"; "--file"; "docs/maps/demo/missing.json" ]).exit_code)

let case_bp3_cli_map_shared_context_lifecycle_and_xrepo _ =
  with_tmp_dir "bp3-map-sc-unit" (fun work ->
      let db = Filename.concat work "bp3.sqlite" in
      (* 1. Lifecycle override + blast_radius enforcement in prod repo *)
      let lcrepo = Filename.concat work "lc" in
      mk_stub_repo lcrepo;
      write_file (Filename.concat lcrepo "backpack.json") {|{"version":1,"repo":"lc-fx","lifecycle":"prod"}|};
      write_file (Filename.concat lcrepo "docs/quests/lq1/quest.json") (mk_quest_json "lq1");
      write_file (Filename.concat lcrepo "docs/maps/lc-alpha/map.json")
        {|{"version":1,"id":"lc-alpha","title":"A","tldr":"t","context":"c","status":"proposed","lifecycle":"alpha","tracks":[{"id":"c","title":"C"}],"quests":[{"slug":"lq1","track":"c","summary":"s"}]}|};
      write_file (Filename.concat lcrepo "docs/maps/lc-beta/map.json")
        {|{"version":1,"id":"lc-beta","title":"B","tldr":"t","context":"c","status":"proposed","lifecycle":"beta","tracks":[{"id":"c","title":"C"}],"quests":[{"slug":"lq1","track":"c","summary":"s"}]}|};
      let run_lc argv = Bp3_cli.run_captured ~cwd:lcrepo ~env:[ ("BP3_ROOT", lcrepo); ("BP3_DB", db) ] argv in
      let r_la = run_lc [ "map"; "r"; "lc-alpha" ] in
      assert_equal 0 r_la.exit_code;
      assert_equal "alpha" Yojson.Safe.Util.(Yojson.Safe.from_string r_la.stdout |> member "effective_lifecycle" |> to_string);
      assert_equal "map" Yojson.Safe.Util.(Yojson.Safe.from_string r_la.stdout |> member "lifecycle_source" |> to_string);
      assert_bool "diagram lifecycle tag" (contains_sub ~sub:"lifecycle:alpha(map)" (run_lc [ "map"; "diagram"; "lc-alpha"; "--format"; "ascii" ]).stdout);
      assert_equal 0 (run_lc [ "map"; "check"; "lc-alpha" ]).exit_code;
      let r_lb = run_lc [ "map"; "check"; "lc-beta" ] in
      assert_equal 1 r_lb.exit_code;
      assert_bool "lc-beta requires blast_radius" (contains_sub ~sub:"E_INVALID_SPEC" r_lb.stdout);
      (* 2. shared_context valid renderers + invalid shape refusals *)
      let sc_base = {|{
        "version":1,"id":"sc-demo","title":"SC","tldr":"t","context":"c","status":"proposed","lifecycle":"alpha",
        "shared_context":{"prose":"OSI layers.","diagrams":[{"title":"Stack","format":"ascii","lines":["L3","  L2","L1"]}],"metadata":{"lifecycle":"alpha","pipelines":[{"a":1},{"b":2}]}},
        "tracks":[{"id":"c","title":"C"}],"quests":[{"slug":"lq1","track":"c","summary":"s","owns":["src/**"]}]
      }|} in
      write_file (Filename.concat lcrepo "docs/maps/sc-demo/map.json") sc_base;
      assert_equal 0 (run_lc [ "map"; "check"; "sc-demo" ]).exit_code;
      let sc_tbl = (run_lc [ "map"; "r"; "sc-demo"; "--format"; "table" ]).stdout in
      assert_bool "table prose" (contains_sub ~sub:"OSI layers." sc_tbl);
      assert_bool "table metadata" (contains_sub ~sub:"pipelines: [2 items]" sc_tbl);
      let sc_mmd = (run_lc [ "map"; "diagram"; "sc-demo"; "--format"; "mermaid" ]).stdout in
      assert_bool "mermaid comment" (contains_sub ~sub:"%% shared_diagram [ascii]: Stack" sc_mmd);
      assert_bool "mermaid no raw ascii" (not (contains_sub ~sub:"L3" sc_mmd));
      List.iter (fun bad ->
          let s = Printf.sprintf {|{"version":1,"id":"sc-bad","title":"SC","tldr":"t","context":"c","status":"proposed","shared_context":%s,"tracks":[{"id":"c","title":"C"}],"quests":[]}|} bad in
          write_file (Filename.concat lcrepo "docs/maps/sc-bad/map.json") s;
          let r = run_lc [ "map"; "check"; "sc-bad" ] in
          assert_equal 1 r.exit_code;
          assert_equal ~printer:Fun.id "E_INVALID_SPEC" (err_code r.stdout))
        [ {|{"diagram":[]}|};
          {|{"diagrams":[{"title":"Bad","format":"svg","lines":["a"]}]}|};
          {|{"diagrams":[{"title":"Bad","format":"ascii","lines":["   "]}]}|};
          {|{"metadata":["not-an-object"]}|} ];
      (* 3. Cross-repo <repo>:<slug> resolution *)
      let sib = Filename.concat work "sib-margin" in
      mk_stub_repo sib;
      write_file (Filename.concat sib "docs/quests/sib-canvas/quest.json") (mk_quest_json ~status:"proposed" "sib-canvas");
      write_file (Filename.concat sib "docs/quests/sib-landed/quest.json") (mk_quest_json ~status:"landed" "sib-landed");
      write_file (Filename.concat sib "docs/maps/sib-map-landed/map.json")
        {|{"version":1,"id":"sib-map-landed","title":"M","tldr":"t","context":"c","status":"landed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"sq1","track":"t","summary":"s","owns":["a"]}]}|};
      write_file (Filename.concat sib "docs/quests/sib-ambig/quest.json") (mk_quest_json "sib-ambig");
      write_file (Filename.concat sib "docs/maps/sib-ambig/map.json")
        {|{"version":1,"id":"sib-ambig","title":"A","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"sq1","track":"t","summary":"s","owns":["a"]}]}|};
      let xrepo = Filename.concat work "xrepo" in
      mk_stub_repo xrepo;
      write_file (Filename.concat xrepo "backpack.json") {|{"version":1,"repo":"xrepo","lifecycle":"alpha","execution":{"gate":"true"}}|};
      List.iter (fun q -> write_file (Filename.concat xrepo (Printf.sprintf "docs/quests/%s/quest.json" q)) (mk_quest_json q))
        [ "xq-ready"; "xq-wait"; "xq-mapdep" ];
      write_file (Filename.concat xrepo "docs/maps/xrepo-demo/map.json")
        {|{"version":1,"id":"xrepo-demo","title":"X","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"xq-ready","track":"t","summary":"a","depends_on":["sib-margin:sib-landed"],"owns":["src/a/**"]},{"slug":"xq-mapdep","track":"t","summary":"b","depends_on":["sib-margin:sib-map-landed"],"owns":["src/b/**"]},{"slug":"xq-wait","track":"t","summary":"c","depends_on":["sib-margin:sib-canvas"],"owns":["src/c/**"]}]}|};
      write_file (Filename.concat xrepo "docs/maps/xrepo-err/map.json")
        {|{"version":1,"id":"xrepo-err","title":"E","tldr":"t","context":"c","status":"proposed","tracks":[{"id":"t","title":"T"}],"quests":[{"slug":"xq-ready","track":"t","summary":"a","depends_on":["ghost-repo:foo"],"owns":["src/a/**"]},{"slug":"xq-wait","track":"t","summary":"b","depends_on":["sib-margin:sib-ambig"],"owns":["src/b/**"]}]}|};
      let run_x argv = Bp3_cli.run_captured ~cwd:xrepo ~env:[ ("BP3_ROOT", xrepo); ("BP3_DB", db) ] argv in
      assert_equal 0 (run_x [ "repo"; "add"; sib; "--name"; "sib-margin" ]).exit_code;
      let xck = run_x [ "map"; "check"; "xrepo-demo" ] in
      assert_equal 0 xck.exit_code;
      assert_bool "W_EXTERNAL_UNLANDED" (contains_sub ~sub:"W_EXTERNAL_UNLANDED" xck.stdout);
      let xerr = run_x [ "map"; "check"; "xrepo-err" ] in
      assert_equal 1 xerr.exit_code;
      assert_bool "E_MISSING_REPO" (contains_sub ~sub:"E_MISSING_REPO" xerr.stdout);
      assert_bool "E_AMBIGUOUS_DEP" (contains_sub ~sub:"E_AMBIGUOUS_DEP" xerr.stdout);
      (* Land sib-canvas -> xq-wait unlocks! *)
      write_file (Filename.concat sib "docs/quests/sib-canvas/quest.json") (mk_quest_json ~status:"landed" "sib-canvas");
      let xwv = Yojson.Safe.from_string (run_x [ "map"; "wave"; "xrepo-demo" ]).stdout in
      let ls = Yojson.Safe.Util.(xwv |> member "launchable" |> to_list |> List.map (fun x -> x |> member "slug" |> to_string)) in
      assert_equal [ "xq-mapdep"; "xq-ready"; "xq-wait" ] (List.sort String.compare ls))

let git_cmd dir args =
  let out, code = Gitx.run_capture ~merge_stderr:true ("git" :: "-C" :: dir :: args) in
  (String.trim out, code)

let git_ok dir args =
  let out, code = git_cmd dir args in
  if code <> 0 then
    assert_failure (Printf.sprintf "git %s failed (%d): %s" (String.concat " " args) code out);
  out

let case_bp3_cli_map_conflict_resolution_and_recovery_matrix _ =
  with_tmp_dir "bp3-map-conflict" (fun work ->
      let repo = Filename.concat work "repo" in
      let desks = Filename.concat work "desks" in
      let db = Filename.concat work "bp3.sqlite" in
      mkdir_p repo;
      mkdir_p desks;
      ignore (git_ok repo [ "init"; "-q"; "-b"; "master" ]);
      ignore (git_ok repo [ "config"; "user.email"; "t@t.t" ]);
      ignore (git_ok repo [ "config"; "user.name"; "t" ]);
      write_file (Filename.concat repo "backpack.json") {|{"version":1,"repo":"conflict-fx","lifecycle":"alpha"}|};
      write_file (Filename.concat repo "plans/default.yaml")
        "goal_type: default\nmax_cycles: 1\ngrade:\n  required: true\nland: auto\n";
      write_file (Filename.concat repo "src/learning/dune")
        "(library\n (name learning)\n (modules\n  core\n  review))\n";
      write_file (Filename.concat repo "src/cli/dispatch.ml")
        "let old_helper () = \"legacy\"\nlet dispatch = function\n  | \"overview\" -> old_helper ()\n  | _ -> \"err\"\n";
      List.iter (fun q ->
          write_file (Filename.concat repo (Printf.sprintf "docs/quests/%s/quest.json" q))
            (mk_quest_json q))
        [ "w1a"; "w1b"; "w2a"; "w2b"; "w3a"; "w3b" ];
      write_file (Filename.concat repo "docs/maps/demo/map.json") {|{
        "version": 1, "id": "demo", "title": "Conflict Matrix",
        "tldr": "Tests additive, semantic, contradictory, gate-fail, and interrupted merge recovery.",
        "context": "Ticket #155", "status": "proposed",
        "overlap_files": ["src/learning/dune", "src/cli/dispatch.ml"],
        "tracks": [{"id": "a", "title": "A"}, {"id": "b", "title": "B"}],
        "quests": [
          {"slug": "w1a", "track": "a", "summary": "Add benchmark", "depends_on": [], "owns": ["src/learning/dune", "src/a/**"]},
          {"slug": "w1b", "track": "b", "summary": "Add compass", "depends_on": [], "owns": ["src/learning/dune", "src/b/**"]},
          {"slug": "w2a", "track": "a", "summary": "Add workspace_json", "depends_on": ["w1a", "w1b"], "owns": ["src/cli/dispatch.ml"]},
          {"slug": "w2b", "track": "b", "summary": "Use Understanding.overview", "depends_on": ["w1a", "w1b"], "owns": ["src/cli/dispatch.ml"]},
          {"slug": "w3a", "track": "a", "summary": "Contract A", "depends_on": ["w2a", "w2b"], "owns": ["src/cli/dispatch.ml"]},
          {"slug": "w3b", "track": "b", "summary": "Contradictory B", "depends_on": ["w2a", "w2b"], "owns": ["src/cli/dispatch.ml"]}
        ]
      }|};
      ignore (git_ok repo [ "add"; "-A" ]);
      ignore (git_ok repo [ "commit"; "-qm"; "init" ]);
      let run_in dir argv =
        Bp3_cli.run_captured ~cwd:dir
          ~env:[ ("BP3_ROOT", dir); ("BP3_DB", db); ("BP3_DESKS_DIR", desks) ] argv in
      let run argv = run_in repo argv in
      let r_md = run [ "harness"; "desk"; "prepare"; "--map"; "demo" ] in
      assert_equal 0 r_md.exit_code;
      let mdesk = Yojson.Safe.Util.(Yojson.Safe.from_string r_md.stdout |> member "path" |> to_string) in
      let land_quest q edit_fn msg =
        let rq = run [ "q"; "c"; q; "--file"; Printf.sprintf "docs/quests/%s/quest.json" q;
                       "--prepare-desk"; "--base"; "map/demo" ] in
        assert_equal ~msg:("init " ^ q ^ ": " ^ rq.stdout) 0 rq.exit_code;
        let qdesk = Yojson.Safe.Util.(Yojson.Safe.from_string rq.stdout |> member "desk" |> to_string) in
        edit_fn qdesk;
        ignore (git_ok qdesk [ "add"; "-A" ]);
        ignore (git_ok qdesk [ "commit"; "-qm"; msg ]);
        let sha = git_ok qdesk [ "rev-parse"; "HEAD" ] in
        let rh = run_in qdesk [ "q"; q; "n"; "n1"; "e"; "handoff"; "--commit"; sha; "--reason"; "done" ] in
        assert_equal ~msg:("handoff " ^ q ^ ": " ^ rh.stdout) 0 rh.exit_code;
        (qdesk, sha) in
      let merged_event_count q =
        let rr = run [ "map"; "r"; "demo" ] in
        assert_equal 0 rr.exit_code;
        Yojson.Safe.Util.(Yojson.Safe.from_string rr.stdout |> member "map_events" |> to_list)
        |> List.filter (fun e ->
             Yojson.Safe.Util.(e |> member "edge" |> to_string) = "quest_merged"
             && Yojson.Safe.Util.(e |> member "quest" |> to_string_option) = Some q)
        |> List.length in

      (* --- Wave 1: Additive overlap conflict (benchmark vs compass in src/learning/dune) + interrupted merge recovery --- *)
      let _, _w1a_sha = land_quest "w1a" (fun d ->
          write_file (Filename.concat d "src/learning/dune")
            "(library\n (name learning)\n (modules\n  core\n  review\n  benchmark))\n")
        "feat(w1a): add benchmark module" in
      let _, w1b_sha = land_quest "w1b" (fun d ->
          write_file (Filename.concat d "src/learning/dune")
            "(library\n (name learning)\n (modules\n  core\n  review\n  compass))\n")
        "feat(w1b): add compass module" in
      ignore (git_ok mdesk [ "merge"; "--no-ff"; "-qm"; "merge w1a"; "quest/w1a" ]);
      let m_w1a = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      assert_equal 0 (run [ "map"; "merged"; "demo"; "--quest"; "w1a"; "--commit"; m_w1a; "--reason"; "clean merge w1a" ]).exit_code;
      (* Merging w1b hits a real Git conflict on src/learning/dune *)
      let _, mc1 = git_cmd mdesk [ "merge"; "--no-ff"; "quest/w1b" ] in
      assert_bool "expected real git conflict on w1b" (mc1 <> 0);
      (* Interrupted BEFORE commit: map wave reports merge_in_progress + unmerged_files; merged & wave-pass refuse E_MERGE_CONFLICT *)
      let rw_mip = run [ "map"; "wave"; "demo" ] in
      assert_equal 0 rw_mip.exit_code;
      let j_mip = Yojson.Safe.from_string rw_mip.stdout in
      assert_equal false Yojson.Safe.Util.(j_mip |> member "ready_for_gate" |> to_bool);
      assert_equal [ "src/learning/dune" ]
        Yojson.Safe.Util.(j_mip |> member "merge_in_progress" |> member "unmerged_files" |> to_list |> List.map to_string);
      assert_equal ~printer:Fun.id w1b_sha
        Yojson.Safe.Util.(j_mip |> member "merge_in_progress" |> member "merge_head" |> to_string);
      let r_mc = run [ "map"; "merged"; "demo"; "--quest"; "w1b"; "--commit"; m_w1a; "--reason"; "too early" ] in
      assert_equal 1 r_mc.exit_code;
      assert_equal ~printer:Fun.id "E_MERGE_CONFLICT" (err_code r_mc.stdout);
      assert_equal 0 (merged_event_count "w1b");
      let r_wpc = run [ "map"; "wave-pass"; "demo"; "--wave"; "1"; "--commit"; m_w1a; "--reason"; "too early" ] in
      assert_equal 1 r_wpc.exit_code;
      assert_equal ~printer:Fun.id "E_MERGE_CONFLICT" (err_code r_wpc.stdout);
      (* Resolve additive conflict keeping BOTH modules, commit 2-parent merge preserving graded history *)
      write_file (Filename.concat mdesk "src/learning/dune")
        "(library\n (name learning)\n (modules\n  core\n  review\n  benchmark\n  compass))\n";
      ignore (git_ok mdesk [ "add"; "src/learning/dune" ]);
      ignore (git_ok mdesk [ "commit"; "-qm"; "merge w1b: keep benchmark and compass in src/learning/dune" ]);
      let m_w1b = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      (* Interrupted AFTER git commit, BEFORE bp3 map merged: wave shows unrecorded:["w1b"], merge_in_progress:null *)
      let j_unrec = Yojson.Safe.from_string (run [ "map"; "wave"; "demo" ]).stdout in
      assert_equal `Null Yojson.Safe.Util.(j_unrec |> member "merge_in_progress");
      assert_equal [ "w1b" ] Yojson.Safe.Util.(j_unrec |> member "unrecorded" |> to_list |> List.map to_string);
      (* Dirty map desk refuses E_DIRTY_TREE before recording quest_merged *)
      write_file (Filename.concat mdesk "stray.tmp") "dirty\n";
      let r_dirty = run [ "map"; "merged"; "demo"; "--quest"; "w1b"; "--commit"; m_w1b; "--reason"; "dirty" ] in
      assert_equal 1 r_dirty.exit_code;
      assert_equal ~printer:Fun.id "E_DIRTY_TREE" (err_code r_dirty.stdout);
      rm_rf (Filename.concat mdesk "stray.tmp");
      (* Record once with files + rationale *)
      let r_m1b = run [ "map"; "merged"; "demo"; "--quest"; "w1b"; "--commit"; m_w1b;
                        "--reason"; "resolved src/learning/dune: kept both benchmark and compass" ] in
      assert_equal 0 r_m1b.exit_code;
      assert_equal false Yojson.Safe.Util.(Yojson.Safe.from_string r_m1b.stdout |> member "idempotent" |> to_bool);
      assert_equal 1 (merged_event_count "w1b");
      (* Interrupted AFTER record (lost reply): exact replay is idempotent with zero duplicate records; mismatched SHA refuses E_STALE_WORLD *)
      let r_dup = run [ "map"; "merged"; "demo"; "--quest"; "w1b"; "--commit"; m_w1b; "--reason"; "retry" ] in
      assert_equal 0 r_dup.exit_code;
      assert_equal true Yojson.Safe.Util.(Yojson.Safe.from_string r_dup.stdout |> member "idempotent" |> to_bool);
      assert_equal 1 (merged_event_count "w1b");
      let r_mismatch = run [ "map"; "merged"; "demo"; "--quest"; "w1b"; "--commit"; m_w1a; "--reason"; "wrong sha" ] in
      assert_equal 1 r_mismatch.exit_code;
      assert_equal ~printer:Fun.id "E_STALE_WORLD" (err_code r_mismatch.stdout);
      assert_equal 1 (merged_event_count "w1b");
      (* Wave 1 passes cleanly and unlocks Wave 2 *)
      let r_wp1 = run [ "map"; "wave-pass"; "demo"; "--wave"; "1"; "--commit"; m_w1b; "--reason"; "wave 1 verified" ] in
      assert_equal 0 r_wp1.exit_code;
      assert_equal 2 Yojson.Safe.Util.(Yojson.Safe.from_string r_wp1.stdout |> member "next_wave" |> to_int);

      (* --- Wave 2: Semantic conflict (keep workspace_json + replace old_helper with Understanding.overview) + gate-failure fix SHA guard --- *)
      let _, _ = land_quest "w2a" (fun d ->
          write_file (Filename.concat d "src/cli/dispatch.ml")
            "let old_helper () = \"legacy\"\nlet workspace_json () = \"{}\"\nlet dispatch = function\n  | \"overview\" -> old_helper ()\n  | \"workspace\" -> workspace_json ()\n  | _ -> \"err\"\n")
        "feat(w2a): add workspace_json" in
      let _, _ = land_quest "w2b" (fun d ->
          write_file (Filename.concat d "src/cli/dispatch.ml")
            "let dispatch = function\n  | \"overview\" -> Understanding.overview ()\n  | _ -> \"err\"\n")
        "feat(w2b): replace old_helper with Understanding.overview" in
      ignore (git_ok mdesk [ "merge"; "--no-ff"; "-qm"; "merge w2a"; "quest/w2a" ]);
      let m_w2a = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      assert_equal 0 (run [ "map"; "merged"; "demo"; "--quest"; "w2a"; "--commit"; m_w2a; "--reason"; "clean merge w2a" ]).exit_code;
      let _, mc2 = git_cmd mdesk [ "merge"; "--no-ff"; "quest/w2b" ] in
      assert_bool "expected semantic conflict on src/cli/dispatch.ml" (mc2 <> 0);
      (* Semantic resolution: retain workspace_json, adopt Understanding.overview, drop obsolete old_helper *)
      let resolved_dispatch =
        "let workspace_json () = \"{}\"\nlet dispatch = function\n  | \"overview\" -> Understanding.overview ()\n  | \"workspace\" -> workspace_json ()\n  | _ -> \"err\"\n" in
      write_file (Filename.concat mdesk "src/cli/dispatch.ml") resolved_dispatch;
      ignore (git_ok mdesk [ "add"; "src/cli/dispatch.ml" ]);
      ignore (git_ok mdesk [ "commit"; "-qm"; "merge w2b: retain workspace_json while adopting Understanding.overview" ]);
      let m_w2b = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      assert_equal 0 (run [ "map"; "merged"; "demo"; "--quest"; "w2b"; "--commit"; m_w2b;
                            "--reason"; "resolved src/cli/dispatch.ml semantically: kept workspace_json + Understanding.overview, dropped old_helper" ]).exit_code;
      (* Simulate gate failure -> integration fix commit -> old SHA refused E_STALE_WORLD -> new clean SHA passes *)
      write_file (Filename.concat mdesk "src/cli/dispatch.ml") (resolved_dispatch ^ "(* verified *)\n");
      ignore (git_ok mdesk [ "add"; "src/cli/dispatch.ml" ]);
      ignore (git_ok mdesk [ "commit"; "-qm"; "fix(wave2): integration gate fix" ]);
      let fix_w2 = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      let r_stale = run [ "map"; "wave-pass"; "demo"; "--wave"; "2"; "--commit"; m_w2b; "--reason"; "stale sha" ] in
      assert_equal 1 r_stale.exit_code;
      assert_equal ~printer:Fun.id "E_STALE_WORLD" (err_code r_stale.stdout);
      let r_wp2 = run [ "map"; "wave-pass"; "demo"; "--wave"; "2"; "--commit"; fix_w2; "--reason"; "wave 2 green at fix sha" ] in
      assert_equal 0 r_wp2.exit_code;
      assert_equal 3 Yojson.Safe.Util.(Yojson.Safe.from_string r_wp2.stdout |> member "next_wave" |> to_int);

      (* --- Wave 3: Contradictory contracts escalation (clean git merge --abort) + history-drop refusal --- *)
      let _, _ = land_quest "w3a" (fun d ->
          write_file (Filename.concat d "src/cli/dispatch.ml") "let mode = `Strict\n")
        "feat(w3a): strict mode" in
      let _, w3b_sha = land_quest "w3b" (fun d ->
          write_file (Filename.concat d "src/cli/dispatch.ml") "let mode = `Permissive\n")
        "feat(w3b): permissive mode" in
      ignore (git_ok mdesk [ "merge"; "--no-ff"; "-qm"; "merge w3a"; "quest/w3a" ]);
      let m_w3a = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      assert_equal 0 (run [ "map"; "merged"; "demo"; "--quest"; "w3a"; "--commit"; m_w3a; "--reason"; "clean merge w3a" ]).exit_code;
      let _, mc3 = git_cmd mdesk [ "merge"; "--no-ff"; "quest/w3b" ] in
      assert_bool "expected contradictory conflict on w3b" (mc3 <> 0);
      (* Escalation: abort unfinished merge cleanly -> merge_in_progress clears, wave-pass refuses E_NOT_READY *)
      ignore (git_ok mdesk [ "merge"; "--abort" ]);
      let j_esc = Yojson.Safe.from_string (run [ "map"; "wave"; "demo" ]).stdout in
      assert_equal `Null Yojson.Safe.Util.(j_esc |> member "merge_in_progress");
      assert_equal false Yojson.Safe.Util.(j_esc |> member "ready_for_gate" |> to_bool);
      assert_equal [ "w3b" ] Yojson.Safe.Util.(j_esc |> member "waiting_promotion" |> to_list |> List.map to_string);
      let r_esc_wp = run [ "map"; "wave-pass"; "demo"; "--wave"; "3"; "--commit"; m_w3a; "--reason"; "incomplete" ] in
      assert_equal 1 r_esc_wp.exit_code;
      assert_equal ~printer:Fun.id "E_NOT_READY" (err_code r_esc_wp.stdout);
      (* History preservation guard: cherry-picking (dropping graded commit ancestry) refuses E_NOT_READY *)
      ignore (git_ok mdesk [ "cherry-pick"; "--strategy-option=theirs"; w3b_sha ]);
      let cp_sha = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      let r_cp = run [ "map"; "merged"; "demo"; "--quest"; "w3b"; "--commit"; cp_sha; "--reason"; "cherry-pick drops ancestry" ] in
      assert_equal 1 r_cp.exit_code;
      assert_equal ~printer:Fun.id "E_NOT_READY" (err_code r_cp.stdout))

let case_bp3_cli_skip_verify_waiver_matrix _ =
  with_tmp_dir "bp3-skip-verify" (fun work ->
      let repo = Filename.concat work "repo" in
      let desks = Filename.concat work "desks" in
      let db = Filename.concat work "bp3.sqlite" in
      mkdir_p repo;
      mkdir_p desks;
      ignore (git_ok repo [ "init"; "-q"; "-b"; "master" ]);
      ignore (git_ok repo [ "config"; "user.email"; "t@t.t" ]);
      ignore (git_ok repo [ "config"; "user.name"; "t" ]);
      write_file (Filename.concat repo "backpack.json")
        {|{"version":1,"repo":"sv-fx","lifecycle":"alpha","execution":{"gate":"make check-full"}}|};
      write_file (Filename.concat repo "VERSION") "0.1.0\n";
      write_file (Filename.concat repo "Makefile") "check-full:\n\t@true\n";
      write_file (Filename.concat repo "plans/default.yaml")
        "goal_type: default\nmax_cycles: 3\ngrade:\n  required: true\nland: auto\n";
      let mk_code_q slug =
        Printf.sprintf
          {|{"version":1,"quest":"%s","status":"proposed","date":"2026-12-23","title":"%s","tldr":"t","bump":"patch","chapters":{"nodes":[{"id":"n1","title":"n1","kind":"code","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["true"],"done_when":"d"}}]}}|}
          slug slug in
      List.iter (fun q ->
          write_file (Filename.concat repo (Printf.sprintf "docs/quests/%s/quest.json" q)) (mk_code_q q))
        [ "w1a"; "w2"; "other-q" ];
      write_file (Filename.concat repo "docs/maps/demo/map.json") {|{
        "version": 1, "id": "demo", "title": "Skip-Verify Matrix",
        "tldr": "Tests Ticket #159 owner-authorized full-suite waiver.",
        "context": "Ticket #159", "status": "proposed",
        "tracks": [{"id": "a", "title": "A"}],
        "quests": [
          {"slug": "w1a", "track": "a", "summary": "Wave 1", "depends_on": [], "owns": ["src/w1/**"]},
          {"slug": "w2", "track": "a", "summary": "Wave 2", "depends_on": ["w1a"], "owns": ["src/w2/**"]}
        ]
      }|};
      write_file (Filename.concat repo "docs/maps/other-map/map.json") {|{
        "version": 1, "id": "other-map", "title": "Other",
        "tldr": "Other map.", "context": "c", "status": "proposed",
        "tracks": [{"id": "a", "title": "A"}],
        "quests": [{"slug": "other-q", "track": "a", "summary": "O", "depends_on": [], "owns": ["src/o/**"]}]
      }|};
      ignore (git_ok repo [ "add"; "-A" ]);
      ignore (git_ok repo [ "commit"; "-qm"; "init" ]);
      ignore (git_ok repo [ "tag"; "-a"; "v0.1.0"; "-m"; "v0.1.0" ]);
      let run_in ?(extra = []) dir argv =
        Bp3_cli.run_captured ~cwd:dir
          ~env:(extra @ [ ("BP3_ROOT", dir); ("BP3_DB", db); ("BP3_DESKS_DIR", desks) ]) argv in
      let run ?(extra = []) argv = run_in ~extra repo argv in
      let r_md = run [ "harness"; "desk"; "prepare"; "--map"; "demo" ] in
      assert_equal 0 r_md.exit_code;
      let mdesk = Yojson.Safe.Util.(Yojson.Safe.from_string r_md.stdout |> member "path" |> to_string) in
      (* Prepare Wave 1 quest w1a *)
      let r_q1 = run [ "q"; "c"; "w1a"; "--file"; "docs/quests/w1a/quest.json"; "--prepare-desk"; "--base"; "map/demo" ] in
      assert_equal 0 r_q1.exit_code;
      let q1desk = Yojson.Safe.Util.(Yojson.Safe.from_string r_q1.stdout |> member "desk" |> to_string) in
      write_file (Filename.concat q1desk "src/w1/a.txt") "c1\n";
      ignore (git_ok q1desk [ "add"; "-A" ]);
      ignore (git_ok q1desk [ "commit"; "-qm"; "feat(w1a): c1" ]);
      let c1 = git_ok q1desk [ "rev-parse"; "HEAD" ] in
      (* 1. Unauthorized refusals on handoff --skip-verify: unset decider & yolo *)
      let r_unauth = run_in q1desk [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                                     "--skip-verify"; "--skip-verify-map"; "demo";
                                     "--skip-verify-reason"; "contention"; "--reason"; "ready" ] in
      assert_equal 1 r_unauth.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code r_unauth.stdout);
      let r_yolo = run_in ~extra:[ ("BP3_DECIDER", "human-approved-llm-yolo") ] q1desk
                     [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                       "--skip-verify"; "--skip-verify-map"; "demo";
                       "--skip-verify-reason"; "contention"; "--reason"; "ready" ] in
      assert_equal 1 r_yolo.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code r_yolo.stdout);
      (* 2. Blank reason / missing map / wrong map / orphan flags refusals *)
      let auth_env = [ ("BP3_DECIDER", "human-lgtm-from-llm-session") ] in
      let r_blank = run_in ~extra:auth_env q1desk
                      [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                        "--skip-verify"; "--skip-verify-map"; "demo";
                        "--skip-verify-reason"; "   "; "--reason"; "ready" ] in
      assert_equal 2 r_blank.exit_code;
      assert_equal ~printer:Fun.id "E_USAGE" (err_code r_blank.stdout);
      let r_nomap = run_in ~extra:auth_env q1desk
                      [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                        "--skip-verify"; "--skip-verify-reason"; "contention"; "--reason"; "ready" ] in
      assert_equal 2 r_nomap.exit_code;
      assert_equal ~printer:Fun.id "E_USAGE" (err_code r_nomap.stdout);
      let r_orphan = run_in ~extra:auth_env q1desk
                       [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                         "--skip-verify-reason"; "contention"; "--reason"; "ready" ] in
      assert_equal 2 r_orphan.exit_code;
      assert_equal ~printer:Fun.id "E_USAGE" (err_code r_orphan.stdout);
      let r_ghost = run_in ~extra:auth_env q1desk
                      [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                        "--skip-verify"; "--skip-verify-map"; "ghost-map";
                        "--skip-verify-reason"; "contention"; "--reason"; "ready" ] in
      assert_equal 2 r_ghost.exit_code;
      assert_equal ~printer:Fun.id "E_NOT_FOUND" (err_code r_ghost.stdout);
      let r_wrong_map = run_in ~extra:auth_env q1desk
                          [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1;
                            "--skip-verify"; "--skip-verify-map"; "other-map";
                            "--skip-verify-reason"; "contention"; "--reason"; "ready" ] in
      assert_equal 1 r_wrong_map.exit_code;
      assert_equal ~printer:Fun.id "E_ILLEGAL_EDGE" (err_code r_wrong_map.stdout);
      (* 3. Authorized waived handoff -> brief carries waiver ONLY for correctness; focused failure still returns needs_fix *)
      let r_h1 = run_in ~extra:auth_env q1desk
                   [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c1; "--prepare-grades";
                     "--skip-verify"; "--skip-verify-map"; "demo";
                     "--skip-verify-reason"; "Known subprocess contention"; "--reason"; "c1 ready" ] in
      assert_equal ~msg:r_h1.stdout 0 r_h1.exit_code;
      let j_h1 = Yojson.Safe.from_string r_h1.stdout in
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(j_h1 |> member "full_suite_verify" |> to_string);
      assert_equal ~printer:Fun.id "demo" Yojson.Safe.Util.(j_h1 |> member "skip_verify_map" |> to_string);
      assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" Yojson.Safe.Util.(j_h1 |> member "skip_verify_auth" |> to_string);
      let run_id1 = Yojson.Safe.Util.(j_h1 |> member "grade_prep" |> member "run_id" |> to_string) in
      let roles1 = Yojson.Safe.Util.(j_h1 |> member "grade_prep" |> member "roles" |> to_list) in
      let brief_of role_name =
        let r = List.find (fun x -> Yojson.Safe.Util.(x |> member "role" |> to_string) = role_name) roles1 in
        Gitx.read_file_or Yojson.Safe.Util.(r |> member "brief_path" |> to_string) "" in
      let corr_brief = brief_of "correctness" in
      let craft_brief = brief_of "craft" in
      assert_bool "correctness brief carries waiver" (contains_sub ~sub:"Full-suite verification waiver" corr_brief);
      assert_bool "correctness brief names reason" (contains_sub ~sub:"Known subprocess contention" corr_brief);
      assert_bool "craft brief omits waiver" (not (contains_sub ~sub:"Full-suite verification waiver" craft_brief));
      (* Reject --skip-verify on grade edge *)
      let r_bad_edge = run_in ~extra:auth_env q1desk
                         [ "q"; "w1a"; "n"; "n1"; "e"; "grade"; "--verdict"; "ship";
                           "--skip-verify"; "--reason"; "bad" ] in
      assert_equal 2 r_bad_edge.exit_code;
      assert_equal ~printer:Fun.id "E_USAGE" (err_code r_bad_edge.stdout);
      (* Focused failure: needs_fix returns to todo (cycle 2) and records waiver audit without overriding failure *)
      let r_g1 = Grade_fixture.run_grade ~run:(run_in q1desk)
                   [ "q"; "w1a"; "n"; "n1"; "e"; "grade"; "--verdict"; "needs_fix";
                     "--release-desk"; run_id1; "--reason"; "focused acceptance test failed" ] in
      assert_equal ~msg:r_g1.stdout 0 r_g1.exit_code;
      let j_g1 = Yojson.Safe.from_string r_g1.stdout in
      assert_equal ~printer:Fun.id "todo" Yojson.Safe.Util.(j_g1 |> member "state" |> to_string);
      assert_equal 2 Yojson.Safe.Util.(j_g1 |> member "cycle" |> to_int);
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(j_g1 |> member "full_suite_verify" |> to_string);
      (* Cycle 2 fix + waived ship -> lands node while preserving prior c1 needs_fix grade immutably *)
      write_file (Filename.concat q1desk "src/w1/a.txt") "c2\n";
      ignore (git_ok q1desk [ "add"; "-A" ]);
      ignore (git_ok q1desk [ "commit"; "-qm"; "fix(w1a): c2" ]);
      let c2 = git_ok q1desk [ "rev-parse"; "HEAD" ] in
      let r_h2 = run_in ~extra:auth_env q1desk
                   [ "q"; "w1a"; "n"; "n1"; "e"; "handoff"; "--commit"; c2;
                     "--skip-verify"; "--skip-verify-map"; "demo";
                     "--skip-verify-reason"; "Known subprocess contention"; "--reason"; "c2 ready" ] in
      assert_equal 0 r_h2.exit_code;
      let r_g2 = Grade_fixture.run_grade ~run:(run_in q1desk)
                   [ "q"; "w1a"; "n"; "n1"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "focused green" ] in
      assert_equal 0 r_g2.exit_code;
      let j_g2 = Yojson.Safe.from_string r_g2.stdout in
      assert_equal ~printer:Fun.id "landed" Yojson.Safe.Util.(j_g2 |> member "state" |> to_string);
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(j_g2 |> member "full_suite_verify" |> to_string);
      (* Audit trail on q n r: both revisions and both grades preserved, c1 needs_fix untouched, full_suite_verify=skipped *)
      let j_nr = Yojson.Safe.from_string (run_in q1desk [ "q"; "w1a"; "n"; "n1"; "r" ]).stdout in
      let grades = Yojson.Safe.Util.(j_nr |> member "grades" |> to_list) in
      assert_equal 2 (List.length grades);
      assert_equal ~printer:Fun.id "needs_fix" Yojson.Safe.Util.(List.nth grades 0 |> member "verdict" |> to_string);
      assert_equal ~printer:Fun.id c1 Yojson.Safe.Util.(List.nth grades 0 |> member "commit" |> to_string);
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(List.nth grades 0 |> member "full_suite_verify" |> to_string);
      assert_equal ~printer:Fun.id "ship" Yojson.Safe.Util.(List.nth grades 1 |> member "verdict" |> to_string);
      assert_equal ~printer:Fun.id c2 Yojson.Safe.Util.(List.nth grades 1 |> member "commit" |> to_string);
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(List.nth grades 1 |> member "full_suite_verify" |> to_string);
      (* 4. Wave 1 merge + wave-pass --skip-verify refusals and authorized audit record *)
      ignore (git_ok mdesk [ "merge"; "--no-ff"; "-qm"; "merge w1a"; "quest/w1a" ]);
      let m1 = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      assert_equal 0 (run [ "map"; "merged"; "demo"; "--quest"; "w1a"; "--commit"; m1; "--reason"; "merged w1a" ]).exit_code;
      let r_wp_unauth = run [ "map"; "wave-pass"; "demo"; "--wave"; "1"; "--commit"; m1;
                              "--skip-verify"; "--reason"; "contention" ] in
      assert_equal 1 r_wp_unauth.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code r_wp_unauth.stdout);
      let r_wp_yolo = run ~extra:[ ("BP3_DECIDER", "human-approved-llm-yolo") ]
                        [ "map"; "wave-pass"; "demo"; "--wave"; "1"; "--commit"; m1;
                          "--skip-verify"; "--reason"; "contention" ] in
      assert_equal 1 r_wp_yolo.exit_code;
      assert_equal ~printer:Fun.id "E_HUMAN_REQUIRED" (err_code r_wp_yolo.stdout);
      let r_wp_blank = run ~extra:auth_env
                         [ "map"; "wave-pass"; "demo"; "--wave"; "1"; "--commit"; m1;
                           "--skip-verify"; "--reason"; "   " ] in
      assert_equal 2 r_wp_blank.exit_code;
      assert_equal ~printer:Fun.id "E_USAGE" (err_code r_wp_blank.stdout);
      let r_wp1 = run ~extra:auth_env
                    [ "map"; "wave-pass"; "demo"; "--wave"; "1"; "--commit"; m1;
                      "--skip-verify"; "--reason"; "Known subprocess contention" ] in
      assert_equal ~msg:r_wp1.stdout 0 r_wp1.exit_code;
      let j_wp1 = Yojson.Safe.from_string r_wp1.stdout in
      assert_equal true Yojson.Safe.Util.(j_wp1 |> member "skip_verify" |> to_bool);
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(j_wp1 |> member "full_suite_verify" |> to_string);
      assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" Yojson.Safe.Util.(j_wp1 |> member "skip_verify_auth" |> to_string);
      assert_equal 2 Yojson.Safe.Util.(j_wp1 |> member "next_wave" |> to_int);
      let j_mr = Yojson.Safe.from_string (run [ "map"; "r"; "demo" ]).stdout in
      let wp1_ev =
        Yojson.Safe.Util.(j_mr |> member "map_events" |> to_list)
        |> List.find (fun e ->
             Yojson.Safe.Util.(e |> member "edge" |> to_string) = "wave_pass"
             && Yojson.Safe.Util.(e |> member "wave" |> to_int_option) = Some 1) in
      assert_equal ~printer:Fun.id "skipped" Yojson.Safe.Util.(wp1_ev |> member "full_suite_verify" |> to_string);
      assert_equal ~printer:Fun.id "Known subprocess contention" Yojson.Safe.Util.(wp1_ev |> member "skip_verify_reason" |> to_string);
      assert_equal ~printer:Fun.id "human-lgtm-from-llm-session" Yojson.Safe.Util.(wp1_ev |> member "skip_verify_auth" |> to_string);
      (* 5. Restart / Wave 2 without --skip-verify: ZERO inherited waiver at node grading, wave-pass, or release preview *)
      let r_q2 = run [ "q"; "c"; "w2"; "--file"; "docs/quests/w2/quest.json"; "--prepare-desk"; "--base"; "map/demo" ] in
      assert_equal 0 r_q2.exit_code;
      let q2desk = Yojson.Safe.Util.(Yojson.Safe.from_string r_q2.stdout |> member "desk" |> to_string) in
      write_file (Filename.concat q2desk "src/w2/b.txt") "w2\n";
      ignore (git_ok q2desk [ "add"; "-A" ]);
      ignore (git_ok q2desk [ "commit"; "-qm"; "feat(w2): normal" ]);
      let c_w2 = git_ok q2desk [ "rev-parse"; "HEAD" ] in
      let r_h_w2 = run_in q2desk [ "q"; "w2"; "n"; "n1"; "e"; "handoff"; "--commit"; c_w2; "--reason"; "normal ready" ] in
      assert_equal 0 r_h_w2.exit_code;
      assert_equal `Null Yojson.Safe.Util.(Yojson.Safe.from_string r_h_w2.stdout |> member "full_suite_verify");
      let b_w2 = Yojson.Safe.Util.(Yojson.Safe.from_string (run_in q2desk [ "q"; "w2"; "n"; "n1"; "brief"; "--role"; "correctness" ]).stdout |> member "brief" |> to_string) in
      assert_bool "restart wave 2 brief does not inherit waiver" (not (contains_sub ~sub:"Full-suite verification waiver" b_w2));
      assert_equal 0 (Grade_fixture.run_grade ~run:(run_in q2desk) [ "q"; "w2"; "n"; "n1"; "e"; "grade"; "--verdict"; "ship"; "--reason"; "full green" ]).exit_code;
      let j_nr2 = Yojson.Safe.from_string (run_in q2desk [ "q"; "w2"; "n"; "n1"; "r" ]).stdout in
      assert_equal `Null Yojson.Safe.Util.(j_nr2 |> member "grades" |> to_list |> List.hd |> member "full_suite_verify");
      ignore (git_ok mdesk [ "merge"; "--no-ff"; "-qm"; "merge w2"; "quest/w2" ]);
      let m2 = git_ok mdesk [ "rev-parse"; "HEAD" ] in
      assert_equal 0 (run [ "map"; "merged"; "demo"; "--quest"; "w2"; "--commit"; m2; "--reason"; "merged w2" ]).exit_code;
      let r_wp2 = run [ "map"; "wave-pass"; "demo"; "--wave"; "2"; "--commit"; m2; "--reason"; "normal wave 2 green" ] in
      assert_equal 0 r_wp2.exit_code;
      assert_equal `Null Yojson.Safe.Util.(Yojson.Safe.from_string r_wp2.stdout |> member "full_suite_verify");
      (* Release preview never inherits --skip-verify *)
      let r_rel = run [ "release"; "--map"; "demo"; "--dry-run"; "--no-gh"; "--no-deploy" ] in
      assert_equal ~msg:r_rel.stdout 0 r_rel.exit_code;
      let j_rel = Yojson.Safe.from_string r_rel.stdout in
      assert_equal `Null Yojson.Safe.Util.(j_rel |> member "skip_verify");
      assert_bool "release preview never inherits skipped verification"
        (Yojson.Safe.Util.(j_rel |> member "verified_merged" |> to_string) <> "skipped"))

let case_gate_output_accepts_legacy_and_load_tuple_summaries _ =
  let ok cmd out = assert_bool ("expected accept: " ^ out) (Quest_map_io.gate_output cmd out) in
  let bad cmd out = assert_bool ("expected reject: " ^ out) (not (Quest_map_io.gate_output cmd out)) in
  ok "make check-full" "run-suites: ok 46/46";
  ok "make check-full" "run-suites: ok 46/46  wall 25.0s  (serial sum 40.1s)";
  ok "make check-full" "run-suites: ok 46/46  wall (25.0s, load 59.1/10c)  (serial sum 40.1s)";
  ok "make check-full" "run-suites: ok 46/46  wall (0.0s, load 0.0/1c)  (serial sum 0.0s)";
  ok "make check-full" "run-suites: ok 46/46  wall (25.0s, load -/10c)  (serial sum 40.1s)";
  ok "make check-full" "line 1\nrun-suites: ok 2/2  wall (1.2s, load 3.4/8c)  (serial sum 2.0s)\n";
  ok "./fixture-gate" "checks: ok 1/1";
  bad "make check-full" "checks: ok 1/1";
  bad "make check-full" "make check-full";
  bad "make check-full" "run-suites: ok 45/46  wall (25.0s, load 59.1/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 0/0  wall (25.0s, load 59.1/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load -1.0/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load +1.0/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load NaN/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load 59.12/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load 59.1/0c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load 59.1/10)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall 25.0s, load 59.1/10c)  (serial sum 40.1s)";
  bad "make check-full" "run-suites: ok 46/46  wall (25.0s, load 59.1/10c)  (serial sum 40.1s) extra"

let suite =
  "quest_map" >::: [
    "case_gate_output_accepts_legacy_and_load_tuple_summaries" >:: case_gate_output_accepts_legacy_and_load_tuple_summaries;
    "case_landing" >:: case_landing;
    "case_graded_tip" >:: case_graded_tip;
    "case_assembled" >:: case_assembled;
    "case_combined" >:: case_combined;
    "case_policy" >:: case_policy;
    "case_reconcile_stacked_status_and_commitless_human_quests" >:: case_reconcile_stacked_status_and_commitless_human_quests;
    "case_bp3_cli_map_fsm_and_check_matrix" >:: case_bp3_cli_map_fsm_and_check_matrix;
    "case_bp3_cli_map_shared_context_lifecycle_and_xrepo" >:: case_bp3_cli_map_shared_context_lifecycle_and_xrepo;
    "case_bp3_cli_map_conflict_resolution_and_recovery_matrix" >:: case_bp3_cli_map_conflict_resolution_and_recovery_matrix;
    "case_bp3_cli_skip_verify_waiver_matrix" >:: case_bp3_cli_skip_verify_waiver_matrix;
    "case_desk_merge_in_progress_blocks_ready_for_gate" >:: case_desk_merge_in_progress_blocks_ready_for_gate;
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
