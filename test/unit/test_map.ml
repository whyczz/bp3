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
    lf_external_states = [ ("q-courier-ext", Quest_map.Landed) ];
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
    lf_external_states = [ ("q-courier-ext", Quest_map.Landed) ];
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
  let wp_tbl = Quest_map.render_table_wave (Quest_map.wave_plan spec facts) in
  assert_bool "wave table launchable" (contains_sub ~sub:"launchable" wp_tbl)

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
  refs = []; status = Map_active; lifecycle = None; overlap_files = [];
  tracks = [ { tr_id = "t"; tr_title = "T"; tr_context = "" } ];
  quests;
}

let case_map_lifecycle_override_and_blast_radius_check _ =
  let m_alpha_json = {|{"version":1,"id":"m-alpha","title":"Alpha Map","tldr":"t","context":"c","status":"active","lifecycle":"alpha","tracks":[{"id":"a","title":"A"}],"quests":[{"slug":"q1","track":"a","summary":"s"}]}|} in
  let m_alpha = must_parse m_alpha_json in
  assert_equal (Some Backpack.Alpha) m_alpha.lifecycle;
  let q_no_br = Result.get_ok (Quest_spec.parse_string {|{"version":1,"quest":"q1","title":"Q1","tldr":"t","bump":"minor","nodes":[{"id":"n1","title":"N1","intent":"i","output":"o","acceptance":{"objective":"o","prove_by":["p"],"done_when":"d"}}]}|}) in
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

let suite =
  "quest_map" >::: [
    "case_parse_valid_and_statuses" >:: case_parse_valid_and_statuses;
    "case_parse_invalid_and_reserved" >:: case_parse_invalid_and_reserved;
    "case_rewrite_map_status_json" >:: case_rewrite_map_status_json;
    "case_predictor_waves_and_lifecycle" >:: case_predictor_waves_and_lifecycle;
    "case_globs_and_overlap_files" >:: case_globs_and_overlap_files;
    "case_check_overlap_and_cycle_and_warnings" >:: case_check_overlap_and_cycle_and_warnings;
    "case_renderers" >:: case_renderers;
    "case_map_lifecycle_override_and_blast_radius_check" >:: case_map_lifecycle_override_and_blast_radius_check;
    QCheck_ounit.to_ounit2_test law_globs_overlap_symmetric;
    QCheck_ounit.to_ounit2_test law_globs_overlap_reflexive;
    QCheck_ounit.to_ounit2_test law_waves_cover_acyclic_runnable;
    QCheck_ounit.to_ounit2_test law_cycle_detected;
  ]

let () = run_test_tt_main suite
