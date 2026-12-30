(* backpack — pure OCaml parser, validator, and serializer for committed
   per-repo backpack.json manifests (planning.passes + execution.{gate,fast_gate,graders}).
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
  | Alpha ->
      "MOVE FAST: prefer the simplest breaking change (free renames and hard rewrites; no backwards-compat shims, migration helpers, or rollback tooling for hypothetical users; blast_radius skipped); ship before dogfooding via the installed command and call out breaks in release notes; keep explicit owner approval for destructive data/config changes"
  | Beta -> "dogfooding: rewrites allowed, no strict backwards compat (trailing version may matter), blast_radius required"
  | Prod -> "live users/capital: strict backwards compat, migrations, and rollback required; blast_radius emphasized"

type domain = Llm_tool | Web_automation | Rich_web_ui

let valid_domains = [ "llm-tool"; "web-automation"; "rich-web-ui" ]

let domain_of_string = function
  | "llm-tool" -> Some Llm_tool
  | "web-automation" -> Some Web_automation
  | "rich-web-ui" -> Some Rich_web_ui
  | _ -> None

let domain_to_string = function
  | Llm_tool -> "llm-tool"
  | Web_automation -> "web-automation"
  | Rich_web_ui -> "rich-web-ui"

let domain_order = function
  | Llm_tool -> 0
  | Web_automation -> 1
  | Rich_web_ui -> 2

let canonicalize_domains ds =
  List.sort_uniq (fun a b -> compare (domain_order a) (domain_order b)) ds

let domain_posture = function
  | Llm_tool ->
      "Dewey 4-class HTTP JSON stdout envelope (2xx->0, 4xx->2, 408/424/429/502/503/504->3, 5xx->1; stderr logs only), required `<bin> health` & `<bin> schema` introspection, private storage with public handles"
  | Web_automation ->
      "API-first (official APIs/Bot/OAuth for third-party services; never ToS-violating user-account self-bots), least-privilege human-owned profiles (fail-closed 403), out-of-band vault auth (av proxy / FD mode; zero raw secrets in CLI/env/stdout/LLM context), dry-run plan before --apply with atomic 0600/vault sinks & redacted receipts, and 428/human-actor hard stops for setup/2FA/CAPTCHA"
  | Rich_web_ui ->
      "Pure OCaml HTTP/JSON (+ SSE/polling) serving embedded static assets (gen_assets.ml; zero Node/npm or CDN at runtime), Svelte 5 (Runes $state/$derived/$effect, zero VDOM) + TypeScript + svelte-check built strictly offline via lockfile-pinned Vite isolated outside libs/ (zero dune file so pure OCaml dune build/test stays offline), zero-dep terminal primitives (dockview-core v8.11+, lightweight-charts v5.4+) with explicit unmount teardown, server-authoritative state (monotonic rev / optimistic concurrency), CSRF Origin/Sec-Fetch-Site/JSON + CSP script-src 'self' + zero innerHTML/eval, mobile-first responsive breakpoints (<768px stacked/tabbed 100dvh -> 768..1279px compact 2-col/drawer -> >=1280px multi-pane Dockview, zero horizontal overflow at 390px without root overflow-x: hidden clipping, input/IME-safe Vim shortcuts), and Slice 1 ASCII UI wireframes (mobile + desktop) in chapters.design.diagrams[]"

type tool_meta = {
  tm_bin : string option;
  tm_aliases : string list;
  tm_build : string list option;
  tm_skill : string option;
  tm_skills_dir : string option;
  tm_pi_extension : string option;
}

type target_kind = Local_service | Remote_service

let valid_target_kinds = [ "local_service"; "remote_service" ]

let target_kind_of_string = function
  | "local_service" -> Some Local_service
  | "remote_service" -> Some Remote_service
  | _ -> None

let target_kind_to_string = function
  | Local_service -> "local_service"
  | Remote_service -> "remote_service"

type trigger_policy = On_release | Manual

let valid_trigger_policies = [ "on_release"; "manual" ]

let trigger_policy_of_string = function
  | "on_release" -> Some On_release
  | "manual" -> Some Manual
  | _ -> None

let trigger_policy_to_string = function
  | On_release -> "on_release"
  | Manual -> "manual"

type deploy_target = {
  dt_name : string;
  dt_kind : target_kind;
  dt_trigger : trigger_policy;
  dt_promote_from : string option;
  dt_deploy_cmd : string list;
  dt_verify_cmd : string list option;
  dt_rollback_cmd : string list option;
  dt_env : (string * string) list;
  dt_ref_env : string option;
  dt_requires_human_in_beta_prod : bool;
}

type deployment_spec = {
  dm_targets : deploy_target list;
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
  provides : string list;
  requires : string list;
  deployment : deployment_spec option;
  planning_passes : planning_passes;
  execution_gate : string option;
  execution_fast_gate : string option;
  execution_graders : execution_graders;
  warden_grade_wall_s : int option;
  release_target : string option;
  release_auto_land : bool option;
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

let is_safe_bare_name s =
  s <> ""
  && not (has_whitespace s)
  && not (String.contains s '/')
  && not (String.contains s '\\')
  && not (String.contains s '\x00')
  && s <> "."
  && s <> ".."

let is_valid_capability s =
  let is_lower c = c >= 'a' && c <= 'z' in
  let is_alnum c = is_lower c || (c >= '0' && c <= '9') in
  let is_body c = is_alnum c || c = '-' in
  let valid_seg ~first seg =
    let n = String.length seg in
    n > 0
    && (if first then is_lower seg.[0] else is_alnum seg.[0])
    && String.for_all is_body seg in
  match String.split_on_char ':' s with
  | s0 :: rest ->
      let rlen = List.length rest in
      rlen >= 1 && rlen <= 3
      && valid_seg ~first:true s0
      && List.for_all (valid_seg ~first:false) rest
  | [] -> false

let forbidden_env_keys =
  [ "PATH"; "LD_PRELOAD"; "DYLD_INSERT_LIBRARIES"; "DYLD_LIBRARY_PATH" ]

let is_safe_env_key s =
  let n = String.length s in
  if n = 0 || List.mem s forbidden_env_keys then false
  else
    let is_alpha c = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c = '_' in
    let is_alnum c = is_alpha c || (c >= '0' && c <= '9') in
    is_alpha s.[0] && String.for_all is_alnum s

let decode_argv ~field:fname : string list Json_decode.t =
  let open Json_decode in
  non_empty_list ~field:fname (fun idx -> function
    | `String s ->
        if String.contains s '\x00' then
          Error [ Printf.sprintf "%s[%d] must not contain NUL bytes" fname idx ]
        else if idx = 0 && (String.trim s = "" || has_whitespace s) then
          Error [ Printf.sprintf "%s[0] must be a non-empty executable without whitespace, got %S" fname s ]
        else Ok s
    | _ -> Error [ Printf.sprintf "%s[%d] must be a string" fname idx ])

let decode_capability_list ~field:fname : string list Json_decode.t =
  let open Json_decode in
  let* xs =
    list_items ~field:fname (fun idx -> function
      | `String s ->
          if is_valid_capability s then Ok s
          else
            Error
              [ Printf.sprintf
                  "%s[%d] must match capability grammar ^[a-z][a-z0-9-]*(:[a-z0-9][a-z0-9-]*){1,3}$, got %S"
                  fname idx s ]
      | _ -> Error [ Printf.sprintf "%s[%d] must be a string" fname idx ]) in
  fun _ -> check_unique ~kind:(fname ^ " capability") Fun.id xs

let decode_env_map ~scope : (string * string) list Json_decode.t =
  let open Json_decode in
  let decode_entries = function
    | `Assoc fs ->
        List.fold_right
          (fun (k, v) acc ->
            let key_res =
              if is_safe_env_key k then Ok k
              else Error [ Printf.sprintf "%s.%s is not a safe env key" scope k ] in
            let val_res =
              match v with
              | `String s when not (String.contains s '\x00') -> Ok s
              | `String _ -> Error [ Printf.sprintf "%s.%s must not contain NUL bytes" scope k ]
              | _ -> Error [ Printf.sprintf "%s.%s must be a string" scope k ] in
            let open Syntax.Result_syntax in
            let+ k' = key_res and+ v' = val_res and+ rest = acc in
            (k', v') :: rest)
          fs (Ok [])
    | _ -> Error [ scope ^ " must be an object" ] in
  object_ ~scope
    (let+ () = check_no_dup_keys ~scope
     and+ entries = decode_entries in
     entries)

let decode_tool_meta : tool_meta Json_decode.t =
  let open Json_decode in
  let decode_aliases =
    let* xs =
      list_items ~field:"tool.aliases" (fun idx -> function
        | `String s ->
            if is_safe_bare_name s then Ok s
            else
              Error
                [ Printf.sprintf
                    "tool.aliases[%d] must be a safe bare command name (no '/', whitespace, or '..'), got %S"
                    idx s ]
        | _ -> Error [ Printf.sprintf "tool.aliases[%d] must be a string" idx ]) in
    fun _ -> check_unique ~kind:"tool.aliases entry" Fun.id xs in
  let base =
    strict_object ~scope:"tool"
      ~allowed:[ "bin"; "aliases"; "build"; "skill"; "skills_dir"; "pi_extension" ]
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
       and+ tm_aliases = opt_field_default "aliases" [] decode_aliases
       and+ tm_build = opt_field "build" (decode_argv ~field:"tool.build")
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
           | _ -> Error [ "tool.skill must be a string" ])
       and+ tm_skills_dir =
         opt_field "skills_dir" (function
           | `String s ->
               let t = String.trim s in
               if is_safe_rel_path t then Ok t
               else
                 Error
                   [ Printf.sprintf
                       "tool.skills_dir must be a safe repo-relative path (no leading '/', no '..'), got %S"
                       s ]
           | _ -> Error [ "tool.skills_dir must be a string" ])
       and+ tm_pi_extension =
         opt_field "pi_extension" (function
           | `String s ->
               let t = String.trim s in
               if is_safe_rel_path t then Ok t
               else
                 Error
                   [ Printf.sprintf
                       "tool.pi_extension must be a safe repo-relative path (no leading '/', no '..'), got %S"
                       s ]
           | _ -> Error [ "tool.pi_extension must be a string" ]) in
       { tm_bin; tm_aliases; tm_build; tm_skill; tm_skills_dir; tm_pi_extension }) in
  with_check
    (fun tm -> not (tm.tm_skill <> None && tm.tm_skills_dir <> None))
    (fun _ -> "tool.skill and tool.skills_dir are mutually exclusive")
    base

let decode_deploy_target ~scope : deploy_target Json_decode.t =
  let open Json_decode in
  strict_object ~scope
    ~allowed:[
      "name"; "kind"; "trigger"; "promote_from";
      "deploy_cmd"; "verify_cmd"; "rollback_cmd";
      "env"; "ref_env"; "requires_human_in_beta_prod";
    ]
    (let+ dt_name =
       field ~scope "name" (function
         | `String s ->
             let t = String.trim s in
             if t = "local_tool" then
               Error [ scope ^ ".name cannot be reserved target name \"local_tool\"" ]
             else if Store.valid_slug t then Ok t
             else Error [ Printf.sprintf "%s.name must be a valid slug, got %S" scope s ]
         | _ -> Error [ scope ^ ".name must be a string" ])
     and+ dt_kind =
       field ~scope "kind" (function
         | `String s ->
             (match target_kind_of_string s with
              | Some k -> Ok k
              | None ->
                  Error
                    [ Printf.sprintf "invalid %s.kind %S (expected %s)"
                        scope s (String.concat "|" valid_target_kinds) ])
         | _ ->
             Error
               [ Printf.sprintf "%s.kind must be a string (%s)"
                   scope (String.concat "|" valid_target_kinds) ])
     and+ dt_trigger =
       field ~scope "trigger" (function
         | `String s ->
             (match trigger_policy_of_string s with
              | Some tp -> Ok tp
              | None ->
                  Error
                    [ Printf.sprintf "invalid %s.trigger %S (expected %s)"
                        scope s (String.concat "|" valid_trigger_policies) ])
         | _ ->
             Error
               [ Printf.sprintf "%s.trigger must be a string (%s)"
                   scope (String.concat "|" valid_trigger_policies) ])
     and+ dt_promote_from =
       opt_field "promote_from" (function
         | `String s ->
             let t = String.trim s in
             if Store.valid_slug t then Ok t
             else Error [ Printf.sprintf "%s.promote_from must be a valid slug, got %S" scope s ]
         | _ -> Error [ scope ^ ".promote_from must be a string" ])
     and+ dt_deploy_cmd = field ~scope "deploy_cmd" (decode_argv ~field:(scope ^ ".deploy_cmd"))
     and+ dt_verify_cmd = opt_field "verify_cmd" (decode_argv ~field:(scope ^ ".verify_cmd"))
     and+ dt_rollback_cmd = opt_field "rollback_cmd" (decode_argv ~field:(scope ^ ".rollback_cmd"))
     and+ dt_env = opt_field_default "env" [] (decode_env_map ~scope:(scope ^ ".env"))
     and+ dt_ref_env =
       opt_field "ref_env" (function
         | `String s ->
             if is_safe_env_key s then Ok s
             else Error [ Printf.sprintf "%s.ref_env is not a safe env key: %S" scope s ]
         | _ -> Error [ scope ^ ".ref_env must be a string" ])
     and+ dt_requires_human_in_beta_prod =
       field ~scope "requires_human_in_beta_prod"
         (bool ~field:(scope ^ ".requires_human_in_beta_prod")) in
     {
       dt_name; dt_kind; dt_trigger; dt_promote_from;
       dt_deploy_cmd; dt_verify_cmd; dt_rollback_cmd;
       dt_env; dt_ref_env; dt_requires_human_in_beta_prod;
     })

let validate_promote_graph targets =
  let by_name = List.map (fun t -> (t.dt_name, t)) targets in
  let has_cycle start =
    let rec walk visited cur =
      match List.assoc_opt cur by_name with
      | None -> false
      | Some dt ->
          (match dt.dt_promote_from with
           | None -> false
           | Some next ->
               if List.mem next visited then true
               else walk (next :: visited) next) in
    walk [ start ] start in
  let errs =
    List.filter_map
      (fun t ->
        match t.dt_promote_from with
        | None -> None
        | Some src when src = t.dt_name ->
            Some (Printf.sprintf "deployment target %S cannot promote_from itself" t.dt_name)
        | Some src when not (List.mem_assoc src by_name) ->
            Some (Printf.sprintf "deployment target %S has unknown promote_from %S" t.dt_name src)
        | Some _ when has_cycle t.dt_name ->
            Some (Printf.sprintf "deployment target %S participates in a promote_from cycle" t.dt_name)
        | Some _ -> None)
      targets in
  if errs = [] then Ok targets else Error errs

let decode_deployment : deployment_spec Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"deployment" ~allowed:[ "targets" ]
    (let* targets =
       field ~scope:"deployment" "targets"
         (non_empty_list ~field:"deployment.targets"
            (fun idx -> decode_deploy_target ~scope:(Printf.sprintf "deployment.targets[%d]" idx))) in
     fun _ ->
       match check_unique ~kind:"deployment target name" (fun t -> t.dt_name) targets with
       | Error _ as e -> e
       | Ok uniq ->
           Result.map (fun dm_targets -> { dm_targets }) (validate_promote_graph uniq))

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

let decode_execution : (string option * string option * execution_graders) Json_decode.t =
  let open Json_decode in
  let base =
    strict_object ~scope:"execution" ~allowed:[ "gate"; "fast_gate"; "graders" ]
      (let+ gate =
         opt_field "gate" (function
           | `String s ->
               if String.trim s = "" then Error [ "execution.gate must be non-empty" ] else Ok s
           | _ -> Error [ "execution.gate must be a string" ])
       and+ fast_gate =
         opt_field "fast_gate" (function
           | `String s ->
               if String.trim s = "" then Error [ "execution.fast_gate must be non-empty" ] else Ok s
           | _ -> Error [ "execution.fast_gate must be a string" ])
       and+ graders = opt_field_default "graders" default_execution_graders decode_execution_graders in
       (gate, fast_gate, graders)) in
  with_check
    (fun (gate, fast_gate, _) -> fast_gate = None || gate <> None)
    (fun _ -> "execution.fast_gate requires execution.gate")
    base

let decode_warden : int option Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"warden" ~allowed:[ "grade_wall_s" ]
    (opt_field "grade_wall_s" (function
       | `Int n when n > 0 -> Ok n
       | `Int _ -> Error [ "warden.grade_wall_s must be > 0" ]
       | _ -> Error [ "warden.grade_wall_s must be an integer" ]))

let decode_release : (string option * bool option) Json_decode.t =
  let open Json_decode in
  strict_object ~scope:"release" ~allowed:[ "target"; "auto_land" ]
    (let+ target =
       opt_field "target" (function
         | `String s ->
             if String.trim s = "" || has_whitespace s then
               Error [ "release.target must be a non-empty branch name" ]
             else Ok s
         | _ -> Error [ "release.target must be a string" ])
     and+ auto_land =
       opt_field "auto_land" (bool ~field:"release.auto_land") in
     (target, auto_land))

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
                   "provides"; "requires"; "deployment";
                   "planning"; "execution"; "warden"; "release" ]
    and+ version = decode_version
    and+ repo = decode_repo
    and+ lifecycle = decode_lifecycle
    and+ lifecycle_note = decode_lifecycle_note
    and+ domains = decode_domains
    and+ tool = opt_field "tool" decode_tool_meta
    and+ uses_tools = opt_field_default "uses_tools" [] decode_uses_tools
    and+ provides = opt_field_default "provides" [] (decode_capability_list ~field:"provides")
    and+ requires = opt_field_default "requires" [] (decode_capability_list ~field:"requires")
    and+ deployment = opt_field "deployment" decode_deployment
    and+ planning_passes = opt_field_default "planning" default_planning_passes decode_planning
    and+ (execution_gate, execution_fast_gate, execution_graders) =
      opt_field_default "execution" (None, None, default_execution_graders) decode_execution
    and+ warden_grade_wall_s = opt_field_default "warden" None decode_warden
    and+ (release_target, release_auto_land) =
      opt_field_default "release" (None, None) decode_release in
    { version; repo; lifecycle; lifecycle_note; domains; tool; uses_tools;
      provides; requires; deployment;
      planning_passes; execution_gate; execution_fast_gate; execution_graders;
      warden_grade_wall_s; release_target; release_auto_land } in
  let effective_bin_base cfg tm =
    Filename.basename (Option.value ~default:cfg.repo tm.tm_bin) in
  let checked =
    base
    |> with_check
         (fun cfg -> cfg.tool = None || List.mem Llm_tool cfg.domains)
         (fun _ -> "tool block requires domain \"llm-tool\"")
    |> with_check
         (fun cfg ->
           match cfg.tool with
           | None -> true
           | Some tm -> not (List.mem (effective_bin_base cfg tm) tm.tm_aliases))
         (fun cfg ->
           match cfg.tool with
           | None -> ""
           | Some tm ->
               Printf.sprintf "tool.aliases must be disjoint from effective bin %S"
                 (effective_bin_base cfg tm)) in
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

let string_list_json xs = `List (List.map (fun s -> `String s) xs)

let deploy_target_to_json (dt : deploy_target) =
  `Assoc (
    [
      ("name", `String dt.dt_name);
      ("kind", `String (target_kind_to_string dt.dt_kind));
      ("trigger", `String (trigger_policy_to_string dt.dt_trigger));
    ]
    @ (match dt.dt_promote_from with Some p -> [ ("promote_from", `String p) ] | None -> [])
    @ [ ("deploy_cmd", string_list_json dt.dt_deploy_cmd) ]
    @ (match dt.dt_verify_cmd with Some v -> [ ("verify_cmd", string_list_json v) ] | None -> [])
    @ (match dt.dt_rollback_cmd with Some r -> [ ("rollback_cmd", string_list_json r) ] | None -> [])
    @ (if dt.dt_env = [] then [] else [ ("env", `Assoc (List.map (fun (k, v) -> (k, `String v)) dt.dt_env)) ])
    @ (match dt.dt_ref_env with Some r -> [ ("ref_env", `String r) ] | None -> [])
    @ [ ("requires_human_in_beta_prod", `Bool dt.dt_requires_human_in_beta_prod) ]
  )

let deployment_spec_to_json (dm : deployment_spec) =
  `Assoc [ ("targets", `List (List.map deploy_target_to_json dm.dm_targets)) ]

let render t =
  let custom_planning = not (planning_passes_equal t.planning_passes default_planning_passes) in
  let planning_line =
    if custom_planning then
      Some (Printf.sprintf "  \"planning\": { \"passes\": %s }"
              (Yojson.Safe.to_string (planning_passes_to_json t.planning_passes)))
    else None in
  let custom_graders = not (execution_graders_equal t.execution_graders default_execution_graders) in
  let execution_fields =
    (match t.execution_gate with
     | Some g -> [ Printf.sprintf "\"gate\": %s" (json_str g) ]
     | None -> [])
    @ (match t.execution_fast_gate with
       | Some fg -> [ Printf.sprintf "\"fast_gate\": %s" (json_str fg) ]
       | None -> [])
    @ (if custom_graders then
         [ Printf.sprintf "\"graders\": %s"
             (Yojson.Safe.to_string (execution_graders_to_json t.execution_graders)) ]
       else []) in
  let execution_line =
    match execution_fields with
    | [] -> None
    | fs -> Some (Printf.sprintf "  \"execution\": { %s }" (String.concat ", " fs)) in
  let tool_line =
    Option.map (fun (tm : tool_meta) ->
      let fs =
        (match tm.tm_bin with Some b -> [ ("bin", `String b) ] | None -> [])
        @ (if tm.tm_aliases = [] then [] else [ ("aliases", string_list_json tm.tm_aliases) ])
        @ (match tm.tm_build with Some b -> [ ("build", string_list_json b) ] | None -> [])
        @ (match tm.tm_skill with Some s -> [ ("skill", `String s) ] | None -> [])
        @ (match tm.tm_skills_dir with Some s -> [ ("skills_dir", `String s) ] | None -> [])
        @ (match tm.tm_pi_extension with Some p -> [ ("pi_extension", `String p) ] | None -> []) in
      Printf.sprintf "  \"tool\": %s" (Yojson.Safe.to_string (`Assoc fs)))
      t.tool in
  let uses_tools_line =
    if t.uses_tools = [] then None
    else
      Some (Printf.sprintf "  \"uses_tools\": %s" (Yojson.Safe.to_string (string_list_json t.uses_tools))) in
  let provides_line =
    if t.provides = [] then None
    else
      Some (Printf.sprintf "  \"provides\": %s" (Yojson.Safe.to_string (string_list_json t.provides))) in
  let requires_line =
    if t.requires = [] then None
    else
      Some (Printf.sprintf "  \"requires\": %s" (Yojson.Safe.to_string (string_list_json t.requires))) in
  let deployment_line =
    Option.map (fun dm ->
      Printf.sprintf "  \"deployment\": %s" (Yojson.Safe.to_string (deployment_spec_to_json dm)))
      t.deployment in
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
      provides_line;
      requires_line;
      deployment_line;
      planning_line;
      execution_line;
      Option.map (fun n -> Printf.sprintf "  \"warden\": { \"grade_wall_s\": %d }" n) t.warden_grade_wall_s;
      (match t.release_target, t.release_auto_land with
       | None, None -> None
       | Some tgt, None -> Some (Printf.sprintf "  \"release\": { \"target\": %s }" (json_str tgt))
       | None, Some al -> Some (Printf.sprintf "  \"release\": { \"auto_land\": %b }" al)
       | Some tgt, Some al ->
           Some (Printf.sprintf "  \"release\": { \"target\": %s, \"auto_land\": %b }" (json_str tgt) al));
    ]
    |> List.filter_map Fun.id in
  "{\n" ^ String.concat ",\n" lines ^ "\n}\n"

let default_config ~repo ~target ~lifecycle ?lifecycle_note ?(domains = []) ?tool ?(uses_tools = [])
    ?(provides = []) ?(requires = []) ?deployment () =
  {
    version = 1;
    repo;
    lifecycle;
    lifecycle_note;
    domains = canonicalize_domains domains;
    tool;
    uses_tools;
    provides;
    requires;
    deployment;
    planning_passes = default_planning_passes;
    execution_gate = Some "make check-full";
    execution_fast_gate = None;
    execution_graders = default_execution_graders;
    warden_grade_wall_s = None;
    release_target = Some target;
    release_auto_land = None;
  }

let render_default ~repo ~target ~lifecycle ?lifecycle_note ?(domains = []) ?tool ?(uses_tools = [])
    ?(provides = []) ?(requires = []) ?deployment () =
  render
    (default_config ~repo ~target ~lifecycle ?lifecycle_note ~domains ?tool ~uses_tools
       ~provides ~requires ?deployment ())

let opt_str = function Some s -> `String s | None -> `Null
let opt_int = function Some n -> `Int n | None -> `Null

let tool_meta_to_json (tm : tool_meta) =
  `Assoc (
    [
      ("bin", opt_str tm.tm_bin);
      ("skill", opt_str tm.tm_skill);
    ]
    @ (if tm.tm_aliases = [] then [] else [ ("aliases", string_list_json tm.tm_aliases) ])
    @ (match tm.tm_build with Some b -> [ ("build", string_list_json b) ] | None -> [])
    @ (match tm.tm_skills_dir with Some s -> [ ("skills_dir", `String s) ] | None -> [])
    @ (match tm.tm_pi_extension with Some p -> [ ("pi_extension", `String p) ] | None -> [])
  )

let to_json t =
  `Assoc (
    [
      ("version", `Int t.version);
      ("repo", `String t.repo);
      ("lifecycle", `String (lifecycle_to_string t.lifecycle));
      ("lifecycle_note", opt_str t.lifecycle_note);
      ("domains", `List (List.map (fun d -> `String (domain_to_string d)) t.domains));
      ("tool", match t.tool with None -> `Null | Some tm -> tool_meta_to_json tm);
      ("uses_tools", string_list_json t.uses_tools);
    ]
    @ (if t.provides = [] then [] else [ ("provides", string_list_json t.provides) ])
    @ (if t.requires = [] then [] else [ ("requires", string_list_json t.requires) ])
    @ (match t.deployment with None -> [] | Some dm -> [ ("deployment", deployment_spec_to_json dm) ])
    @ [
      ("planning", `Assoc [ ("passes", planning_passes_to_json t.planning_passes) ]);
      ("execution",
       `Assoc [
         ("gate", opt_str t.execution_gate);
         ("fast_gate", opt_str t.execution_fast_gate);
         ("graders", execution_graders_to_json t.execution_graders);
       ]);
      ("warden", `Assoc [ ("grade_wall_s", opt_int t.warden_grade_wall_s) ]);
      ("release",
       `Assoc [
         ("target", opt_str t.release_target);
         ("auto_land", match t.release_auto_land with Some b -> `Bool b | None -> `Null);
       ]);
    ]
  )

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
