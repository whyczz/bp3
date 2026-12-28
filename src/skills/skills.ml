(* skills — pure skill renderer, freshness checker, and non-clobbering JSON
   planners for `bp3 skills install|check|prune-local`. Zero I/O. *)

(* Skill sets (dogfood.3, global.1): single source of truth. *)
let core_skills =
  [ "induct"; "induct-quest"; "induct-map"; "induct-human-in-loop";
    "pitch"; "quest"; "map"; "icebox"; "naming"; "red-ink"; "warden"; "code-reader" ]

let dev_skills =
  [ "add-bp3-skill"; "add-yap-skill"; "using-bp3" ]

let retired_workflows = [ "bp3g-grade"; "bp3g-land"; "bp3g-node"; "node-loop"; "induct-grade"; "induct-land"; "induct-node" ]

let retired_skills = [ "bp3g"; "bp3g-frame"; "bp3g-no-human"; "bp3g-landing-demo"; "traverse"; "traverse-no-human"; "induct-inline"; "induct-inline-yolo"; "induct-yolo"; "induct-quest-yolo"; "induct-map-yolo" ]

let all_harnesses = [ "pi"; "claude"; "codex"; "muse"; "agy" ]

let pi_extension_target = ".pi/agent/extensions/bp3"

let pi_extension_files =
  [ "package.json"; "index.ts"; "fsm.ts"; "statusline.ts"; "ask.ts";
    "hooks.ts"; "subagent.ts"; "tiers.ts"; "goal.ts"; "review.ts"; "codemode.ts" ]

let workflows_dir = ".agents/workflows"
let notice_prefix = "<!-- GENERATED from skills/"
let hook_cmd_default = "bp3 q hooks || true"

let global_skill_dirs =
  [ ".gemini/config/skills"; ".claude/skills"; ".pi/agent/skills"; ".codex/skills"; ".muse/skills" ]

let local_skill_dirs =
  [ ".pi/skills"; ".claude/skills"; ".agents/skills" ]

let global_harness_target = function
  | "pi" -> Some ".pi/agent/skills"
  | "claude" -> Some ".claude/skills"
  | "codex" -> Some ".codex/skills"
  | "muse" -> Some ".muse/skills"
  | "agy" -> Some ".gemini/config/skills"
  | _ -> None

let local_harness_target = function
  | "pi" -> Some ".pi/skills"
  | "claude" -> Some ".claude/skills"
  | "codex" -> Some ".agents/skills"
  | "muse" -> Some ".agents/skills"
  | "agy" -> Some ".agents/skills"
  | _ -> None

let generated_notice ~skill ~harness ~release_tag =
  match release_tag with
  | Some rt when rt <> "" ->
      Printf.sprintf
        "<!-- GENERATED from skills/%s/SKILL.md (%s) by: bp3 skills install --harness=%s. Edit the source, then re-run. -->"
        skill rt harness
  | _ ->
      Printf.sprintf
        "<!-- GENERATED from skills/%s/SKILL.md by: bp3 skills install --harness=%s. Edit the source, then re-run. -->"
        skill harness

let render_skill ~skill ~harness ~release_tag src =
  let notice = generated_notice ~skill ~harness ~release_tag in
  let lines = String.split_on_char '\n' src in
  let rec go n acc = function
    | [] -> List.rev acc
    | line :: rest ->
        if line = "---" then
          let n' = n + 1 in
          if n' = 2 then go n' (notice :: line :: acc) rest
          else go n' (line :: acc) rest
        else go n (line :: acc) rest in
  String.concat "\n" (go 0 [] lines)

let strip_generated_notice rendered =
  let lines = String.split_on_char '\n' rendered in
  let rec go n done_ acc = function
    | [] -> List.rev acc
    | line :: rest ->
        if (not done_) && line = "---" then
          go (n + 1) false (line :: acc) rest
        else if (not done_) && n = 2 then
          if String.starts_with ~prefix:notice_prefix line then
            go n true acc rest
          else
            go n true (line :: acc) rest
        else
          go n done_ (line :: acc) rest in
  String.concat "\n" (go 0 false [] lines)

let generated_notice_line rendered =
  let lines = String.split_on_char '\n' rendered in
  let rec go n = function
    | [] -> ""
    | line :: rest ->
        if line = "---" then go (n + 1) rest
        else if n = 2 then line
        else go n rest in
  go 0 lines

let has_generated_notice text =
  String.split_on_char '\n' text
  |> List.exists (String.starts_with ~prefix:notice_prefix)

let is_render_fresh ~skill ~release_tag ~src ~rendered =
  let notice = generated_notice_line rendered in
  let notice_ok =
    match release_tag with
    | Some rt when rt <> "" ->
        let prefix =
          Printf.sprintf "<!-- GENERATED from skills/%s/SKILL.md (%s) by: bp3 skills install --harness="
            skill rt in
        String.starts_with ~prefix notice
    | _ ->
        let prefix = Printf.sprintf "<!-- GENERATED from skills/%s/SKILL.md" skill in
        String.starts_with ~prefix notice
        && Util.contains_sub notice " by: bp3 skills install --harness=" in
  notice_ok && strip_generated_notice rendered = src

(* ---------- non-clobbering JSON planners ---------- *)

let assoc_upsert key value kvs =
  let rec go found acc = function
    | [] -> List.rev (if found then acc else (key, value) :: acc)
    | (k, v) :: rest ->
        if k = key then go true ((key, value) :: acc) rest
        else go found ((k, v) :: acc) rest in
  go false [] kvs

let assoc_remove key kvs =
  List.filter (fun (k, _) -> k <> key) kvs

let is_bp3_hook_entry = function
  | `Assoc kvs ->
      (match List.assoc_opt "hooks" kvs with
       | Some (`List items) ->
           List.exists (function
               | `Assoc hk ->
                   (match List.assoc_opt "command" hk with
                    | Some (`String cmd) -> Util.contains_sub cmd "bp3 q hooks"
                    | _ -> false)
               | _ -> false) items
       | _ -> false)
  | _ -> false

let claude_events ~include_post_llm =
  if include_post_llm then
    [ "SessionStart"; "PreToolUse"; "PostToolUse"; "PostToolUseFailure";
      "PostLLMCall"; "SubagentStart"; "SubagentStop"; "Stop"; "SessionEnd" ]
  else
    [ "SessionStart"; "PreToolUse"; "PostToolUse"; "PostToolUseFailure";
      "SubagentStart"; "SubagentStop"; "Stop"; "SessionEnd" ]

let plan_claude_hooks_merge ~hook_cmd ~include_post_llm existing_json =
  match existing_json with
  | `Assoc root_kvs ->
      let hooks_res = match List.assoc_opt "hooks" root_kvs with
        | None | Some `Null -> Ok []
        | Some (`Assoc h) -> Ok h
        | Some _ -> Error "hooks must be an object" in
      (match hooks_res with
       | Error e -> Error e
       | Ok hooks_kvs ->
           let bp3_entry =
             `Assoc [ ("hooks", `List [
               `Assoc [ ("type", `String "command"); ("command", `String hook_cmd) ]
             ]) ] in
           let rec fold_events acc = function
             | [] -> Ok acc
             | ev :: rest ->
                 let arr_res = match List.assoc_opt ev acc with
                   | None | Some `Null -> Ok []
                   | Some (`List xs) -> Ok xs
                   | Some _ -> Error "hook event must be array" in
                 (match arr_res with
                  | Error e -> Error e
                  | Ok xs ->
                      let kept = List.filter (fun x -> not (is_bp3_hook_entry x)) xs in
                      fold_events (assoc_upsert ev (`List (kept @ [ bp3_entry ])) acc) rest) in
           (match fold_events hooks_kvs (claude_events ~include_post_llm) with
            | Error e -> Error e
            | Ok updated_hooks ->
                Ok (`Assoc (assoc_upsert "hooks" (`Assoc updated_hooks) root_kvs))))
  | _ -> Error "expected JSON object"

let plan_agy_hooks_merge ~hook_cmd existing_json =
  match existing_json with
  | `Assoc root_kvs ->
      let cmd_obj = `Assoc [ ("type", `String "command"); ("command", `String hook_cmd) ] in
      let matcher_obj =
        `Assoc [ ("matcher", `String "run_command|write_file|edit_file"); ("hooks", `List [ cmd_obj ]) ] in
      let bp3_block = `Assoc [
        ("SessionStart", `List [ cmd_obj ]);
        ("PreToolUse", `List [ matcher_obj ]);
        ("PostToolUse", `List [ matcher_obj ]);
        ("Stop", `List [ cmd_obj ]);
      ] in
      Ok (`Assoc (assoc_upsert "bp3" bp3_block root_kvs))
  | _ -> Error "expected JSON object"

let exclusion_pattern skill = "!**/.agents/skills/" ^ skill ^ "/SKILL.md"

let plan_pi_settings_merge ~dev_skills ~drop_skills existing_json =
  match existing_json with
  | `Assoc root_kvs ->
      let skills_res = match List.assoc_opt "skills" root_kvs with
        | None -> Ok []
        | Some (`List xs) ->
            let rec strs acc = function
              | [] -> Ok (List.rev acc)
              | `String s :: tl -> strs (s :: acc) tl
              | _ :: _ -> Error "skills must be an array of strings" in
            strs [] xs
        | Some _ -> Error "skills must be an array of strings" in
      (match skills_res with
       | Error e -> Error e
       | Ok cur ->
           let rm = List.map exclusion_pattern drop_skills in
           let kept = List.filter (fun p -> not (List.mem p rm)) cur in
           let want = List.map exclusion_pattern (List.sort String.compare dev_skills) in
           let additions = List.filter (fun p -> not (List.mem p kept)) want in
           let updated = List.map (fun s -> `String s) (kept @ additions) in
           Ok (`Assoc (assoc_upsert "skills" (`List updated) root_kvs)))
  | _ -> Error "expected JSON object"

let plan_prune_claude_settings existing_json =
  match existing_json with
  | `Assoc root_kvs ->
      let updated_kvs = match List.assoc_opt "hooks" root_kvs with
        | Some (`Assoc hooks_kvs) ->
            let cleaned =
              List.filter_map (fun (ev, v) ->
                  match v with
                  | `List xs ->
                      let kept = List.filter (fun x -> not (is_bp3_hook_entry x)) xs in
                      if kept = [] then None else Some (ev, `List kept)
                  | other -> Some (ev, other)) hooks_kvs in
            if cleaned = [] then assoc_remove "hooks" root_kvs
            else assoc_upsert "hooks" (`Assoc cleaned) root_kvs
        | _ -> root_kvs in
      if updated_kvs = [] then Ok None else Ok (Some (`Assoc updated_kvs))
  | _ -> Error "expected JSON object"

let plan_prune_agy_hooks existing_json =
  match existing_json with
  | `Assoc root_kvs ->
      let updated = assoc_remove "bp3" root_kvs in
      if updated = [] then Ok None else Ok (Some (`Assoc updated))
  | _ -> Error "expected JSON object"

let plan_prune_pi_settings ~drop_skills existing_json =
  match existing_json with
  | `Assoc root_kvs ->
      (match List.assoc_opt "skills" root_kvs with
       | Some (`List xs) ->
           let rm = List.map exclusion_pattern drop_skills in
           let kept = List.filter (function
               | `String p -> not (List.mem p rm)
               | _ -> true) xs in
           let updated =
             if kept = [] then assoc_remove "skills" root_kvs
             else assoc_upsert "skills" (`List kept) root_kvs in
           if updated = [] then Ok None else Ok (Some (`Assoc updated))
       | _ ->
           if root_kvs = [] then Ok None else Ok (Some (`Assoc root_kvs)))
  | _ -> Error "expected JSON object"

(* ---------- CLI arg parsing & verdicts ---------- *)

type install_opts = {
  global_only : bool;
  harnesses : string list;
}

let mode_flag_msg flag =
  Printf.sprintf "mode is derived from the repo (tracked %s + bin/bp3), never passed as a flag: %s"
    Layout.engine_src flag

let is_mode_flag s =
  s = "--mode" || String.starts_with ~prefix:"--mode=" s

let parse_install_args argv =
  let rec go global_only harness = function
    | [] ->
        let hs = if harness = "all" then all_harnesses else [ harness ] in
        let rec check_h = function
          | [] -> Ok { global_only; harnesses = hs }
          | h :: rest ->
              (match global_harness_target h with
               | Some _ -> check_h rest
               | None -> Error ("unknown harness: " ^ h)) in
        check_h hs
    | a :: _ when is_mode_flag a -> Error (mode_flag_msg a)
    | "--global" :: rest -> go true harness rest
    | a :: rest when String.starts_with ~prefix:"--harness=" a ->
        let v = String.sub a 10 (String.length a - 10) in
        go global_only v rest
    | "--harness" :: v :: rest -> go global_only v rest
    | [ "--harness" ] -> Error "--harness needs a value"
    | a :: _ -> Error ("unknown arg: " ^ a) in
  go false "all" argv

let parse_no_args = function
  | [] -> Ok ()
  | a :: _ when is_mode_flag a -> Error (mode_flag_msg a)
  | a :: _ -> Error ("unknown arg: " ^ a)

type check_mode =
  | Freshness
  | Frontmatter of string list

let parse_check_args = function
  | [] -> Ok Freshness
  | "--frontmatter" :: [] -> Error "--frontmatter requires at least one directory"
  | "--frontmatter" :: dirs ->
      if List.exists (fun d -> d = "" || is_mode_flag d || String.starts_with ~prefix:"-" d) dirs then
        Error "invalid directory argument for --frontmatter"
      else Ok (Frontmatter dirs)
  | a :: _ when is_mode_flag a -> Error (mode_flag_msg a)
  | a :: _ -> Error ("unknown arg: " ^ a)

(* ---------- pure-OCaml SKILL.md frontmatter validation ---------- *)

let valid_skill_id id =
  let n = String.length id in
  n > 0
  && id.[0] >= 'a' && id.[0] <= 'z'
  &&
  let rec loop i =
    if i >= n then true
    else
      let c = id.[i] in
      ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '-') && loop (i + 1)
  in
  loop 1

let strip_cr s =
  let n = String.length s in
  if n > 0 && s.[n - 1] = '\r' then String.sub s 0 (n - 1) else s

let is_yaml_key_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')
  || (c >= '0' && c <= '9') || c = '-' || c = '_'

let is_yaml_number s =
  let n = String.length s in
  if n = 0 then false
  else
    let start = if s.[0] = '-' || s.[0] = '+' then 1 else 0 in
    if start >= n then false
    else
      let rec loop i saw_digit saw_dot =
        if i >= n then saw_digit
        else
          match s.[i] with
          | '0' .. '9' -> loop (i + 1) true saw_dot
          | '.' when not saw_dot -> loop (i + 1) saw_digit true
          | _ -> false
      in
      loop start false false

let is_yaml_non_string_plain s =
  let low = String.lowercase_ascii s in
  low = "true" || low = "false" || low = "null" || low = "~"
  || is_yaml_number s
  || (String.length s > 0 && (s.[0] = '[' || s.[0] = '{' || s.[0] = '!' || s.[0] = '&' || s.[0] = '*'))

let parse_double_quoted s =
  let n = String.length s in
  let buf = Buffer.create n in
  let rec loop i =
    if i >= n then Error "unterminated double-quoted YAML string"
    else
      match s.[i] with
      | '"' ->
          let rest = String.trim (String.sub s (i + 1) (n - i - 1)) in
          if rest = "" || rest.[0] = '#' then Ok (Buffer.contents buf)
          else Error "unexpected trailing characters after double-quoted YAML string"
      | '\\' ->
          if i + 1 >= n then Error "unterminated escape in double-quoted YAML string"
          else
            let c =
              match s.[i + 1] with
              | 'n' -> '\n'
              | 't' -> '\t'
              | 'r' -> '\r'
              | '"' -> '"'
              | '\\' -> '\\'
              | '/' -> '/'
              | other -> other
            in
            Buffer.add_char buf c;
            loop (i + 2)
      | c ->
          Buffer.add_char buf c;
          loop (i + 1)
  in
  loop 1

let parse_single_quoted s =
  let n = String.length s in
  let buf = Buffer.create n in
  let rec loop i =
    if i >= n then Error "unterminated single-quoted YAML string"
    else
      match s.[i] with
      | '\'' ->
          if i + 1 < n && s.[i + 1] = '\'' then (
            Buffer.add_char buf '\'';
            loop (i + 2))
          else
            let rest = String.trim (String.sub s (i + 1) (n - i - 1)) in
            if rest = "" || rest.[0] = '#' then Ok (Buffer.contents buf)
            else Error "unexpected trailing characters after single-quoted YAML string"
      | c ->
          Buffer.add_char buf c;
          loop (i + 1)
  in
  loop 1

let is_block_header s =
  s = ">" || s = ">-" || s = ">+" || s = "|" || s = "|-" || s = "|+"

let split_key_val line =
  let n = String.length line in
  if n = 0 || line.[0] = ' ' || line.[0] = '\t' || line.[0] = '-' then None
  else
    match String.index_opt line ':' with
    | None -> None
    | Some idx ->
        if idx = 0 then None
        else if idx + 1 < n && line.[idx + 1] <> ' ' && line.[idx + 1] <> '\t' then None
        else
          let key = String.sub line 0 idx in
          let valid_k =
            let rec ok i = i >= idx || (is_yaml_key_char key.[i] && ok (i + 1)) in
            ok 0
          in
          if not valid_k then None
          else
            let raw_val =
              if idx + 1 >= n then ""
              else String.trim (String.sub line (idx + 1) (n - idx - 1))
            in
            Some (key, raw_val)

let count_indent line =
  let n = String.length line in
  let rec loop i =
    if i < n && line.[i] = ' ' then loop (i + 1) else i
  in
  loop 0

let extract_frontmatter_lines content =
  let lines = List.map strip_cr (String.split_on_char '\n' content) in
  match lines with
  | "---" :: rest ->
      let rec take acc = function
        | [] -> Error "missing frontmatter delimiters"
        | "---" :: _ -> Ok (List.rev acc)
        | l :: tl -> take (l :: acc) tl
      in
      take [] rest
  | _ -> Error "missing frontmatter delimiters"

let parse_frontmatter_map lines =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | raw :: rest ->
        let trimmed = String.trim raw in
        if trimmed = "" || trimmed.[0] = '#' then loop acc rest
        else
          match split_key_val raw with
          | None -> Error ("invalid YAML frontmatter line: " ^ raw)
          | Some (key, raw_val) ->
              if raw_val = "" then
                (* Empty value or nested block — collect indented lines if any *)
                let rec take_indented lines_acc = function
                  | l :: tl when String.trim l = "" || count_indent l > 0 ->
                      take_indented (l :: lines_acc) tl
                  | rem -> (List.rev lines_acc, rem)
                in
                let block, rem = take_indented [] rest in
                if block = [] then loop ((key, `Non_string) :: acc) rem
                else Error ("nested non-scalar YAML value for key: " ^ key)
              else if is_block_header raw_val then
                let rec take_block lines_acc = function
                  | l :: tl when String.trim l = "" || count_indent l > 0 ->
                      take_block (String.trim l :: lines_acc) tl
                  | rem -> (List.rev lines_acc, rem)
                in
                let block_lines, rem = take_block [] rest in
                let joined = String.trim (String.concat " " (List.filter (fun s -> s <> "") block_lines)) in
                loop ((key, `String joined) :: acc) rem
              else if raw_val.[0] = '"' then
                (match parse_double_quoted raw_val with
                 | Ok s -> loop ((key, `String s) :: acc) rest
                 | Error e -> Error e)
              else if raw_val.[0] = '\'' then
                (match parse_single_quoted raw_val with
                 | Ok s -> loop ((key, `String s) :: acc) rest
                 | Error e -> Error e)
              else if is_yaml_non_string_plain raw_val then
                loop ((key, `Non_string) :: acc) rest
              else if Util.contains_sub raw_val ": " then
                Error ("unquoted colon-space in YAML scalar for key: " ^ key)
              else
                (* Plain scalar: allow indented continuation lines *)
                let rec take_cont lines_acc = function
                  | l :: tl when count_indent l > 0 && String.trim l <> "" ->
                      take_cont (String.trim l :: lines_acc) tl
                  | rem -> (List.rev lines_acc, rem)
                in
                let cont, rem = take_cont [] rest in
                let full =
                  if cont = [] then raw_val
                  else String.concat " " (raw_val :: cont)
                in
                loop ((key, `String full) :: acc) rem
  in
  loop [] lines

let validate_skill_md ~id content =
  if not (valid_skill_id id) then Error ("invalid skill id: " ^ id)
  else
    match extract_frontmatter_lines content with
    | Error e -> Error e
    | Ok fm_lines -> (
        match parse_frontmatter_map fm_lines with
        | Error e -> Error e
        | Ok kvs -> (
            let name_ok =
              match List.assoc_opt "name" kvs with
              | Some (`String n) when n = id -> true
              | _ -> false
            in
            let desc_ok =
              match List.assoc_opt "description" kvs with
              | Some (`String d) when String.trim d <> "" -> true
              | _ -> false
            in
            if not name_ok then Error ("invalid YAML frontmatter/name (expected " ^ id ^ ")")
            else if not desc_ok then Error "invalid YAML frontmatter/description (must be non-empty string)"
            else Ok ()))

let check_verdict_json ~mode ~skills_checked ~stale =
  if stale = [] then
    `Assoc [
      ("ok", `Bool true);
      ("fresh", `List []);
      ("skills_checked", `Int skills_checked);
    ]
  else
    let guidance =
      if mode = "self" then
        "Re-render in the desk (./bin/bp3 skills install) and re-check; never launch a stale render."
      else
        "Re-render global skills (bp3 skills install) and re-check; never launch a stale render." in
    let stale_json =
      List.map (fun (skill, render, source) ->
          `Assoc [
            ("skill", `String skill);
            ("render", `String render);
            ("source", `String source);
          ]) stale in
    `Assoc [
      ("ok", `Bool false);
      ("error", `Assoc [
        ("code", `String "E_RENDER_STALE");
        ("facts", `Assoc [ ("stale", `List stale_json) ]);
        ("guidance", `String guidance);
      ]);
    ]

let prune_verdict_json ~mode ~pruned_skills ~pruned_hooks =
  `Assoc [
    ("ok", `Bool true);
    ("mode", `String mode);
    ("pruned_skills", `List (List.map (fun s -> `String s) pruned_skills));
    ("pruned_hooks", `List (List.map (fun s -> `String s) pruned_hooks));
  ]
