(* backpack — pure OCaml parser, validator, and serializer for committed
   per-repo backpack.json manifests (planning.passes + execution.{gate,graders}).
   Uses Yojson.Safe (already in context.json#chapters.rules; zero external libs). *)

type lifecycle = Alpha | Beta | Prod

let valid_lifecycles = [ "alpha"; "beta"; "prod" ]

let lifecycle_of_string = function
  | "alpha" -> Some Alpha
  | "beta" -> Some Beta
  | "prod" -> Some Prod
  | _ -> None

let lifecycle_to_string = function
  | Alpha -> "alpha"
  | Beta -> "beta"
  | Prod -> "prod"

let lifecycle_posture = function
  | Alpha -> "cheapest code: free renames and hard rewrites, no backwards compat required, blast_radius skipped"
  | Beta -> "dogfooding: rewrites allowed, no strict backwards compat (trailing version may matter), blast_radius required"
  | Prod -> "live users/capital: strict backwards compat, migrations, and rollback required; blast_radius emphasized"

type domain = Llm_tool | Web_automation

let valid_domains = [ "llm-tool"; "web-automation" ]

let domain_of_string = function
  | "llm-tool" -> Some Llm_tool
  | "web-automation" -> Some Web_automation
  | _ -> None

let domain_to_string = function
  | Llm_tool -> "llm-tool"
  | Web_automation -> "web-automation"

let domain_order = function
  | Llm_tool -> 0
  | Web_automation -> 1

let canonicalize_domains ds =
  List.sort_uniq (fun a b -> compare (domain_order a) (domain_order b)) ds

let domain_posture = function
  | Llm_tool ->
      "Dewey 4-class HTTP JSON stdout envelope (2xx->0, 4xx->2, 408/424/429/502/503/504->3, 5xx->1; stderr logs only), required `<bin> health` & `<bin> schema` introspection, private storage with public handles"
  | Web_automation ->
      "API-first (official APIs/Bot/OAuth for third-party services; never ToS-violating user-account self-bots), least-privilege human-owned profiles (fail-closed 403), out-of-band vault auth (av proxy / FD mode; zero raw secrets in CLI/env/stdout/LLM context), dry-run plan before --apply with atomic 0600/vault sinks & redacted receipts, and 428/human-actor hard stops for setup/2FA/CAPTCHA"

type tool_meta = {
  tm_bin : string option;
  tm_skill : string option;
}

type grade_role = Correctness | Craft | Red_chair

let valid_grade_roles = [ "correctness"; "craft"; "red-chair" ]

let grade_role_of_string = function
  | "correctness" -> Some Correctness
  | "craft" -> Some Craft
  | "red-chair" -> Some Red_chair
  | _ -> None

let grade_role_to_string = function
  | Correctness -> "correctness"
  | Craft -> "craft"
  | Red_chair -> "red-chair"

type model_tier = Flash_lite | Flash | Pro

let valid_model_tiers = [ "flash_lite"; "flash"; "pro" ]

let model_tier_of_string = function
  | "flash_lite" -> Some Flash_lite
  | "flash" -> Some Flash
  | "pro" -> Some Pro
  | _ -> None

let model_tier_to_string = function
  | Flash_lite -> "flash_lite"
  | Flash -> "flash"
  | Pro -> "pro"

type role_map = (grade_role * model_tier) list

type execution_graders = {
  eg_micro : role_map;
  eg_standard : role_map;
  eg_high_blast_radius : role_map;
  eg_mechanical_delta : role_map;
}

let default_execution_graders = {
  eg_micro = [ (Correctness, Flash) ];
  eg_standard = [ (Correctness, Flash); (Craft, Flash) ];
  eg_high_blast_radius = [ (Correctness, Flash); (Craft, Pro); (Red_chair, Pro) ];
  eg_mechanical_delta = [ (Correctness, Flash) ];
}

let graders_for_lane ~graders = function
  | "micro" -> graders.eg_micro
  | "high-blast-radius" -> graders.eg_high_blast_radius
  | "mechanical_delta" -> graders.eg_mechanical_delta
  | _ -> graders.eg_standard

(* Single owner of built-in planning pass IDs (shared with Pass). *)
let builtin_pass_ids =
  [ "codebase-spirit"; "external-sota"; "simplifier"; "red-chair" ]

type pass_spec = {
  ps_id : string;
  ps_model : model_tier option;
  ps_prompt_file : string option;
}

type planning_passes = {
  pp_entry : pass_spec list;
  pp_exit : pass_spec list;
}

let default_planning_passes = {
  pp_entry = [
    { ps_id = "codebase-spirit"; ps_model = Some Flash; ps_prompt_file = None };
    { ps_id = "external-sota"; ps_model = Some Flash; ps_prompt_file = None };
    { ps_id = "simplifier"; ps_model = Some Flash; ps_prompt_file = None };
  ];
  pp_exit = [
    { ps_id = "red-chair"; ps_model = Some Flash; ps_prompt_file = None };
    { ps_id = "simplifier"; ps_model = Some Flash; ps_prompt_file = None };
  ];
}

type t = {
  version : int;
  repo : string;
  lifecycle : lifecycle;
  lifecycle_note : string option;
  domains : domain list;
  tool : tool_meta option;
  uses_tools : string list;
  planning_passes : planning_passes;
  execution_gate : string option;
  execution_graders : execution_graders;
  warden_grade_wall_s : int option;
  release_target : string option;
}

let has_domain d cfg = List.mem d cfg.domains

let has_whitespace s =
  let n = String.length s in
  let rec go i =
    if i >= n then false
    else match s.[i] with
      | ' ' | '\t' | '\n' | '\r' -> true
      | _ -> go (i + 1) in
  go 0

let is_valid_pass_id s =
  let n = String.length s in
  if n = 0 then false
  else
    let is_alnum c = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') in
    let is_body c = is_alnum c || c = '-' || c = '_' in
    is_alnum s.[0] && String.for_all is_body s

let is_safe_rel_path s =
  let t = String.trim s in
  t <> ""
  && t.[0] <> '/'
  && not (String.contains t '\\')
  && not (String.contains t '\x00')
  && not (List.exists (fun seg -> seg = "..") (String.split_on_char '/' t))

let is_safe_bin_name s =
  s <> ""
  && not (has_whitespace s)
  && s.[0] <> '/'
  && not (String.contains s '\\')
  && not (String.contains s '\x00')
  && not (List.exists (fun seg -> seg = "" || seg = "." || seg = "..") (String.split_on_char '/' s))

let decode_tool_meta : tool_meta Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"tool" ~allowed:[ "bin"; "skill" ]
    (let+ tm_bin =
       opt_field "bin" (function
         | `String s ->
             if is_safe_bin_name s then Ok s
             else
               Error
                 [ Printf.sprintf
                     "tool.bin must be a safe command name (no whitespace, leading '/', or '..'), got %S"
                     s ]
         | _ -> Error [ "tool.bin must be a string" ])
     and+ tm_skill =
       opt_field "skill" (function
         | `String s ->
             let t = String.trim s in
             if is_safe_rel_path t then Ok t
             else
               Error
                 [ Printf.sprintf
                     "tool.skill must be a safe repo-relative path (no leading '/', no '..'), got %S"
                     s ]
         | _ -> Error [ "tool.skill must be a string" ]) in
     { tm_bin; tm_skill })

let decode_uses_tools : string list Json_decode.t =
  let open Json_decode in
  let* xs =
    list_items ~field:"uses_tools" (fun idx -> function
      | `String s ->
          let t = String.trim s in
          if Store.valid_slug t then Ok t
          else Error [ Printf.sprintf "uses_tools[%d] is not a valid slug: %S" idx s ]
      | _ -> Error [ Printf.sprintf "uses_tools[%d] must be a string" idx ]) in
  fun _ -> check_unique ~kind:"uses_tools slug" Fun.id xs

let decode_model_tier ~scope ~field = function
  | `String tv ->
      (match model_tier_of_string tv with
       | Some m -> Ok m
       | None ->
           Error
             [ Printf.sprintf "invalid model tier %S at %s.%s (expected %s)"
                 tv scope field (String.concat "|" valid_model_tiers) ])
  | _ ->
      Error
        [ Printf.sprintf "%s.%s must be a string (%s)"
            scope field (String.concat "|" valid_model_tiers) ]

let decode_pass_spec ~scope : pass_spec Json_decode.t =
  let open Json_decode in
  let decode_id =
    field ~scope "id" (function
      | `String s ->
          if is_valid_pass_id s then Ok s
          else Error [ Printf.sprintf "%s.id must be a lowercase slug ([a-z0-9][a-z0-9_-]*), got %S" scope s ]
      | _ -> Error [ scope ^ ".id must be a string" ]) in
  let decode_model = opt_field "model" (decode_model_tier ~scope ~field:"model") in
  let decode_prompt_file =
    opt_field "prompt_file" (function
      | `String s ->
          let t = String.trim s in
          if is_safe_rel_path t then Ok t
          else
            Error
              [ Printf.sprintf "%s.prompt_file must be a safe repo-relative path (no leading '/', no '..'), got %S"
                  scope s ]
      | _ -> Error [ scope ^ ".prompt_file must be a string" ]) in
  let base =
    strict_object ~scope ~allowed:[ "id"; "model"; "prompt_file" ]
      (let+ ps_id = decode_id
       and+ ps_model = decode_model
       and+ ps_prompt_file = decode_prompt_file in
       { ps_id; ps_model; ps_prompt_file }) in
  with_check
    (fun ps -> List.mem ps.ps_id builtin_pass_ids || ps.ps_prompt_file <> None)
    (fun ps ->
       Printf.sprintf "%s: custom pass %S requires prompt_file (built-ins: %s)"
         scope ps.ps_id (String.concat ", " builtin_pass_ids))
    base

let decode_pass_list ~stage : pass_spec list Json_decode.t =
  let open Json_decode in
  let field = "planning.passes." ^ stage in
  let* xs =
    non_empty_list ~field
      (fun idx -> decode_pass_spec ~scope:(Printf.sprintf "%s[%d]" field idx)) in
  fun _ -> check_unique ~kind:("pass id in " ^ field) (fun p -> p.ps_id) xs

let decode_planning_passes : planning_passes Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"planning.passes" ~allowed:[ "entry"; "exit" ]
    (let+ pp_entry =
       opt_field_default "entry" default_planning_passes.pp_entry (decode_pass_list ~stage:"entry")
     and+ pp_exit =
       opt_field_default "exit" default_planning_passes.pp_exit (decode_pass_list ~stage:"exit") in
     { pp_entry; pp_exit })

let decode_planning : planning_passes Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"planning" ~allowed:[ "passes" ]
    (opt_field_default "passes" default_planning_passes decode_planning_passes)

let decode_role_entry ~scope (rk, v) =
  let role_res =
    match grade_role_of_string rk with
    | Some r -> Ok r
    | None ->
        Error
          [ Printf.sprintf "unknown key %s.%s (expected %s)"
              scope rk (String.concat "|" valid_grade_roles) ] in
  let tier_res = decode_model_tier ~scope ~field:rk v in
  let open Syntax.Result_syntax in
  let+ r = role_res and+ t = tier_res in
  (r, t)

let decode_role_map ~lane : role_map Json_decode.t =
  let open Json_decode in
  let scope = "execution.graders." ^ lane in
  let decode_entries = function
    | `Assoc [] -> Error [ scope ^ " must be a non-empty object" ]
    | `Assoc fs ->
        List.fold_right
          (fun entry acc ->
            let open Syntax.Result_syntax in
            let+ x = decode_role_entry ~scope entry and+ xs = acc in
            x :: xs)
          fs (Ok [])
    | _ -> Error [ scope ^ " must be an object" ] in
  object_ ~scope
    (let+ () = check_no_dup_keys ~scope
     and+ entries = decode_entries in
     entries)

let decode_execution_graders : execution_graders Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"execution.graders"
    ~allowed:[ "micro"; "standard"; "high-blast-radius"; "mechanical_delta" ]
    (let+ eg_micro =
       opt_field_default "micro" default_execution_graders.eg_micro (decode_role_map ~lane:"micro")
     and+ eg_standard =
       opt_field_default "standard" default_execution_graders.eg_standard (decode_role_map ~lane:"standard")
     and+ eg_high_blast_radius =
       opt_field_default "high-blast-radius" default_execution_graders.eg_high_blast_radius
         (decode_role_map ~lane:"high-blast-radius")
     and+ eg_mechanical_delta =
       opt_field_default "mechanical_delta" default_execution_graders.eg_mechanical_delta
         (decode_role_map ~lane:"mechanical_delta") in
     { eg_micro; eg_standard; eg_high_blast_radius; eg_mechanical_delta })

let decode_execution : (string option * execution_graders) Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"execution" ~allowed:[ "gate"; "graders" ]
    (let+ gate =
       opt_field "gate" (function
         | `String s ->
             if String.trim s = "" then Error [ "execution.gate must be non-empty" ] else Ok s
         | _ -> Error [ "execution.gate must be a string" ])
     and+ graders = opt_field_default "graders" default_execution_graders decode_execution_graders in
     (gate, graders))

let decode_warden : int option Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"warden" ~allowed:[ "grade_wall_s" ]
    (opt_field "grade_wall_s" (function
       | `Int n when n > 0 -> Ok n
       | `Int _ -> Error [ "warden.grade_wall_s must be > 0" ]
       | _ -> Error [ "warden.grade_wall_s must be an integer" ]))

let decode_release : string option Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"release" ~allowed:[ "target" ]
    (opt_field "target" (function
       | `String s ->
           if String.trim s = "" || has_whitespace s then
             Error [ "release.target must be a non-empty branch name" ]
           else Ok s
       | _ -> Error [ "release.target must be a string" ]))

let check_root_keys ~allowed = function
  | `Assoc fs ->
      let errs =
        List.filter_map (fun (k, _) ->
          if List.mem k allowed then None
          else if k = "grade" then
            Some "unknown key 'grade'; renamed to 'execution' ({gate, graders})"
          else Some ("unknown key " ^ k)) fs in
      if errs = [] then Ok () else Error errs
  | _ -> Error [ "backpack.json root must be a JSON object" ]

let decode_manifest : t Json_decode.t =
  let open Json_decode in
  let decode_version j =
    match assoc_opt "version" j with
    | None -> Error [ "missing required key: version" ]
    | Some (`Int 1) -> Ok 1
    | Some (`Int v) -> Error [ Printf.sprintf "unsupported version %d (expected 1)" v ]
    | Some _ -> Error [ "version must be integer 1" ] in
  let decode_repo j =
    match assoc_opt "repo" j with
    | None -> Error [ "missing required key: repo" ]
    | Some (`String s) ->
        if String.trim s = "" || has_whitespace s then
          Error [ "repo must be a non-empty slug without spaces" ]
        else Ok s
    | Some _ -> Error [ "repo must be a string" ] in
  let decode_lifecycle j =
    match assoc_opt "lifecycle" j with
    | None -> Error [ "missing required key: lifecycle" ]
    | Some (`String s) ->
        (match lifecycle_of_string s with
         | Some lc -> Ok lc
         | None -> Error [ Printf.sprintf "invalid lifecycle %S (expected alpha|beta|prod)" s ])
    | Some _ -> Error [ "lifecycle must be a string (alpha|beta|prod)" ] in
  let decode_lifecycle_note =
    opt_field "lifecycle_note" (function
      | `String s ->
          if String.trim s = "" then Error [ "lifecycle_note must be non-empty" ] else Ok s
      | _ -> Error [ "lifecycle_note must be a string" ]) in
  let decode_domain_value ~scope = function
    | `String s ->
        (match domain_of_string s with
         | Some d -> Ok d
         | None ->
             Error
               [ Printf.sprintf "invalid %s %S (expected %s)"
                   scope s (String.concat "|" valid_domains) ])
    | _ ->
        Error
          [ Printf.sprintf "%s must be a string (%s)"
              scope (String.concat "|" valid_domains) ] in
  let decode_domains j =
    match assoc_opt "domain" j, assoc_opt "domains" j with
    | None, None -> Ok []
    | Some _, Some _ ->
        Error [ "cannot specify both 'domain' and 'domains' in backpack.json" ]
    | Some v, None ->
        (match decode_domain_value ~scope:"domain" v with
         | Ok d -> Ok [ d ]
         | Error _ as e -> e)
    | None, Some (`List _ as l) ->
        (match non_empty_list ~field:"domains" (fun idx -> decode_domain_value ~scope:(Printf.sprintf "domains[%d]" idx)) l with
         | Ok ds ->
             (match check_unique ~kind:"domain" domain_to_string ds with
              | Ok uniq -> Ok (canonicalize_domains uniq)
              | Error _ as e -> e)
         | Error _ as e -> e)
    | None, Some _ ->
        Error
          [ Printf.sprintf "domains must be a non-empty array (%s)"
              (String.concat "|" valid_domains) ] in
  let base =
    let+ () = check_no_dup_keys ~scope:""
    and+ () =
      check_root_keys
        ~allowed:[ "version"; "repo"; "lifecycle"; "lifecycle_note";
                   "domain"; "domains"; "tool"; "uses_tools";
                   "planning"; "execution"; "warden"; "release" ]
    and+ version = decode_version
    and+ repo = decode_repo
    and+ lifecycle = decode_lifecycle
    and+ lifecycle_note = decode_lifecycle_note
    and+ domains = decode_domains
    and+ tool = opt_field "tool" decode_tool_meta
    and+ uses_tools = opt_field_default "uses_tools" [] decode_uses_tools
    and+ planning_passes = opt_field_default "planning" default_planning_passes decode_planning
    and+ (execution_gate, execution_graders) =
      opt_field_default "execution" (None, default_execution_graders) decode_execution
    and+ warden_grade_wall_s = opt_field_default "warden" None decode_warden
    and+ release_target = opt_field_default "release" None decode_release in
    { version; repo; lifecycle; lifecycle_note; domains; tool; uses_tools;
      planning_passes; execution_gate; execution_graders;
      warden_grade_wall_s; release_target } in
  let checked =
    with_check
      (fun cfg -> cfg.tool = None || List.mem Llm_tool cfg.domains)
      (fun _ -> "tool block requires domain \"llm-tool\"")
      base in
  function
  | `Assoc _ as root -> checked root
  | _ -> Error [ "backpack.json root must be a JSON object" ]

let parse_json j =
  Json_decode.run decode_manifest j |> Result.map_error (String.concat "; ")

let parse text =
  Json_decode.run_string decode_manifest text |> Result.map_error (String.concat "; ")

let json_str s = Yojson.Safe.to_string (`String s)

let pass_spec_to_json (p : pass_spec) =
  `Assoc (
    [ ("id", `String p.ps_id) ]
    @ (match p.ps_model with Some m -> [ ("model", `String (model_tier_to_string m)) ] | None -> [])
    @ (match p.ps_prompt_file with Some f -> [ ("prompt_file", `String f) ] | None -> [])
  )

let planning_passes_to_json (pp : planning_passes) =
  `Assoc [
    ("entry", `List (List.map pass_spec_to_json pp.pp_entry));
    ("exit", `List (List.map pass_spec_to_json pp.pp_exit));
  ]

let planning_passes_equal a b =
  a.pp_entry = b.pp_entry && a.pp_exit = b.pp_exit

let role_map_to_json (rm : role_map) =
  `Assoc (List.map (fun (r, t) -> (grade_role_to_string r, `String (model_tier_to_string t))) rm)

let execution_graders_to_json (eg : execution_graders) =
  `Assoc [
    ("micro", role_map_to_json eg.eg_micro);
    ("standard", role_map_to_json eg.eg_standard);
    ("high-blast-radius", role_map_to_json eg.eg_high_blast_radius);
    ("mechanical_delta", role_map_to_json eg.eg_mechanical_delta);
  ]

let role_order = function
  | Correctness -> 0
  | Craft -> 1
  | Red_chair -> 2

let normalize_role_map (rm : role_map) =
  List.sort (fun (a, _) (b, _) -> compare (role_order a) (role_order b)) rm

let execution_graders_equal a b =
  normalize_role_map a.eg_micro = normalize_role_map b.eg_micro
  && normalize_role_map a.eg_standard = normalize_role_map b.eg_standard
  && normalize_role_map a.eg_high_blast_radius = normalize_role_map b.eg_high_blast_radius
  && normalize_role_map a.eg_mechanical_delta = normalize_role_map b.eg_mechanical_delta

let render t =
  let custom_planning = not (planning_passes_equal t.planning_passes default_planning_passes) in
  let planning_line =
    if custom_planning then
      Some (Printf.sprintf "  \"planning\": { \"passes\": %s }"
              (Yojson.Safe.to_string (planning_passes_to_json t.planning_passes)))
    else None in
  let custom_graders = not (execution_graders_equal t.execution_graders default_execution_graders) in
  let execution_line =
    match t.execution_gate, custom_graders with
    | Some g, false ->
        Some (Printf.sprintf "  \"execution\": { \"gate\": %s }" (json_str g))
    | Some g, true ->
        Some (Printf.sprintf "  \"execution\": { \"gate\": %s, \"graders\": %s }"
                (json_str g) (Yojson.Safe.to_string (execution_graders_to_json t.execution_graders)))
    | None, true ->
        Some (Printf.sprintf "  \"execution\": { \"graders\": %s }"
                (Yojson.Safe.to_string (execution_graders_to_json t.execution_graders)))
    | None, false -> None in
  let tool_line =
    Option.map (fun (tm : tool_meta) ->
      let fs =
        (match tm.tm_bin with Some b -> [ ("bin", `String b) ] | None -> [])
        @ (match tm.tm_skill with Some s -> [ ("skill", `String s) ] | None -> []) in
      Printf.sprintf "  \"tool\": %s" (Yojson.Safe.to_string (`Assoc fs)))
      t.tool in
  let uses_tools_line =
    if t.uses_tools = [] then None
    else
      Some
        (Printf.sprintf "  \"uses_tools\": %s"
           (Yojson.Safe.to_string (`List (List.map (fun s -> `String s) t.uses_tools)))) in
  let domains_line =
    match canonicalize_domains t.domains with
    | [] -> None
    | [ d ] -> Some (Printf.sprintf "  \"domain\": %s" (json_str (domain_to_string d)))
    | ds ->
        Some
          (Printf.sprintf "  \"domains\": %s"
             (Yojson.Safe.to_string (`List (List.map (fun d -> `String (domain_to_string d)) ds)))) in
  let lines =
    [
      Some (Printf.sprintf "  \"version\": %d" t.version);
      Some (Printf.sprintf "  \"repo\": %s" (json_str t.repo));
      Some (Printf.sprintf "  \"lifecycle\": %s" (json_str (lifecycle_to_string t.lifecycle)));
      Option.map (fun note -> Printf.sprintf "  \"lifecycle_note\": %s" (json_str note)) t.lifecycle_note;
      domains_line;
      tool_line;
      uses_tools_line;
      planning_line;
      execution_line;
      Option.map (fun n -> Printf.sprintf "  \"warden\": { \"grade_wall_s\": %d }" n) t.warden_grade_wall_s;
      Option.map (fun tgt -> Printf.sprintf "  \"release\": { \"target\": %s }" (json_str tgt)) t.release_target;
    ]
    |> List.filter_map Fun.id in
  "{\n" ^ String.concat ",\n" lines ^ "\n}\n"

let default_config ~repo ~target ~lifecycle ?lifecycle_note ?(domains = []) ?tool ?(uses_tools = []) () =
  {
    version = 1;
    repo;
    lifecycle;
    lifecycle_note;
    domains = canonicalize_domains domains;
    tool;
    uses_tools;
    planning_passes = default_planning_passes;
    execution_gate = Some "make check-full";
    execution_graders = default_execution_graders;
    warden_grade_wall_s = None;
    release_target = Some target;
  }

let render_default ~repo ~target ~lifecycle ?lifecycle_note ?(domains = []) ?tool ?(uses_tools = []) () =
  render (default_config ~repo ~target ~lifecycle ?lifecycle_note ~domains ?tool ~uses_tools ())

let opt_str = function Some s -> `String s | None -> `Null
let opt_int = function Some n -> `Int n | None -> `Null

let tool_meta_to_json (tm : tool_meta) =
  `Assoc [
    ("bin", opt_str tm.tm_bin);
    ("skill", opt_str tm.tm_skill);
  ]

let to_json t =
  `Assoc [
    ("version", `Int t.version);
    ("repo", `String t.repo);
    ("lifecycle", `String (lifecycle_to_string t.lifecycle));
    ("lifecycle_note", opt_str t.lifecycle_note);
    ("domains", `List (List.map (fun d -> `String (domain_to_string d)) t.domains));
    ("tool", match t.tool with None -> `Null | Some tm -> tool_meta_to_json tm);
    ("uses_tools", `List (List.map (fun s -> `String s) t.uses_tools));
    ("planning", `Assoc [ ("passes", planning_passes_to_json t.planning_passes) ]);
    ("execution", `Assoc [ ("gate", opt_str t.execution_gate); ("graders", execution_graders_to_json t.execution_graders) ]);
    ("warden", `Assoc [ ("grade_wall_s", opt_int t.warden_grade_wall_s) ]);
    ("release", `Assoc [ ("target", opt_str t.release_target) ]);
  ]

let warning_no_repo_config () =
  `Assoc [
    ("code", `String Names.w_no_repo_config);
    ("message", `String (Layout.manifest_file ^ " not found; run bp3 init-repo --lifecycle <alpha|beta|prod> to create " ^ Layout.manifest_file));
  ]

let load_opt repo_root =
  let path = Filename.concat repo_root Layout.manifest_file in
  if not (Sys.file_exists path) then Ok None
  else
    try
      let ic = open_in_bin path in
      let text = Fun.protect ~finally:(fun () -> close_in ic)
        (fun () -> really_input_string ic (in_channel_length ic)) in
      match parse text with
      | Ok cfg -> Ok (Some cfg)
      | Error e -> Error e
    with Sys_error msg -> Error msg
