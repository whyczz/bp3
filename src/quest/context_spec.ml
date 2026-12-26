(* context_spec — pure OCaml parser, validator, JSON codec, Brief grading/craft
   renderer, 90-day context staleness detector, and section-level
   E_PROTECTED_FILE diff guard for the unified Repo Book context.json
   (chapters: {terms, rules, grading, craft, claims}; Ticket #18 gov.1, #28 rename.1). *)

type rule = {
  r_id : string;
  r_severity : string;     (* "critical" | "major" | "minor" *)
  r_scope : string;        (* "stack" | "design" | "code" | "grade" | "release" *)
  r_enforcement : string;  (* "deterministic" | "grader" | "owner_signoff" *)
  r_text : string;
  r_owner_class : bool;
}

type lang_spec = {
  ls_name : string;
  ls_ext : string list;
  ls_files : string list;
  ls_shebang : string list;
  ls_runs_in : string list;
  ls_libs : string list;
}

type signoff = {
  so_date : string;
  so_who : string;
  so_owner_words : string;
  so_signed : string;
}

type terms_chapter = {
  tc_terms : Concepts.term list;
  tc_namespaces : Concepts.namespace list;
  tc_invariants : Concepts.invariant list;
}

type rules_chapter = {
  rc_languages : lang_spec list;
  rc_data_ext : string list;
  rc_data_files : string list;
  rc_surfaces_cli : string list;
  rc_surfaces_skills : string;
  rc_surfaces_harnesses : string list;
  rc_surfaces_forbidden : string list;
  rc_rules : rule list;
  rc_signoffs : signoff list;
}

type grading_chapter = {
  gc_title : string;
  gc_gate_command : string;
  gc_gate_notes : string;
  gc_needs_fix_on : string list;
  gc_ship_with_followups_on : string list;
  gc_deterministic_first : string;
  gc_docs_only_commits : string;
  gc_rules : rule list;
}

type claim = {
  cl_id : string;
  cl_topic : string;
  cl_claim : string;
  cl_bp3_diff : string option;
  cl_sources : (string * string) list;
  cl_checked : string;
}

type lesson = {
  ln_date : string;
  ln_lesson : string;
  ln_record : string;
}

type claims_chapter = {
  cc_refresh_days : int;
  cc_dossier : string;
  cc_claims : claim list;
  cc_lessons : lesson list;
}

type craft_rule = {
  cr_id : string;
  cr_scope : string;        (* "design" | "data" | "state" | "functions" | "errors" | "modules" | "tests" *)
  cr_when : string;
  cr_prefer : string;
  cr_avoid : string;
  cr_severity : string;     (* "major" | "minor" *)
  cr_enforcement : string;  (* "design" | "grader" | "deterministic" *)
  cr_example : string option;
}

type craft_chapter = {
  crc_rules : craft_rule list;
}

type t = {
  version : int;
  repo : string;
  summary : string;
  terms : terms_chapter;
  rules : rules_chapter;
  grading : grading_chapter option;
  claims : claims_chapter option;
  craft : craft_chapter option;
}

let valid_severities = [ "critical"; "major"; "minor" ]
let valid_scopes = [ "stack"; "design"; "code"; "grade"; "release" ]
let valid_enforcements = [ "deterministic"; "grader"; "owner_signoff" ]
let valid_craft_scopes = [ "design"; "data"; "state"; "functions"; "errors"; "modules"; "tests" ]
let valid_craft_severities = [ "major"; "minor" ]
let valid_craft_enforcements = [ "design"; "grader"; "deterministic" ]

let valid_dotted_slug s =
  s <> ""
  && List.for_all Store.valid_slug (String.split_on_char '.' s)

let valid_date s = Quest_spec.valid_date_yyyy_mm_dd s

let days_from_civil_str s =
  if not (valid_date s) then None
  else
    let y = int_of_string (String.sub s 0 4) in
    let m = int_of_string (String.sub s 5 2) in
    let d = int_of_string (String.sub s 8 2) in
    Some (Store.days_from_civil y m d)

let decode_rule prefix idx : rule Json_decode.t =
  let open Json_decode in
  let p = Printf.sprintf "%s[%d]" prefix idx in
  object_ ~scope:p
    (let+ r_id =
       (fun j ->
         match assoc_opt "id" j with
         | Some (`String s) when String.trim s <> "" ->
             let t = String.trim s in
             if Store.valid_slug t then Ok t
             else Error [ p ^ ".id is not a valid slug: " ^ t ]
         | _ -> Error [ p ^ ".id must be a non-empty slug" ])
     and+ r_severity =
       (fun j ->
         match assoc_opt "severity" j with
         | Some (`String s) when String.trim s <> "" ->
             let t = String.trim s in
             if List.mem t valid_severities then Ok t
             else Error [ p ^ ".severity invalid: " ^ t ]
         | _ -> Error [ p ^ ".severity must be critical|major|minor" ])
     and+ r_scope =
       (fun j ->
         match assoc_opt "scope" j with
         | Some (`String s) when String.trim s <> "" ->
             let t = String.trim s in
             if List.mem t valid_scopes then Ok t
             else Error [ p ^ ".scope invalid: " ^ t ]
         | _ -> Error [ p ^ ".scope must be stack|design|code|grade|release" ])
     and+ r_enforcement =
       (fun j ->
         match assoc_opt "enforcement" j with
         | Some (`String s) when String.trim s <> "" ->
             let t = String.trim s in
             if List.mem t valid_enforcements then Ok t
             else Error [ p ^ ".enforcement invalid: " ^ t ]
         | _ -> Error [ p ^ ".enforcement must be deterministic|grader|owner_signoff" ])
     and+ r_text =
       (fun j ->
         match assoc_opt "text" j with
         | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
         | _ -> Error [ p ^ ".text must be a non-empty string" ])
     and+ r_owner_class = opt_field_default "owner_class" false (bool ~field:(p ^ ".owner_class")) in
     { r_id; r_severity; r_scope; r_enforcement; r_text; r_owner_class })

let decode_rules_list prefix ~allow_empty : rule list Json_decode.t =
  let open Json_decode in
  fun obj ->
    match assoc_opt "rules" obj with
    | None | Some `Null ->
        if allow_empty then Ok []
        else Error [ prefix ^ " must be a non-empty array" ]
    | Some (`List _ as l) ->
        let dec =
          if allow_empty then list_items ~field:prefix (decode_rule prefix)
          else non_empty_list ~field:prefix (decode_rule prefix) in
        (match dec l with
         | Ok rs -> check_unique ~kind:(prefix ^ " id") (fun r -> r.r_id) rs
         | Error _ as e -> e)
    | Some _ -> Error [ prefix ^ " must be an array" ]

let decode_lang_spec idx : lang_spec Json_decode.t =
  let open Json_decode in
  let p = Printf.sprintf "chapters.rules.languages[%d]" idx in
  object_ ~scope:p
    (let+ ls_name =
       (fun j ->
         match assoc_opt "name" j with
         | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
         | _ -> Error [ p ^ ".name must be a non-empty string" ])
     and+ ls_ext = string_list_field ~allow_empty:true "ext"
     and+ ls_files = string_list_field ~allow_empty:true "files"
     and+ ls_shebang = string_list_field ~allow_empty:true "shebang"
     and+ ls_runs_in = string_list_field ~allow_empty:true "runs_in"
     and+ ls_libs = string_list_field ~allow_empty:true "libs" in
     { ls_name; ls_ext; ls_files; ls_shebang; ls_runs_in; ls_libs })

let decode_date_field ~scope ~field:name ~invalid_msg : string Json_decode.t =
  let open Json_decode in
  fun j ->
    match assoc_opt name j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        if valid_date t then Ok t else Error [ invalid_msg t ]
    | _ -> Error [ scope ^ "." ^ name ^ " must be YYYY-MM-DD" ]

let decode_signoff idx : signoff Json_decode.t =
  let open Json_decode in
  let p = Printf.sprintf "chapters.rules.signoffs[%d]" idx in
  object_ ~scope:p
    (let+ so_date = decode_date_field ~scope:p ~field:"date" ~invalid_msg:(fun s -> p ^ ".date invalid: " ^ s)
     and+ so_who = req_non_empty_string ~scope:p "who"
     and+ so_owner_words = req_non_empty_string ~scope:p "owner_words"
     and+ so_signed = req_non_empty_string ~scope:p "signed" in
     { so_date; so_who; so_owner_words; so_signed })

let decode_terms_chapter ~repo ~summary : terms_chapter Json_decode.t = function
  | `Assoc fs ->
      let synthetic = `Assoc (("version", `Int 1) :: ("repo", `String repo) :: ("summary", `String summary) :: fs) in
      (match Concepts.parse_json synthetic with
       | Ok c ->
           Ok { tc_terms = c.Concepts.terms;
                tc_namespaces = c.Concepts.namespaces;
                tc_invariants = c.Concepts.invariants }
       | Error es -> Error (List.map (fun e -> "chapters.terms: " ^ e) es))
  | _ -> Error [ "chapters.terms must be an object" ]

let decode_rules_chapter : rules_chapter Json_decode.t =
  let open Json_decode in
  let decode_langs j =
    match assoc_opt "languages" j with
    | Some (`List _ as l) ->
        (match non_empty_list ~field:"chapters.rules.languages" decode_lang_spec l with
         | Ok ls -> check_unique ~kind:"language name" (fun l -> l.ls_name) ls
         | Error _ as e -> e)
    | _ -> Error [ "chapters.rules.languages must be a non-empty array" ] in
  let decode_data =
    object_ ~scope:"chapters.rules.data"
      (let+ ext = string_list_field ~allow_empty:true "ext"
       and+ files = string_list_field ~allow_empty:true "files" in
       (ext, files)) in
  let decode_surfaces =
    object_ ~scope:"chapters.rules.surfaces"
      (let+ cli = string_list_field ~allow_empty:true "bp3_cli"
       and+ sk =
         (fun s ->
           match assoc_opt "skills" s with
           | Some (`String v) when String.trim v <> "" -> Ok (String.trim v)
           | _ -> Ok "")
       and+ hr = string_list_field ~allow_empty:true "driven_harnesses"
       and+ fb = string_list_field ~allow_empty:true "forbidden_without_signoff" in
       (cli, sk, hr, fb)) in
  let decode_signoffs j =
    match assoc_opt "signoffs" j with
    | Some (`List _ as l) -> non_empty_list ~field:"chapters.rules.signoffs" decode_signoff l
    | _ -> Error [ "chapters.rules.signoffs must be a non-empty array" ] in
  object_ ~scope:"chapters.rules"
    (let+ rc_languages = decode_langs
     and+ (rc_data_ext, rc_data_files) =
       (fun o ->
         match assoc_opt "data" o with
         | Some d -> decode_data d
         | None -> Error [ "chapters.rules.data must be an object" ])
     and+ (rc_surfaces_cli, rc_surfaces_skills, rc_surfaces_harnesses, rc_surfaces_forbidden) =
       (fun o ->
         match assoc_opt "surfaces" o with
         | Some s -> decode_surfaces s
         | None -> Error [ "chapters.rules.surfaces must be an object" ])
     and+ rc_rules = decode_rules_list "chapters.rules.rules" ~allow_empty:true
     and+ rc_signoffs = decode_signoffs in
     { rc_languages; rc_data_ext; rc_data_files; rc_surfaces_cli;
       rc_surfaces_skills; rc_surfaces_harnesses; rc_surfaces_forbidden;
       rc_rules; rc_signoffs })

let decode_grading_chapter : grading_chapter Json_decode.t =
  let open Json_decode in
  let decode_gate =
    object_ ~scope:"chapters.grading.gate"
      (let+ cmd = req_non_empty_string ~scope:"chapters.grading.gate" "command"
       and+ notes =
         opt_field_default "notes" ""
           (function
             | `String s -> Ok (String.trim s)
             | _ -> Error [ "chapters.grading.gate.notes must be a string" ]) in
       (cmd, notes)) in
  let decode_sp =
    object_ ~scope:"chapters.grading.severity_policy"
      (let+ nf = string_list_field ~missing:"needs_fix_on must be a non-empty array of strings" ~allow_empty:false "needs_fix_on"
       and+ sf = string_list_field ~allow_empty:true "ship_with_followups_on"
       and+ df =
         (fun sp ->
           match assoc_opt "deterministic_first" sp with
           | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
           | _ -> Ok "")
       and+ dc =
         (fun sp ->
           match assoc_opt "docs_only_commits" sp with
           | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
           | _ -> Ok "") in
       (nf, sf, df, dc)) in
  object_ ~scope:"chapters.grading"
    (let+ gc_title = req_non_empty_string ~scope:"chapters.grading" "title"
     and+ (gc_gate_command, gc_gate_notes) =
       (fun o ->
         match assoc_opt "gate" o with
         | Some g -> decode_gate g
         | None -> Error [ "chapters.grading.gate must be an object" ])
     and+ (gc_needs_fix_on, gc_ship_with_followups_on, gc_deterministic_first, gc_docs_only_commits) =
       (fun o ->
         match assoc_opt "severity_policy" o with
         | Some sp -> decode_sp sp
         | None -> Error [ "chapters.grading.severity_policy must be an object" ])
     and+ gc_rules = decode_rules_list "chapters.grading.rules" ~allow_empty:false in
     { gc_title; gc_gate_command; gc_gate_notes; gc_needs_fix_on;
       gc_ship_with_followups_on; gc_deterministic_first; gc_docs_only_commits; gc_rules })

let decode_source p idx : (string * string) Json_decode.t =
  let open Json_decode in
  let scope = Printf.sprintf "%s.sources[%d]" p idx in
  object_ ~scope
    (let+ lbl = req_non_empty_string ~scope "label"
     and+ url = req_non_empty_string ~scope "url" in
     (lbl, url))

let decode_claim idx : claim Json_decode.t =
  let open Json_decode in
  let p = Printf.sprintf "chapters.claims.claims[%d]" idx in
  let decode_bp3_diff =
    opt_field "bp3_diff" (function
      | `String s when String.trim s <> "" -> Ok (String.trim s)
      | _ -> Error [ p ^ ".bp3_diff must be a non-empty string or null" ]) in
  let decode_sources j =
    match assoc_opt "sources" j with
    | Some (`List _ as l) -> non_empty_list ~field:(p ^ ".sources") (decode_source p) l
    | _ -> Error [ p ^ ".sources must be a non-empty array" ] in
  object_ ~scope:p
    (let+ cl_id = req_non_empty_string ~scope:p "id"
     and+ cl_topic = req_non_empty_string ~scope:p "topic"
     and+ cl_claim = req_non_empty_string ~scope:p "claim"
     and+ cl_bp3_diff = decode_bp3_diff
     and+ cl_sources = decode_sources
     and+ cl_checked =
       decode_date_field ~scope:p ~field:"checked" ~invalid_msg:(fun s -> p ^ ".checked invalid date: " ^ s) in
     { cl_id; cl_topic; cl_claim; cl_bp3_diff; cl_sources; cl_checked })

let decode_lesson idx : lesson Json_decode.t =
  let open Json_decode in
  let p = Printf.sprintf "chapters.claims.lessons[%d]" idx in
  object_ ~scope:p
    (let+ ln_date = decode_date_field ~scope:p ~field:"date" ~invalid_msg:(fun s -> p ^ ".date invalid: " ^ s)
     and+ ln_lesson = req_non_empty_string ~scope:p "lesson"
     and+ ln_record = req_non_empty_string ~scope:p "record" in
     { ln_date; ln_lesson; ln_record })

let decode_claims_chapter : claims_chapter Json_decode.t =
  let open Json_decode in
  let decode_refresh =
    opt_field_default "refresh_days" 90 (function
      | `Int n when n >= 1 -> Ok n
      | _ -> Error [ "chapters.claims.refresh_days must be a positive integer" ]) in
  let decode_dossier =
    opt_field_default "dossier" "" (function
      | `String s -> Ok (String.trim s)
      | _ -> Error [ "chapters.claims.dossier must be a string" ]) in
  let decode_claims j =
    match assoc_opt "claims" j with
    | Some (`List _ as l) ->
        (match list_items ~field:"chapters.claims.claims" decode_claim l with
         | Ok cs -> check_unique ~kind:"claim id" (fun c -> c.cl_id) cs
         | Error _ as e -> e)
    | _ -> Error [ "chapters.claims.claims must be an array" ] in
  let decode_lessons =
    opt_field_default "lessons" [] (list_items ~field:"chapters.claims.lessons" decode_lesson) in
  object_ ~scope:"chapters.claims"
    (let+ cc_refresh_days = decode_refresh
     and+ cc_dossier = decode_dossier
     and+ cc_claims = decode_claims
     and+ cc_lessons = decode_lessons in
     { cc_refresh_days; cc_dossier; cc_claims; cc_lessons })

let decode_craft_rule idx : craft_rule Json_decode.t =
  let open Json_decode in
  let p = Printf.sprintf "chapters.craft.rules[%d]" idx in
  strict_object ~scope:p
    ~allowed:[ "id"; "scope"; "when"; "prefer"; "avoid"; "severity"; "enforcement"; "example" ]
    (let+ cr_id =
       field ~scope:p "id"
         (non_empty_string ~field:(p ^ ".id")
          |> with_check valid_dotted_slug (fun s -> p ^ ".id is not a valid slug: " ^ s))
     and+ cr_scope =
       field ~scope:p "scope"
         (one_of_strings ~field:(p ^ ".scope") ~valid:valid_craft_scopes)
     and+ cr_when = field ~scope:p "when" (non_empty_string ~field:(p ^ ".when"))
     and+ cr_prefer = field ~scope:p "prefer" (non_empty_string ~field:(p ^ ".prefer"))
     and+ cr_avoid = field ~scope:p "avoid" (non_empty_string ~field:(p ^ ".avoid"))
     and+ cr_severity =
       field ~scope:p "severity"
         (one_of_strings ~field:(p ^ ".severity") ~valid:valid_craft_severities)
     and+ cr_enforcement =
       field ~scope:p "enforcement"
         (one_of_strings ~field:(p ^ ".enforcement") ~valid:valid_craft_enforcements)
     and+ cr_example =
       opt_field "example" (non_empty_string ~field:(p ^ ".example")) in
     { cr_id; cr_scope; cr_when; cr_prefer; cr_avoid; cr_severity; cr_enforcement; cr_example })

let decode_craft_chapter : craft_chapter Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"chapters.craft" ~allowed:[ "rules" ]
    (let* rules =
       field ~scope:"chapters.craft" "rules"
         (non_empty_list ~field:"chapters.craft.rules" decode_craft_rule) in
     fun _ ->
       Result.map (fun crc_rules -> { crc_rules })
         (check_unique ~kind:"craft rule id" (fun r -> r.cr_id) rules))

let check_root_keys = function
  | `Assoc fs ->
      let bad =
        List.filter_map (fun (k, _) ->
          if k = "lifecycle" || k = "lifecycle_note" then
            Some (k ^ " must live in backpack.json, not context.json")
          else if k <> "version" && k <> "repo" && k <> "summary" && k <> "chapters" then
            Some ("unknown top-level key: " ^ k)
          else None) fs in
      if bad = [] then Ok () else Error bad
  | _ -> Error [ "context.json root must be a JSON object" ]

let check_chapter_keys = function
  | `Assoc cfs ->
      let bad =
        List.filter_map (fun (k, _) ->
          if k <> "terms" && k <> "rules" && k <> "grading" && k <> "claims" && k <> "craft" then
            Some ("unknown chapter key: chapters." ^ k)
          else None) cfs in
      if bad = [] then Ok () else Error bad
  | _ -> Error [ "chapters must be an object" ]

let check_craft_disjoint (rules : rules_chapter) (grading : grading_chapter option) (craft : craft_chapter option) =
  match craft with
  | None -> Ok ()
  | Some crc ->
      let other_ids =
        List.map (fun (x : rule) -> x.r_id) rules.rc_rules
        @ (match grading with Some gc -> List.map (fun (x : rule) -> x.r_id) gc.gc_rules | None -> []) in
      let collisions =
        List.filter_map (fun (x : craft_rule) ->
          if List.mem x.cr_id other_ids then
            Some ("craft rule id collides with rules/grading rule id: " ^ x.cr_id)
          else None) crc.crc_rules in
      if collisions = [] then Ok () else Error collisions

let decode_doc ?expected_repo : t Json_decode.t =
  let open Json_decode in
  let decode_version j =
    match assoc_opt "version" j with
    | Some (`Int 1) -> Ok 1
    | Some (`Int v) -> Error [ Printf.sprintf "unsupported version %d (expected 1)" v ]
    | _ -> Error [ "version must be integer 1" ] in
  let decode_repo j =
    match assoc_opt "repo" j with
    | Some (`String s) when String.trim s <> "" ->
        let t = String.trim s in
        (match expected_repo with
         | Some exp when exp <> "" && t <> exp ->
             Error [ Printf.sprintf "context.repo (%s) does not match backpack.json repo (%s)" t exp ]
         | _ -> Ok t)
    | _ -> Error [ "repo must be a non-empty string" ] in
  let decode_summary j =
    match assoc_opt "summary" j with
    | Some (`String s) when String.trim s <> "" -> Ok (String.trim s)
    | _ -> Error [ "summary must be a non-empty string" ] in
  let decode_chapters ~repo ~summary =
    let open Json_decode in
    object_ ~scope:"chapters"
      (let* (terms, rules, grading, claims, craft) =
         let+ () = check_chapter_keys
         and+ terms = field ~scope:"chapters" "terms" (decode_terms_chapter ~repo ~summary)
         and+ rules = field ~scope:"chapters" "rules" decode_rules_chapter
         and+ grading = opt_field "grading" decode_grading_chapter
         and+ claims = opt_field "claims" decode_claims_chapter
         and+ craft = opt_field "craft" decode_craft_chapter in
         (terms, rules, grading, claims, craft) in
       fun _ ->
         Result.map (fun () -> (terms, rules, grading, claims, craft))
           (check_craft_disjoint rules grading craft)) in
  function
  | `Assoc _ as root ->
      let repo_hint =
        match assoc_opt "repo" root with
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | _ -> "repo" in
      let summary_hint =
        match assoc_opt "summary" root with
        | Some (`String s) when String.trim s <> "" -> String.trim s
        | _ -> "summary" in
      (let+ () = check_root_keys
       and+ version = decode_version
       and+ repo = decode_repo
       and+ summary = decode_summary
       and+ (terms, rules, grading, claims, craft) =
         (fun j ->
           match assoc_opt "chapters" j with
           | Some ch -> decode_chapters ~repo:repo_hint ~summary:summary_hint ch
           | None -> Error [ "chapters must be an object" ]) in
       { version; repo; summary; terms; rules; grading; claims; craft }) root
  | _ -> Error [ "context.json root must be a JSON object" ]

let parse_json ?expected_repo j = Json_decode.run (decode_doc ?expected_repo) j

let parse_string ?expected_repo raw = Json_decode.run_string (decode_doc ?expected_repo) raw

(* ---------- JSON encoder (for QCheck2 round-trip & tooling) ---------- *)

let str_list xs = `List (List.map (fun s -> `String s) xs)

let rule_to_json r =
  `Assoc ([
    ("id", `String r.r_id);
    ("severity", `String r.r_severity);
    ("scope", `String r.r_scope);
    ("enforcement", `String r.r_enforcement);
    ("text", `String r.r_text);
  ] @ (if r.r_owner_class then [ ("owner_class", `Bool true) ] else []))

let to_json doc =
  let terms_j =
    let cj = Concepts.to_json {
      Concepts.version = 1; repo = doc.repo; summary = doc.summary;
      terms = doc.terms.tc_terms; namespaces = doc.terms.tc_namespaces;
      invariants = doc.terms.tc_invariants;
    } in
    match cj with
    | `Assoc fs ->
        `Assoc (List.filter (fun (k, _) -> k = "terms" || k = "namespaces" || k = "invariants") fs)
    | other -> other in
  let rules_j = `Assoc [
    ("languages", `List (List.map (fun l -> `Assoc [
      ("name", `String l.ls_name);
      ("ext", str_list l.ls_ext);
      ("files", str_list l.ls_files);
      ("shebang", str_list l.ls_shebang);
      ("runs_in", str_list l.ls_runs_in);
      ("libs", str_list l.ls_libs);
    ]) doc.rules.rc_languages));
    ("data", `Assoc [ ("ext", str_list doc.rules.rc_data_ext); ("files", str_list doc.rules.rc_data_files) ]);
    ("surfaces", `Assoc [
      ("bp3_cli", str_list doc.rules.rc_surfaces_cli);
      ("skills", `String doc.rules.rc_surfaces_skills);
      ("driven_harnesses", str_list doc.rules.rc_surfaces_harnesses);
      ("forbidden_without_signoff", str_list doc.rules.rc_surfaces_forbidden);
    ]);
    ("rules", `List (List.map rule_to_json doc.rules.rc_rules));
    ("signoffs", `List (List.map (fun s -> `Assoc [
      ("date", `String s.so_date);
      ("who", `String s.so_who);
      ("owner_words", `String s.so_owner_words);
      ("signed", `String s.so_signed);
    ]) doc.rules.rc_signoffs));
  ] in
  let grading_opt =
    Option.map (fun g ->
      ("grading", `Assoc [
        ("title", `String g.gc_title);
        ("gate", `Assoc [ ("command", `String g.gc_gate_command); ("notes", `String g.gc_gate_notes) ]);
        ("severity_policy", `Assoc [
          ("needs_fix_on", str_list g.gc_needs_fix_on);
          ("ship_with_followups_on", str_list g.gc_ship_with_followups_on);
          ("deterministic_first", `String g.gc_deterministic_first);
          ("docs_only_commits", `String g.gc_docs_only_commits);
        ]);
        ("rules", `List (List.map rule_to_json g.gc_rules));
      ])) doc.grading in
  let claims_opt =
    Option.map (fun c ->
      ("claims", `Assoc [
        ("refresh_days", `Int c.cc_refresh_days);
        ("dossier", `String c.cc_dossier);
        ("claims", `List (List.map (fun cl -> `Assoc ([
          ("id", `String cl.cl_id);
          ("topic", `String cl.cl_topic);
          ("claim", `String cl.cl_claim);
        ] @ (match cl.cl_bp3_diff with Some d -> [ ("bp3_diff", `String d) ] | None -> [])
          @ [
            ("sources", `List (List.map (fun (l, u) -> `Assoc [ ("label", `String l); ("url", `String u) ]) cl.cl_sources));
            ("checked", `String cl.cl_checked);
          ])) c.cc_claims));
        ("lessons", `List (List.map (fun ln -> `Assoc [
          ("date", `String ln.ln_date);
          ("lesson", `String ln.ln_lesson);
          ("record", `String ln.ln_record);
        ]) c.cc_lessons));
      ])) doc.claims in
  let craft_opt =
    Option.map (fun crc ->
      let craft_rule_to_json r =
        `Assoc ([
          ("id", `String r.cr_id);
          ("scope", `String r.cr_scope);
          ("when", `String r.cr_when);
          ("prefer", `String r.cr_prefer);
          ("avoid", `String r.cr_avoid);
          ("severity", `String r.cr_severity);
          ("enforcement", `String r.cr_enforcement);
        ] @ (match r.cr_example with Some ex -> [ ("example", `String ex) ] | None -> [])) in
      ("craft", `Assoc [
        ("rules", `List (List.map craft_rule_to_json crc.crc_rules));
      ])) doc.craft in
  let ch_fields =
    [ ("terms", terms_j); ("rules", rules_j) ]
    @ List.filter_map Fun.id [ grading_opt; claims_opt; craft_opt ] in
  `Assoc [
    ("version", `Int doc.version);
    ("repo", `String doc.repo);
    ("summary", `String doc.summary);
    ("chapters", `Assoc ch_fields);
  ]

(* ---------- Composable per-domain Repo Book scaffold (pure) ---------- *)

type domain_fragment = {
  df_terms : Concepts.term list;
  df_invariants : Concepts.invariant list;
  df_languages : lang_spec list;
  df_data_ext : string list;
  df_surfaces_cli : string list;
  df_forbidden : string list;
  df_grading_rules : rule list;
  df_craft_rules : craft_rule list;
}

let fragment_for_domain ~repo = function
  | Backpack.Llm_tool ->
      {
        df_terms = [
          { Concepts.t_name = "envelope";
            t_definition =
              "Dewey 4-class HTTP JSON Response emitted on stdout ({ok:true, status:2xx, data} | {ok:false, status:4xx|5xx, error:{code, facts, guidance, retryable?, retry_after_ms?}}); stderr carries logs only.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "exit-class";
            t_definition =
              "4-class POSIX exit mapping: 2xx -> 0, 4xx (except 408/424/429) -> 2 (caller fix args), 408/424/429/502/503/504 -> 3 (retryable dep/timeout), 5xx -> 1 (internal/IO).";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "health";
            t_definition =
              "Required `<bin> health` verb returning HTTP 200 {ok:true, status:200, data:{status, version, binary, ...}}.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "schema";
            t_definition =
              "Required `<bin> schema` verb returning HTTP 200 {ok:true, status:200, data:{version, verbs, error_codes, exit_codes, ...}} for runtime LLM introspection.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "handle";
            t_definition =
              "Opaque short identifier or path returned in `data` so private storage stays encapsulated behind the CLI.";
            t_code_ref = None; t_aliases = [] };
        ];
        df_invariants = [
          { Concepts.inv_id = "stdout-http-json";
            inv_rule =
              "Machine probes (<bin> health, <bin> schema), piped/redirected stdout, and mutating writes emit exactly one valid HTTP JSON Response envelope on stdout ({ok, status, data|error}); human-facing read/list/status commands may default to aligned UTF-8 tables on TTY stdout (isatty(stdout) only, never stdin) with explicit --format table|list|json (--format list on collection commands only) and NO_COLOR compliance for any TTY ANSI styling; stderr carries diagnostics only.";
            inv_enforced_by = None };
          { Concepts.inv_id = "dewey-exit-classes";
            inv_rule =
              "Exit code always matches the Dewey 4-class HTTP mapping across every output mode (json, table, list): 2xx->0, 4xx->2, 408/424/429/502/503/504->3, 5xx->1.";
            inv_enforced_by = None };
          { Concepts.inv_id = "self-describing-cli";
            inv_rule =
              "Ship deterministic `<bin> health` (status, version, binary) and `<bin> schema` (version, verbs, error_codes, exit_codes) verbs; verify release version provenance across three points (intended git tag, built release artifact, and installed $PATH binary) even when health and schema agree, and never assume bp3 release rewrites downstream language version literals.";
            inv_enforced_by = None };
          { Concepts.inv_id = "zero-daemon-composable";
            inv_rule =
              "Run as a zero-daemon subprocess with non-interactive defaults and bounded output suitable for LLM callers.";
            inv_enforced_by = None };
          { Concepts.inv_id = "private-store-public-handles";
            inv_rule =
              "Keep internal storage private; callers interact strictly through documented CLI verbs and returned handles.";
            inv_enforced_by = None };
        ];
        df_languages = [];
        df_data_ext = [];
        df_surfaces_cli = [ repo ^ " health"; repo ^ " schema" ];
        df_forbidden = [ "background daemon"; "interactive TTY prompt"; "unstructured stdout logs or non-JSON piped/probe output" ];
        df_grading_rules = [
          { r_id = "http-envelope-parity";
            r_severity = "critical";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "Machine probes (health, schema), piped/redirected stdout, and mutating writes must emit one HTTP JSON envelope on stdout; human-facing read/list/status commands may auto-select aligned UTF-8 tables strictly on isatty(stdout) (never stdin) with explicit --format table|list|json (--format list on collections only) and NO_COLOR compliance for TTY styling, while preserving identical Dewey 4-class exit codes (2xx->0, 4xx->2, 408/424/429/502/503/504->3, 5xx->1) in all modes.";
            r_owner_class = false };
          { r_id = "health-schema-verbs";
            r_severity = "major";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "Keep `<bin> health` (status, version, binary) and `<bin> schema` (version, verbs, error_codes, exit_codes) accurate and in sync with implemented verbs; verify three-point release version provenance independently (intended git tag vs built release artifact vs installed $PATH executable) even when health and schema agree, and never assume bp3 release rewrites downstream version literals.";
            r_owner_class = false };
        ];
        df_craft_rules = [
          { cr_id = "craft.stdout-json-only";
            cr_scope = "errors";
            cr_when = "Emitting CLI output or handling failures";
            cr_prefer = "Single structured HTTP JSON envelope on piped/redirected stdout, probes (health/schema), and writes; aligned UTF-8 tables on TTY stdout via isatty(stdout) with explicit --format table|list|json and NO_COLOR compliance for ANSI styling; route diagnostics to stderr";
            cr_avoid = "Unstructured stdout logs, stdin-based TTY inference, plain-text stdout errors on pipes/probes, or stderr-only error envelopes";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
          { cr_id = "craft.bounded-tool-output";
            cr_scope = "design";
            cr_when = "Returning list, search, or content payloads to LLM callers";
            cr_prefer = "Bounded default limits, explicit pagination/slices, and concise handles";
            cr_avoid = "Unbounded dumps that blow caller context windows";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
          { cr_id = "craft.actionable-error-guidance";
            cr_scope = "errors";
            cr_when = "Returning 4xx/5xx error responses";
            cr_prefer = "Stable E_* code, structured facts, and one-line corrective guidance (plus retryable when 408/424/429/502/503/504)";
            cr_avoid = "Opaque error strings without recovery hints";
            cr_severity = "minor";
            cr_enforcement = "grader";
            cr_example = None };
        ];
      }
  | Backpack.Web_automation ->
      {
        df_terms = [
          { Concepts.t_name = "profile";
            t_definition =
              "Human-owned least-privilege scope fence pinning provider, vault key name (never value), allowed resources/origins, allowed verbs, and allowed sinks; out-of-scope calls fail closed with HTTP 403.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "vault-auth";
            t_definition =
              "Out-of-band credential boundary via Automic Vault (av proxy or av inject --mode=fd) so raw secrets never enter CLI flags, env, stdout, stderr, or LLM context.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "plan-apply";
            t_definition =
              "Idempotent dry-run plan default for mutating external operations; explicit --apply executes through vault auth, writes minted secrets to atomic 0600 or vault sinks, and emits redacted receipts only.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "human-boundary";
            t_definition =
              "Hard stop (HTTP 428 E_HUMAN_ACTION_REQUIRED or human-actor node) for one-time portal setup, 2FA/OAuth consent, or CAPTCHA/anti-bot gates; never bypass access or bot controls.";
            t_code_ref = None; t_aliases = [] };
        ];
        df_invariants = [
          { Concepts.inv_id = "api-first-no-self-bot";
            inv_rule =
              "Prefer official APIs/Bot/OAuth for third-party services; restrict browser automation to owned apps or explicit human-attached flows and never automate ToS-forbidden user accounts.";
            inv_enforced_by = None };
          { Concepts.inv_id = "least-privilege-profiles";
            inv_rule =
              "Every external call binds to an explicit human-owned profile and fails closed (403) before vault auth if target resource, origin, verb, or sink is outside the allowlist.";
            inv_enforced_by = None };
          { Concepts.inv_id = "zero-secret-in-llm-context";
            inv_rule =
              "Refuse raw secrets in CLI args and never emit tokens, cookies, or full webhook URLs to stdout, stderr, plans, or receipts; write minted secrets only to allowed 0600 or vault sinks.";
            inv_enforced_by = None };
          { Concepts.inv_id = "plan-before-apply";
            inv_rule =
              "Mutating verbs default to idempotent dry-run plan; require explicit --apply for live external side effects.";
            inv_enforced_by = None };
          { Concepts.inv_id = "hard-stop-human-boundary";
            inv_rule =
              "Return HTTP 428 / E_HUMAN_ACTION_REQUIRED on expired auth, 2FA, one-time portal setup, or CAPTCHA/bot gates; never attempt to solve or evade anti-bot challenges.";
            inv_enforced_by = None };
        ];
        df_languages = [];
        df_data_ext = [];
        df_surfaces_cli = [];
        df_forbidden =
          [ "raw secret in CLI args or stdout"; "shared personal browser profile"; "CAPTCHA or anti-bot bypass" ];
        df_grading_rules = [
          { r_id = "secret-redaction-boundary";
            r_severity = "critical";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "No token, cookie, or minted secret URL may appear in stdout, stderr, plan files, or test logs; verify redaction and atomic 0600/vault sink handling.";
            r_owner_class = false };
          { r_id = "profile-fence-fail-closed";
            r_severity = "major";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "Enforce profile resource, origin, verb, and sink allowlists before invoking vault auth or outbound network calls, returning 403 on any out-of-scope request.";
            r_owner_class = false };
        ];
        df_craft_rules = [
          { cr_id = "craft.no-raw-secrets-in-artifacts";
            cr_scope = "data";
            cr_when = "Handling credentials, cookies, or minted secret URLs";
            cr_prefer = "Out-of-band vault auth (av proxy / FD mode), atomic 0600 or vault sinks, and redacted receipts";
            cr_avoid = "CLI secret flags, plaintext state dumps, or echoing tokens to stdout/stderr";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
          { cr_id = "craft.idempotent-plan-apply";
            cr_scope = "design";
            cr_when = "Designing external provisioning or mutating automation verbs";
            cr_prefer = "Dry-run plan default, idempotent ensure-* semantics, and explicit --apply";
            cr_avoid = "Blind non-idempotent writes on default invocation";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
          { cr_id = "craft.fail-closed-scope-fence";
            cr_scope = "functions";
            cr_when = "Authorizing profile targets, origins, verbs, or local sink paths";
            cr_prefer = "Explicit allowlist checks before vault/network I/O returning 403 E_SCOPE_DENIED";
            cr_avoid = "Wildcard/ambient credentials or denylist-only path filtering";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
        ];
      }
  | Backpack.Rich_web_ui ->
      {
        df_terms = [
          { Concepts.t_name = "embedded-assets";
            t_definition =
              "Deterministic static bundle emitted by an offline frontend build (e.g. web/ -> libs/ui/web/static/ -> gen_assets.ml) and compiled into the OCaml binary so runtime has zero Node/npm or CDN dependencies.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "offline-vite-boundary";
            t_definition =
              "Lockfile-pinned, build-time-only Vite + Svelte 5 + TypeScript toolchain isolated outside libs/ (zero dune file) so dune build / dune test (make check-full) stays 100% pure OCaml with zero Node or network calls.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "svelte-runes";
            t_definition =
              "Svelte 5 fine-grained reactive signals ($state, $derived, $effect) with zero Virtual DOM, TypeScript, scoped per-widget CSS, and svelte-check verification.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "authoritative-rev";
            t_definition =
              "Server-authoritative state with monotonic revision numbers and optimistic concurrency checks (HTTP 409 on stale rev) so browser panes never split-brain from the OCaml backend.";
            t_code_ref = None; t_aliases = [] };
          { Concepts.t_name = "csp-csrf-fence";
            t_definition =
              "Browser mutation boundary enforcing Origin / Sec-Fetch-Site + JSON content-type checks on all mutating HTTP routes, CSP script-src 'self', and zero innerHTML/eval.";
            t_code_ref = None; t_aliases = [] };
        ];
        df_invariants = [
          { Concepts.inv_id = "zero-runtime-node-or-cdn";
            inv_rule =
              "Runtime serves embedded static assets directly from pure OCaml HTTP/JSON (+ SSE or versioned polling) with zero Node/npm processes and zero external CDN phone-home.";
            inv_enforced_by = None };
          { Concepts.inv_id = "offline-build-boundary";
            inv_rule =
              "Frontend Vite/Svelte 5/TypeScript build lives outside libs/ (zero dune file), stays lockfile-pinned offline, and emits deterministic static bundles so dune build / dune test stays 100% pure OCaml.";
            inv_enforced_by = None };
          { Concepts.inv_id = "server-authoritative-state";
            inv_rule =
              "All domain mutations validate against server-authoritative state with monotonic rev / optimistic concurrency; browser stores stay read-only projections with zero split-brain.";
            inv_enforced_by = None };
          { Concepts.inv_id = "csrf-csp-no-unsafe-dom";
            inv_rule =
              "Every mutating HTTP route enforces Origin/Sec-Fetch-Site/JSON CSRF checks, serves Content-Security-Policy script-src 'self', and forbids innerHTML/eval.";
            inv_enforced_by = None };
          { Concepts.inv_id = "explicit-widget-teardown";
            inv_rule =
              "Imperative pane/chart primitives (dockview-core v8.11+, lightweight-charts v5.4+) wire symmetric mount()/unmount() cleanup for listeners, observers, SSE/poll handles, and chart instances.";
            inv_enforced_by = None };
          { Concepts.inv_id = "mobile-first-responsive";
            inv_rule =
              "Author mobile-first (<768px stacked/tabbed 100dvh, zero horizontal overflow at 390px without root overflow-x: hidden clipping, min-w-0 flex wrapping, >=24px/44px touch targets) before layering tablet (768..1279px) and desktop (>=1280px multi-pane Dockview); guard Vim Normal-mode shortcuts against input/textarea/select/contenteditable/IME focus.";
            inv_enforced_by = None };
        ];
        df_languages = [
          { ls_name = "ocaml";
            ls_ext = [ ".ml"; ".mli" ];
            ls_files = [ "dune"; "dune-project" ];
            ls_shebang = [];
            ls_runs_in = [];
            ls_libs = [ "yojson"; "unix" ] };
          { ls_name = "node";
            ls_ext = [ ".ts"; ".svelte"; ".mjs"; ".js" ];
            ls_files = [];
            ls_shebang = [];
            ls_runs_in = [];
            ls_libs =
              [ "svelte"; "@sveltejs/*"; "typescript"; "svelte-check";
                "vite"; "dockview-core"; "lightweight-charts" ] };
        ];
        df_data_ext = [ ".css"; ".html" ];
        df_surfaces_cli = [];
        df_forbidden =
          [ "runtime Node/npm server or external CDN scripts";
            "React / Virtual DOM runtime";
            "innerHTML or eval DOM injection";
            "dune file inside web/ or ui/ frontend toolchain dir" ];
        df_grading_rules = [
          { r_id = "csrf-csp-unsafe-dom";
            r_severity = "critical";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "Every mutating HTTP route must enforce Origin/Sec-Fetch-Site + JSON CSRF checks, responses must emit CSP script-src 'self', and frontend code must contain zero innerHTML/eval or external CDN URLs.";
            r_owner_class = false };
          { r_id = "offline-asset-boundary";
            r_severity = "major";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "Keep the lockfile-pinned Vite/Svelte 5 toolchain outside libs/ with zero dune file, verify svelte-check passes, and keep dune build / dune test (make check-full) 100% pure OCaml with zero Node or network calls.";
            r_owner_class = false };
          { r_id = "mobile-first-responsive-gate";
            r_severity = "major";
            r_scope = "code";
            r_enforcement = "grader";
            r_text =
              "Verify mobile-first breakpoints (<768px stacked/tabbed 100dvh, 768..1279px compact 2-col/drawer, >=1280px multi-pane), zero horizontal overflow at 390px without root overflow-x: hidden clipping (min-w-0 flex children + scoped overflow-x: auto only on tables/charts), >=24px/44px touch targets, and input/IME-safe Vim shortcuts.";
            r_owner_class = false };
        ];
        df_craft_rules = [
          { cr_id = "craft.server-authoritative-rev";
            cr_scope = "state";
            cr_when = "Mutating shared terminal/workbench state from the browser UI";
            cr_prefer = "Server-authoritative state with monotonic rev and optimistic concurrency conflict responses (HTTP 409)";
            cr_avoid = "Client-side shadow truth or silent last-write-wins mutations that split-brain panes";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
          { cr_id = "craft.explicit-pane-teardown";
            cr_scope = "functions";
            cr_when = "Mounting imperative dockview-core panels or lightweight-charts canvases";
            cr_prefer = "Symmetric mount()/unmount() teardown releasing ResizeObservers, event listeners, chart instances, and SSE/poll streams (plus toJSON()/fromJSON() layout persistence)";
            cr_avoid = "Leaked subscriptions, dangling timers, or detached DOM listeners on panel close";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
          { cr_id = "craft.svelte5-runes";
            cr_scope = "modules";
            cr_when = "Authoring reactive UI components and per-widget state";
            cr_prefer = "Svelte 5 Runes ($state/$derived/$effect), TypeScript, and scoped per-widget CSS checked by svelte-check";
            cr_avoid = "React/Virtual DOM runtimes, legacy Svelte 4 $: reactivity, or hand-rolled vanilla DOM glue";
            cr_severity = "major";
            cr_enforcement = "grader";
            cr_example = None };
        ];
      }

let default_for_domains ~repo ~today (domains : Backpack.domain list) : t option =
  match Backpack.canonicalize_domains domains with
  | [] -> None
  | ds ->
      let labels = List.map Backpack.domain_to_string ds in
      let label_str = String.concat " + " labels in
      let flags_str =
        String.concat " " (List.map (fun l -> "--domain " ^ l) labels) in
      let frags = List.map (fragment_for_domain ~repo) ds in
      let has_llm_tool = List.mem Backpack.Llm_tool ds in
      Some {
        version = 1;
        repo;
        summary =
          Printf.sprintf "%s — %s repo scaffolded by bp3." repo label_str;
        terms = {
          tc_terms = List.concat_map (fun f -> f.df_terms) frags;
          tc_namespaces = [];
          tc_invariants = List.concat_map (fun f -> f.df_invariants) frags;
        };
        rules = {
          rc_languages =
            { ls_name = "bash";
              ls_ext = [ ".sh"; ".bash" ];
              ls_files = [];
              ls_shebang = [ "bash"; "sh" ];
              ls_runs_in = [];
              ls_libs = [ "posix"; "git"; "jq" ] }
            :: List.concat_map (fun f -> f.df_languages) frags;
          rc_data_ext =
            [ ".md"; ".json"; ".jsonl"; ".yaml"; ".toml"; ".txt" ]
            @ List.concat_map (fun f -> f.df_data_ext) frags;
          rc_data_files = [ "Makefile"; ".gitignore" ];
          rc_surfaces_cli = repo :: List.concat_map (fun f -> f.df_surfaces_cli) frags;
          rc_surfaces_skills =
            if has_llm_tool then "thin generated SKILL.md installed via bp3 tool install"
            else "repo skills and docs";
          rc_surfaces_harnesses = [ "agy"; "claude"; "pi"; "codex" ];
          rc_surfaces_forbidden = List.concat_map (fun f -> f.df_forbidden) frags;
          rc_rules = [
            { r_id = "constraints-signoff";
              r_severity = "critical";
              r_scope = "stack";
              r_enforcement = "owner_signoff";
              r_text =
                "Adding or removing a language, library, or top-level CLI surface requires a new dated owner-words entry in context.json#chapters.rules.signoffs[].";
              r_owner_class = true };
          ];
          rc_signoffs = [
            { so_date = today;
              so_who = "owner";
              so_owner_words = "Scaffolded via bp3 init-repo " ^ flags_str;
              so_signed =
                Printf.sprintf "Default %s contract and starter stack" label_str };
          ];
        };
        grading = Some {
          gc_title = Printf.sprintf "Grading %s (%s)" repo label_str;
          gc_gate_command = "make check-full";
          gc_gate_notes =
            Printf.sprintf "Verify %s invariants and domain conformance." label_str;
          gc_needs_fix_on = [ "critical"; "major" ];
          gc_ship_with_followups_on = [ "minor" ];
          gc_deterministic_first =
            if has_llm_tool then "Run make check-full and bp3 tool check before shipping."
            else "Run make check-full before shipping.";
          gc_docs_only_commits =
            "Verify context.json and backpack.json parse cleanly.";
          gc_rules = List.concat_map (fun f -> f.df_grading_rules) frags;
        };
        claims = None;
        craft = Some {
          crc_rules = List.concat_map (fun f -> f.df_craft_rules) frags;
        };
      }

(* ---------- Pure 90-day staleness detection (never fails make lint) ---------- *)

let stale_context_claims ~today ?max_age_days (doc : t) =
  match doc.claims, days_from_civil_str today with
  | None, _ | _, None -> []
  | Some c, Some today_days ->
      let cap = Option.value max_age_days ~default:c.cc_refresh_days in
      List.filter_map (fun cl ->
        match days_from_civil_str cl.cl_checked with
        | Some d when today_days - d > cap -> Some cl.cl_id
        | _ -> None) c.cc_claims

(* ---------- Deterministic Brief grading renderer ---------- *)

let contains_ci haystack needle =
  let h = String.lowercase_ascii haystack in
  let n = String.lowercase_ascii needle in
  let hlen = String.length h and nlen = String.length n in
  if nlen = 0 then true
  else if nlen > hlen then false
  else
    let rec go i =
      if i + nlen > hlen then false
      else if String.sub h i nlen = n then true
      else go (i + 1) in
    go 0

let mentions_absent_script ~has_receipt ~has_red_first s =
  (not has_receipt && contains_ci s "scripts/receipt")
  || (not has_red_first && contains_ci s "scripts/red-first")

let non_empty_trimmed opt =
  Option.bind opt (fun s ->
    let t = String.trim s in
    if t = "" then None else Some t)

let effective_gate_command ?gate_override ?(has_receipt = true) ?(has_red_first = true) (g : grading_chapter) =
  if mentions_absent_script ~has_receipt ~has_red_first g.gc_gate_command then
    non_empty_trimmed gate_override
  else
    non_empty_trimmed (Some g.gc_gate_command)

let render_grading_for_brief ?gate_override ?(has_receipt = true) ?(has_red_first = true) (g : grading_chapter) =
  let buf = Buffer.create 512 in
  Printf.bprintf buf "# %s\n\n" g.gc_title;
  Buffer.add_string buf "## Gate\n";
  (match effective_gate_command ?gate_override ~has_receipt ~has_red_first g with
   | Some cmd -> Printf.bprintf buf "- Command: `%s`\n" cmd
   | None -> Buffer.add_string buf "- Run the repo's documented test gate.\n");
  if g.gc_gate_notes <> ""
     && not (mentions_absent_script ~has_receipt ~has_red_first g.gc_gate_notes) then
    Printf.bprintf buf "- %s\n" g.gc_gate_notes;
  Printf.bprintf buf "\n## Severity policy\n- needs_fix on: %s\n" (String.concat ", " g.gc_needs_fix_on);
  if g.gc_ship_with_followups_on <> [] then
    Printf.bprintf buf "- ship with FOLLOW-UPS on: %s\n" (String.concat ", " g.gc_ship_with_followups_on);
  if g.gc_deterministic_first <> ""
     && not (mentions_absent_script ~has_receipt ~has_red_first g.gc_deterministic_first) then
    Printf.bprintf buf "- Deterministic first: %s\n" g.gc_deterministic_first;
  if g.gc_docs_only_commits <> "" then
    Printf.bprintf buf "- Docs-only commits: %s\n" g.gc_docs_only_commits;
  Buffer.add_string buf "\n## Rules\n";
  List.iter (fun r ->
    let oc = if r.r_owner_class then ", owner-class" else "" in
    Printf.bprintf buf "- `[%s]` (%s, %s%s): %s\n" r.r_id r.r_severity r.r_enforcement oc r.r_text)
    g.gc_rules;
  String.trim (Buffer.contents buf)

let render_craft_for_brief (c : craft_chapter) =
  let buf = Buffer.create 512 in
  Buffer.add_string buf "# Repo craft rules (context.json#chapters.craft)\n\n";
  List.iter (fun r ->
    Printf.bprintf buf "- `[%s]` (%s, scope: %s, enforcement: %s)\n"
      r.cr_id r.cr_severity r.cr_scope r.cr_enforcement;
    Printf.bprintf buf "  - When: %s\n  - Prefer: %s\n  - Avoid: %s\n"
      r.cr_when r.cr_prefer r.cr_avoid;
    (match r.cr_example with
     | Some ex -> Printf.bprintf buf "  - Example: %s\n" ex
     | None -> ()))
    c.crc_rules;
  String.trim (Buffer.contents buf)

(* ---------- Section-level E_PROTECTED_FILE diff guard for context.json ---------- *)

let chapter_field key json =
  match Json_decode.assoc_opt "chapters" json with
  | Some (`Assoc _ as ch) ->
      Option.map Quest_spec.canonicalize_json (Json_decode.assoc_opt key ch)
  | _ -> None

(* Allows edits to context.json#chapters.terms and chapters.claims (and summary);
   refuses edits to context.json#chapters.rules, chapters.grading, or chapters.craft
   (and deletion/creation or malformed JSON) with E_PROTECTED_FILE unless --allow-protected. *)
let context_diff_violations ~before_json ~after_json =
  match before_json, after_json with
  | Some b_raw, Some a_raw ->
      (try
         let bj = Yojson.Safe.from_string b_raw in
         let aj = Yojson.Safe.from_string a_raw in
         match bj, aj with
         | `Assoc _, `Assoc _ ->
             let eq_opt a b = match a, b with
               | None, None -> true
               | Some x, Some y -> Yojson.Safe.equal x y
               | _ -> false in
             let bad =
               [ "rules"; "grading"; "craft" ]
               |> List.filter_map (fun ch ->
                    if eq_opt (chapter_field ch bj) (chapter_field ch aj) then None
                    else Some (Layout.repo_context_file ^ "#chapters." ^ ch)) in
             if bad = [] then Ok () else Error bad
         | _ -> Error [ Layout.repo_context_file ]
       with Yojson.Json_error _ -> Error [ Layout.repo_context_file ])
  | _ -> Error [ Layout.repo_context_file ]

(* ---------- Disk loader (read-only) ---------- *)

let load_opt ?expected_repo root =
  let p = Filename.concat root Layout.repo_context_file in
  if not (Sys.file_exists p) || Sys.is_directory p then Ok None
  else
    let raw = Gitx.read_file_or p "" in
    match parse_string ?expected_repo raw with
    | Ok doc -> Ok (Some doc)
    | Error es -> Error es
