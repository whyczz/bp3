(* governance — pure OCaml parser, validator, JSON codec, Brief grading
   renderer, 90-day context staleness detector, and section-level
   E_PROTECTED_FILE diff guard for the unified Repo Book context.json
   (chapters: {terms, rules, grading, claims}; Ticket #18 gov.1). *)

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
  cr_scope : string;        (* "data" | "state" | "functions" | "errors" | "modules" *)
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
let valid_craft_scopes = [ "data"; "state"; "functions"; "errors"; "modules" ]
let valid_craft_severities = [ "major"; "minor" ]
let valid_craft_enforcements = [ "design"; "grader"; "deterministic" ]

let valid_dotted_slug s =
  s <> ""
  && List.for_all Store.valid_slug (String.split_on_char '.' s)

let assoc_opt k = function
  | `Assoc fs -> List.assoc_opt k fs
  | _ -> None

let non_empty_str = function
  | Some (`String s) ->
      let t = String.trim s in
      if t = "" then None else Some t
  | _ -> None

let parse_str_list ~field ~allow_empty ~errs obj =
  match assoc_opt field obj with
  | None | Some `Null ->
      if allow_empty then []
      else (errs := (field ^ " must be a non-empty array of strings") :: !errs; [])
  | Some (`List xs) ->
      let out = ref [] in
      List.iteri (fun idx x ->
        match x with
        | `String s when String.trim s <> "" -> out := String.trim s :: !out
        | _ -> errs := (Printf.sprintf "%s[%d] must be a non-empty string" field idx) :: !errs) xs;
      let res = List.rev !out in
      if (not allow_empty) && res = [] then
        errs := (field ^ " must be a non-empty array") :: !errs;
      res
  | Some _ ->
      errs := (field ^ " must be an array of strings") :: !errs;
      []

let valid_date s = Quest_spec.valid_date_yyyy_mm_dd s

let days_from_civil_str s =
  if not (valid_date s) then None
  else
    let y = int_of_string (String.sub s 0 4) in
    let m = int_of_string (String.sub s 5 2) in
    let d = int_of_string (String.sub s 8 2) in
    Some (Store.days_from_civil y m d)

let check_unique ~kind ~errs items =
  let seen = Hashtbl.create 16 in
  List.iter (fun id ->
    if id <> "" then begin
      if Hashtbl.mem seen id then
        errs := (Printf.sprintf "duplicate %s: %s" kind id) :: !errs
      else Hashtbl.add seen id ()
    end) items

let parse_rule prefix idx ~errs j =
  let p = Printf.sprintf "%s[%d]" prefix idx in
  match j with
  | `Assoc _ ->
      let r_id = match non_empty_str (assoc_opt "id" j) with
        | Some s when Store.valid_slug s -> s
        | Some s -> errs := (p ^ ".id is not a valid slug: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".id must be a non-empty slug") :: !errs; "" in
      let r_severity = match non_empty_str (assoc_opt "severity" j) with
        | Some s when List.mem s valid_severities -> s
        | Some s -> errs := (p ^ ".severity invalid: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".severity must be critical|major|minor") :: !errs; "" in
      let r_scope = match non_empty_str (assoc_opt "scope" j) with
        | Some s when List.mem s valid_scopes -> s
        | Some s -> errs := (p ^ ".scope invalid: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".scope must be stack|design|code|grade|release") :: !errs; "" in
      let r_enforcement = match non_empty_str (assoc_opt "enforcement" j) with
        | Some s when List.mem s valid_enforcements -> s
        | Some s -> errs := (p ^ ".enforcement invalid: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".enforcement must be deterministic|grader|owner_signoff") :: !errs; "" in
      let r_text = match non_empty_str (assoc_opt "text" j) with
        | Some s -> s
        | None -> errs := (p ^ ".text must be a non-empty string") :: !errs; "" in
      let r_owner_class = match assoc_opt "owner_class" j with
        | None | Some `Null -> false
        | Some (`Bool b) -> b
        | Some _ -> errs := (p ^ ".owner_class must be a boolean") :: !errs; false in
      Some { r_id; r_severity; r_scope; r_enforcement; r_text; r_owner_class }
  | _ ->
      errs := (p ^ " must be an object") :: !errs;
      None

let parse_rules_list prefix ~allow_empty ~errs obj =
  match assoc_opt "rules" obj with
  | None | Some `Null ->
      if allow_empty then []
      else (errs := (prefix ^ " must be a non-empty array") :: !errs; [])
  | Some (`List xs) ->
      let rs = List.mapi (fun i x -> parse_rule prefix i ~errs x) xs |> List.filter_map Fun.id in
      if (not allow_empty) && rs = [] then
        errs := (prefix ^ " must be a non-empty array") :: !errs;
      check_unique ~kind:(prefix ^ " id") ~errs (List.map (fun r -> r.r_id) rs);
      rs
  | Some _ ->
      errs := (prefix ^ " must be an array") :: !errs;
      []

let parse_lang_spec idx ~errs j =
  let p = Printf.sprintf "chapters.rules.languages[%d]" idx in
  match j with
  | `Assoc _ ->
      let ls_name = match non_empty_str (assoc_opt "name" j) with
        | Some s -> s
        | None -> errs := (p ^ ".name must be a non-empty string") :: !errs; "" in
      let ls_ext = parse_str_list ~field:"ext" ~allow_empty:true ~errs j in
      let ls_files = parse_str_list ~field:"files" ~allow_empty:true ~errs j in
      let ls_shebang = parse_str_list ~field:"shebang" ~allow_empty:true ~errs j in
      let ls_runs_in = parse_str_list ~field:"runs_in" ~allow_empty:true ~errs j in
      let ls_libs = parse_str_list ~field:"libs" ~allow_empty:true ~errs j in
      Some { ls_name; ls_ext; ls_files; ls_shebang; ls_runs_in; ls_libs }
  | _ ->
      errs := (p ^ " must be an object") :: !errs;
      None

let parse_signoff idx ~errs j =
  let p = Printf.sprintf "chapters.rules.signoffs[%d]" idx in
  match j with
  | `Assoc _ ->
      let so_date = match non_empty_str (assoc_opt "date" j) with
        | Some s when valid_date s -> s
        | Some s -> errs := (p ^ ".date invalid: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".date must be YYYY-MM-DD") :: !errs; "" in
      let so_who = match non_empty_str (assoc_opt "who" j) with
        | Some s -> s
        | None -> errs := (p ^ ".who must be a non-empty string") :: !errs; "" in
      let so_owner_words = match non_empty_str (assoc_opt "owner_words" j) with
        | Some s -> s
        | None -> errs := (p ^ ".owner_words must be a non-empty string") :: !errs; "" in
      let so_signed = match non_empty_str (assoc_opt "signed" j) with
        | Some s -> s
        | None -> errs := (p ^ ".signed must be a non-empty string") :: !errs; "" in
      Some { so_date; so_who; so_owner_words; so_signed }
  | _ ->
      errs := (p ^ " must be an object") :: !errs;
      None

let parse_terms_chapter ~repo ~summary ~errs obj =
  match obj with
  | `Assoc fs ->
      (* Reuse Concepts.parse_json by projecting repo & summary *)
      let synthetic = `Assoc (("version", `Int 1) :: ("repo", `String repo) :: ("summary", `String summary) :: fs) in
      (match Concepts.parse_json synthetic with
       | Ok c ->
           { tc_terms = c.Concepts.terms;
             tc_namespaces = c.Concepts.namespaces;
             tc_invariants = c.Concepts.invariants }
       | Error es ->
           List.iter (fun e -> errs := ("chapters.terms: " ^ e) :: !errs) es;
           { tc_terms = []; tc_namespaces = []; tc_invariants = [] })
  | _ ->
      errs := "chapters.terms must be an object" :: !errs;
      { tc_terms = []; tc_namespaces = []; tc_invariants = [] }

let parse_rules_chapter ~errs = function
  | `Assoc _ as o ->
      let rc_languages = match assoc_opt "languages" o with
        | Some (`List xs) ->
            let ls = List.mapi (fun i x -> parse_lang_spec i ~errs x) xs |> List.filter_map Fun.id in
            if ls = [] then errs := "chapters.rules.languages must be a non-empty array" :: !errs;
            check_unique ~kind:"language name" ~errs (List.map (fun l -> l.ls_name) ls);
            ls
        | _ -> errs := "chapters.rules.languages must be a non-empty array" :: !errs; [] in
      let (rc_data_ext, rc_data_files) = match assoc_opt "data" o with
        | Some (`Assoc _ as d) ->
            (parse_str_list ~field:"ext" ~allow_empty:true ~errs d,
             parse_str_list ~field:"files" ~allow_empty:true ~errs d)
        | _ -> errs := "chapters.rules.data must be an object" :: !errs; ([], []) in
      let (rc_surfaces_cli, rc_surfaces_skills, rc_surfaces_harnesses, rc_surfaces_forbidden) =
        match assoc_opt "surfaces" o with
        | Some (`Assoc _ as s) ->
            let cli = parse_str_list ~field:"bp3_cli" ~allow_empty:true ~errs s in
            let sk = match non_empty_str (assoc_opt "skills" s) with Some v -> v | None -> "" in
            let hr = parse_str_list ~field:"driven_harnesses" ~allow_empty:true ~errs s in
            let fb = parse_str_list ~field:"forbidden_without_signoff" ~allow_empty:true ~errs s in
            (cli, sk, hr, fb)
        | _ -> errs := "chapters.rules.surfaces must be an object" :: !errs; ([], "", [], []) in
      let rc_rules = parse_rules_list "chapters.rules.rules" ~allow_empty:true ~errs o in
      let rc_signoffs = match assoc_opt "signoffs" o with
        | Some (`List xs) ->
            let ss = List.mapi (fun i x -> parse_signoff i ~errs x) xs |> List.filter_map Fun.id in
            if ss = [] then errs := "chapters.rules.signoffs must be a non-empty array" :: !errs;
            ss
        | _ -> errs := "chapters.rules.signoffs must be a non-empty array" :: !errs; [] in
      { rc_languages; rc_data_ext; rc_data_files; rc_surfaces_cli;
        rc_surfaces_skills; rc_surfaces_harnesses; rc_surfaces_forbidden;
        rc_rules; rc_signoffs }
  | _ ->
      errs := "chapters.rules must be an object" :: !errs;
      { rc_languages = []; rc_data_ext = []; rc_data_files = []; rc_surfaces_cli = [];
        rc_surfaces_skills = ""; rc_surfaces_harnesses = []; rc_surfaces_forbidden = [];
        rc_rules = []; rc_signoffs = [] }

let parse_grading_chapter ~errs = function
  | `Assoc _ as o ->
      let gc_title = match non_empty_str (assoc_opt "title" o) with
        | Some s -> s
        | None -> errs := "chapters.grading.title must be a non-empty string" :: !errs; "" in
      let (gc_gate_command, gc_gate_notes) = match assoc_opt "gate" o with
        | Some (`Assoc _ as g) ->
            let cmd = match non_empty_str (assoc_opt "command" g) with
              | Some s -> s
              | None -> errs := "chapters.grading.gate.command must be a non-empty string" :: !errs; "" in
            let notes = match assoc_opt "notes" g with
              | Some (`String s) -> String.trim s
              | None | Some `Null -> ""
              | Some _ -> errs := "chapters.grading.gate.notes must be a string" :: !errs; "" in
            (cmd, notes)
        | _ -> errs := "chapters.grading.gate must be an object" :: !errs; ("", "") in
      let (gc_needs_fix_on, gc_ship_with_followups_on, gc_deterministic_first, gc_docs_only_commits) =
        match assoc_opt "severity_policy" o with
        | Some (`Assoc _ as sp) ->
            let nf = parse_str_list ~field:"needs_fix_on" ~allow_empty:false ~errs sp in
            let sf = parse_str_list ~field:"ship_with_followups_on" ~allow_empty:true ~errs sp in
            let df = match non_empty_str (assoc_opt "deterministic_first" sp) with Some s -> s | None -> "" in
            let dc = match non_empty_str (assoc_opt "docs_only_commits" sp) with Some s -> s | None -> "" in
            (nf, sf, df, dc)
        | _ -> errs := "chapters.grading.severity_policy must be an object" :: !errs; ([], [], "", "") in
      let gc_rules = parse_rules_list "chapters.grading.rules" ~allow_empty:false ~errs o in
      Some { gc_title; gc_gate_command; gc_gate_notes; gc_needs_fix_on;
             gc_ship_with_followups_on; gc_deterministic_first; gc_docs_only_commits; gc_rules }
  | _ ->
      errs := "chapters.grading must be an object" :: !errs;
      None

let parse_source p idx ~errs = function
  | `Assoc _ as s ->
      let lbl = match non_empty_str (assoc_opt "label" s) with
        | Some v -> v
        | None -> errs := (Printf.sprintf "%s.sources[%d].label must be a non-empty string" p idx) :: !errs; "" in
      let url = match non_empty_str (assoc_opt "url" s) with
        | Some v -> v
        | None -> errs := (Printf.sprintf "%s.sources[%d].url must be a non-empty string" p idx) :: !errs; "" in
      Some (lbl, url)
  | _ ->
      errs := (Printf.sprintf "%s.sources[%d] must be an object" p idx) :: !errs;
      None

let parse_claim idx ~errs j =
  let p = Printf.sprintf "chapters.claims.claims[%d]" idx in
  match j with
  | `Assoc _ ->
      let cl_id = match non_empty_str (assoc_opt "id" j) with
        | Some s -> s
        | None -> errs := (p ^ ".id must be a non-empty string") :: !errs; "" in
      let cl_topic = match non_empty_str (assoc_opt "topic" j) with
        | Some s -> s
        | None -> errs := (p ^ ".topic must be a non-empty string") :: !errs; "" in
      let cl_claim = match non_empty_str (assoc_opt "claim" j) with
        | Some s -> s
        | None -> errs := (p ^ ".claim must be a non-empty string") :: !errs; "" in
      let cl_bp3_diff = match assoc_opt "bp3_diff" j with
        | None | Some `Null -> None
        | Some (`String s) when String.trim s <> "" -> Some (String.trim s)
        | Some _ -> errs := (p ^ ".bp3_diff must be a non-empty string or null") :: !errs; None in
      let cl_sources = match assoc_opt "sources" j with
        | Some (`List xs) ->
            let ss = List.mapi (fun i x -> parse_source p i ~errs x) xs |> List.filter_map Fun.id in
            if ss = [] then errs := (p ^ ".sources must be a non-empty array") :: !errs;
            ss
        | _ -> errs := (p ^ ".sources must be a non-empty array") :: !errs; [] in
      let cl_checked = match non_empty_str (assoc_opt "checked" j) with
        | Some s when valid_date s -> s
        | Some s -> errs := (p ^ ".checked invalid date: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".checked must be YYYY-MM-DD") :: !errs; "" in
      Some { cl_id; cl_topic; cl_claim; cl_bp3_diff; cl_sources; cl_checked }
  | _ ->
      errs := (p ^ " must be an object") :: !errs;
      None

let parse_lesson idx ~errs j =
  let p = Printf.sprintf "chapters.claims.lessons[%d]" idx in
  match j with
  | `Assoc _ ->
      let ln_date = match non_empty_str (assoc_opt "date" j) with
        | Some s when valid_date s -> s
        | Some s -> errs := (p ^ ".date invalid: " ^ s) :: !errs; s
        | None -> errs := (p ^ ".date must be YYYY-MM-DD") :: !errs; "" in
      let ln_lesson = match non_empty_str (assoc_opt "lesson" j) with
        | Some s -> s
        | None -> errs := (p ^ ".lesson must be a non-empty string") :: !errs; "" in
      let ln_record = match non_empty_str (assoc_opt "record" j) with
        | Some s -> s
        | None -> errs := (p ^ ".record must be a non-empty string") :: !errs; "" in
      Some { ln_date; ln_lesson; ln_record }
  | _ ->
      errs := (p ^ " must be an object") :: !errs;
      None

let parse_claims_chapter ~errs = function
  | `Assoc _ as o ->
      let cc_refresh_days = match assoc_opt "refresh_days" o with
        | None | Some `Null -> 90
        | Some (`Int n) when n >= 1 -> n
        | Some _ -> errs := "chapters.claims.refresh_days must be a positive integer" :: !errs; 90 in
      let cc_dossier = match assoc_opt "dossier" o with
        | None | Some `Null -> ""
        | Some (`String s) -> String.trim s
        | Some _ -> errs := "chapters.claims.dossier must be a string" :: !errs; "" in
      let cc_claims = match assoc_opt "claims" o with
        | Some (`List xs) ->
            let cs = List.mapi (fun i x -> parse_claim i ~errs x) xs |> List.filter_map Fun.id in
            check_unique ~kind:"claim id" ~errs (List.map (fun c -> c.cl_id) cs);
            cs
        | _ -> errs := "chapters.claims.claims must be an array" :: !errs; [] in
      let cc_lessons = match assoc_opt "lessons" o with
        | None | Some `Null -> []
        | Some (`List xs) ->
            List.mapi (fun i x -> parse_lesson i ~errs x) xs |> List.filter_map Fun.id
        | Some _ -> errs := "chapters.claims.lessons must be an array" :: !errs; [] in
      Some { cc_refresh_days; cc_dossier; cc_claims; cc_lessons }
  | _ ->
      errs := "chapters.claims must be an object" :: !errs;
      None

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

let parse_craft_chapter ~errs j =
  match Json_decode.run decode_craft_chapter j with
  | Ok ch -> Some ch
  | Error es ->
      List.iter (fun e -> errs := e :: !errs) es;
      None

let parse_json ?expected_repo j =
  match j with
  | `Assoc fs ->
      let errs = ref [] in
      List.iter (fun (k, _) ->
        if k = "lifecycle" || k = "lifecycle_note" then
          errs := (k ^ " must live in backpack.json, not context.json") :: !errs
        else if k <> "version" && k <> "repo" && k <> "summary" && k <> "chapters" then
          errs := ("unknown top-level key: " ^ k) :: !errs) fs;
      let version = match assoc_opt "version" j with
        | Some (`Int 1) -> 1
        | Some (`Int v) -> errs := (Printf.sprintf "unsupported version %d (expected 1)" v) :: !errs; v
        | _ -> errs := "version must be integer 1" :: !errs; 0 in
      let repo = match non_empty_str (assoc_opt "repo" j) with
        | Some s ->
            (match expected_repo with
             | Some exp when exp <> "" && s <> exp ->
                 errs := (Printf.sprintf "context.repo (%s) does not match backpack.json repo (%s)" s exp) :: !errs
             | _ -> ());
            s
        | None -> errs := "repo must be a non-empty string" :: !errs; "" in
      let summary = match non_empty_str (assoc_opt "summary" j) with
        | Some s -> s
        | None -> errs := "summary must be a non-empty string" :: !errs; "" in
      let (terms, rules, grading, claims, craft) = match assoc_opt "chapters" j with
        | Some (`Assoc cfs as ch) ->
            List.iter (fun (k, _) ->
              if k <> "terms" && k <> "rules" && k <> "grading" && k <> "claims" && k <> "craft" then
                errs := ("unknown chapter key: chapters." ^ k) :: !errs) cfs;
            let t = match assoc_opt "terms" ch with
              | Some x -> parse_terms_chapter ~repo ~summary ~errs x
              | None ->
                  errs := "chapters.terms is required" :: !errs;
                  { tc_terms = []; tc_namespaces = []; tc_invariants = [] } in
            let r = match assoc_opt "rules" ch with
              | Some x -> parse_rules_chapter ~errs x
              | None ->
                  errs := "chapters.rules is required" :: !errs;
                  { rc_languages = []; rc_data_ext = []; rc_data_files = []; rc_surfaces_cli = [];
                    rc_surfaces_skills = ""; rc_surfaces_harnesses = []; rc_surfaces_forbidden = [];
                    rc_rules = []; rc_signoffs = [] } in
            let g = match assoc_opt "grading" ch with
              | None | Some `Null -> None
              | Some x -> parse_grading_chapter ~errs x in
            let c = match assoc_opt "claims" ch with
              | None | Some `Null -> None
              | Some x -> parse_claims_chapter ~errs x in
            let cr = match assoc_opt "craft" ch with
              | None | Some `Null -> None
              | Some x -> parse_craft_chapter ~errs x in
            (* Enforce disjoint rule_id namespaces across rules, grading, and craft *)
            (match cr with
             | Some crc ->
                 let other_ids =
                   List.map (fun (x : rule) -> x.r_id) r.rc_rules
                   @ (match g with Some gc -> List.map (fun (x : rule) -> x.r_id) gc.gc_rules | None -> []) in
                 List.iter (fun (x : craft_rule) ->
                   if List.mem x.cr_id other_ids then
                     errs := ("craft rule id collides with rules/grading rule id: " ^ x.cr_id) :: !errs)
                   crc.crc_rules
             | None -> ());
            (t, r, g, c, cr)
        | _ ->
            errs := "chapters must be an object" :: !errs;
            ({ tc_terms = []; tc_namespaces = []; tc_invariants = [] },
             { rc_languages = []; rc_data_ext = []; rc_data_files = []; rc_surfaces_cli = [];
               rc_surfaces_skills = ""; rc_surfaces_harnesses = []; rc_surfaces_forbidden = [];
               rc_rules = []; rc_signoffs = [] },
             None, None, None) in
      if !errs <> [] then Error (List.rev !errs)
      else Ok { version; repo; summary; terms; rules; grading; claims; craft }
  | _ -> Error [ "context.json root must be a JSON object" ]

let parse_string ?expected_repo raw =
  try parse_json ?expected_repo (Yojson.Safe.from_string raw)
  with Yojson.Json_error msg -> Error [ "malformed JSON: " ^ msg ]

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
  let ch_fields = ref [ ("terms", terms_j); ("rules", rules_j) ] in
  (match doc.grading with
   | None -> ()
   | Some g ->
       ch_fields := !ch_fields @ [ ("grading", `Assoc [
         ("title", `String g.gc_title);
         ("gate", `Assoc [ ("command", `String g.gc_gate_command); ("notes", `String g.gc_gate_notes) ]);
         ("severity_policy", `Assoc [
           ("needs_fix_on", str_list g.gc_needs_fix_on);
           ("ship_with_followups_on", str_list g.gc_ship_with_followups_on);
           ("deterministic_first", `String g.gc_deterministic_first);
           ("docs_only_commits", `String g.gc_docs_only_commits);
         ]);
         ("rules", `List (List.map rule_to_json g.gc_rules));
       ]) ]);
  (match doc.claims with
   | None -> ()
   | Some c ->
       ch_fields := !ch_fields @ [ ("claims", `Assoc [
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
       ]) ]);
  (match doc.craft with
   | None -> ()
   | Some crc ->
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
       ch_fields := !ch_fields @ [ ("craft", `Assoc [
         ("rules", `List (List.map craft_rule_to_json crc.crc_rules));
       ]) ]);
  `Assoc [
    ("version", `Int doc.version);
    ("repo", `String doc.repo);
    ("summary", `String doc.summary);
    ("chapters", `Assoc !ch_fields);
  ]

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

let render_grading_for_brief (g : grading_chapter) =
  let buf = Buffer.create 512 in
  Printf.bprintf buf "# %s\n\n" g.gc_title;
  Printf.bprintf buf "## Gate\n- Command: `%s`\n" g.gc_gate_command;
  if g.gc_gate_notes <> "" then Printf.bprintf buf "- %s\n" g.gc_gate_notes;
  Printf.bprintf buf "\n## Severity policy\n- needs_fix on: %s\n" (String.concat ", " g.gc_needs_fix_on);
  if g.gc_ship_with_followups_on <> [] then
    Printf.bprintf buf "- ship with FOLLOW-UPS on: %s\n" (String.concat ", " g.gc_ship_with_followups_on);
  if g.gc_deterministic_first <> "" then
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
  match assoc_opt "chapters" json with
  | Some (`Assoc _ as ch) ->
      Option.map Quest_spec.canonicalize_json (assoc_opt key ch)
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
             let bad = ref [] in
             let eq_opt a b = match a, b with
               | None, None -> true
               | Some x, Some y -> Yojson.Safe.equal x y
               | _ -> false in
             if not (eq_opt (chapter_field "rules" bj) (chapter_field "rules" aj)) then
               bad := (Layout.repo_context_file ^ "#chapters.rules") :: !bad;
             if not (eq_opt (chapter_field "grading" bj) (chapter_field "grading" aj)) then
               bad := (Layout.repo_context_file ^ "#chapters.grading") :: !bad;
             if not (eq_opt (chapter_field "craft" bj) (chapter_field "craft" aj)) then
               bad := (Layout.repo_context_file ^ "#chapters.craft") :: !bad;
             if !bad = [] then Ok () else Error (List.rev !bad)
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
